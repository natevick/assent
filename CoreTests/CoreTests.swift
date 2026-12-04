import CryptoKit
import Foundation
import Testing

struct SoftSigner: DeviceSigner {
    let key = P256.Signing.PrivateKey()
    var publicKey: Data { key.publicKey.x963Representation }
    func sign(_ message: Data) async throws -> Data { try key.signature(for: message).derRepresentation }
}

func softSigners() -> DeviceSigners { DeviceSigners(read: SoftSigner(), quick: SoftSigner(), full: SoftSigner()) }

final class FakeTransport: Transport, @unchecked Sendable {
    let result: Result<(Int, String), any Error>
    var sent: [URLRequest] = []
    init(_ status: Int, _ body: String) { result = .success((status, body)) }
    init(_ error: any Error) { result = .failure(error) }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sent.append(request)
        let (status, body) = try result.get()
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

let host = BrokerHost("broker.example.ts.net")!
let code = EnrollCode("ABCDE-FGHJK")!

@Test func requestMessageMatchesTheServerVector() {
    let body = Data(#"{"id":41,"fingerprint":"abc","decision":"deny"}"#.utf8)
    let got = Message.request(origin: host.origin, device: "dev123", method: "POST", target: "/api/device/decide",
                              timeMs: 1_764_417_600_000, nonce: "nonce-1", body: body)
    #expect(String(decoding: got, as: UTF8.self) == "broker-device v1\nhttps://broker.example.ts.net\ndev123\nPOST\n/api/device/decide\n1764417600000\nnonce-1\n2ad8a9a0846fd131dee442c082c67c961bcc2fc3b55b2d0cedc6e835e7991008")
}

@Test func emptyBodyHashMatchesTheBrief() {
    #expect(Message.sha256Hex(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
}

@Test func enrollMessageMatchesTheServerVector() {
    let got = Message.enroll(origin: host.origin, code: EnrollCode("abcde-fghjk")!, keys: PublicKeys(read: "R", quick: "Q", full: "F"))
    #expect(String(decoding: got, as: UTF8.self) == "broker-device enroll v1\nhttps://broker.example.ts.net\nABCDEFGHJK\nR\nQ\nF")
}

@Test(arguments: ["broker.example.ts.net", " https://Broker.example.ts.net/ ", "BROKER.EXAMPLE.TS.NET"])
func acceptsTheHostHoweverItIsPasted(_ typed: String) {
    #expect(BrokerHost(typed)?.origin == "https://broker.example.ts.net")
}

@Test(arguments: ["", "broker", "broker.example.com", "http://broker.example.ts.net", "broker.example.ts.net:8443",
                  "broker.example.ts.net/path", "user@broker.example.ts.net", "example.ts.net", "bro ker.example.ts.net",
                  "-b.example.ts.net", "broker..ts.net", "evil.com#.example.ts.net", "brök.example.ts.net"])
func refusesAnythingElseAsAHost(_ typed: String) {
    #expect(BrokerHost(typed) == nil)
}

@Test(arguments: ["abcde-fghjk", " ABCDE FGHJK ", "ABCDEFGHJK"])
func readsACodeHoweverItIsTyped(_ typed: String) {
    #expect(EnrollCode(typed)?.value == "ABCDEFGHJK")
}

@Test(arguments: ["", "ABCDE", "ABCDE-FGHJKM", "ABCDE-FGHJ0", "ABCDE-FGHJI"])
func refusesACodeTheServerCouldNotHaveIssued(_ typed: String) {
    #expect(EnrollCode(typed) == nil)
}

@Test func publicKeysAreUnpaddedURLSafePoints() {
    let key = softSigners().publicKeys.read
    #expect(key.count == 87)
    #expect(!key.contains(where: "+/=".contains))
}

@Test func sendsExactlyTheFieldsTheServerAcceptsWithValidProofs() async throws {
    let transport = FakeTransport(200, #"{"ok":true,"id":"abc_DEF-1234","later":1}"#)
    let signers = softSigners()
    let got = try await Enroller(transport: transport).enroll(host: host, code: code, label: "iPhone", signers: signers)
    #expect(got == Enrollment(host: "broker.example.ts.net", deviceID: "abc_DEF-1234", label: "iPhone"))

    let request = try #require(transport.sent.first)
    #expect(transport.sent.count == 1)
    #expect(request.url?.absoluteString == "https://broker.example.ts.net/api/device/enroll")
    #expect(request.value(forHTTPHeaderField: "Origin") == nil)
    let json = try #require(try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
    #expect(Set(json.keys) == ["code", "label", "keys", "proofs"])
    let proofs = try #require(json["proofs"] as? [String: String])
    #expect(Set(proofs.keys) == ["read", "quick", "full"])
    let message = Message.enroll(origin: host.origin, code: code, keys: signers.publicKeys)
    for (name, signer) in [("read", signers.read), ("quick", signers.quick), ("full", signers.full)] {
        var b64 = proofs[name]!.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        let signature = try P256.Signing.ECDSASignature(derRepresentation: Data(base64Encoded: b64)!)
        #expect(try P256.Signing.PublicKey(x963Representation: signer.publicKey).isValidSignature(signature, for: message))
    }
}

@Test(arguments: [
    (403, #"{"ok":false,"error":"invalid or expired enrollment code"}"#, EnrollError.codeRefused),
    (403, "forbidden\n", .nodeRefused),
    (400, #"{"ok":false,"error":"x"}"#, .keysRefused),
    (404, "404 page not found", .notAvailable),
    (409, #"{"ok":false,"error":"10 devices"}"#, .conflict("10 devices")),
    (429, #"{"ok":false,"error":"x"}"#, .tooManyAttempts),
    (500, #"{"ok":false,"error":"x"}"#, .server(500)),
    (302, "", .server(302)),
    (200, #"{"ok":true}"#, .uncertain),
    (200, "<html>", .uncertain),
    (200, #"{"ok":true,"id":"a\nb"}"#, .uncertain),
])
func neverReportsSuccessWithoutA200AndAnID(_ status: Int, _ body: String, _ want: EnrollError) async {
    await #expect(throws: want) {
        try await Enroller(transport: FakeTransport(status, body)).enroll(host: host, code: code, label: "x", signers: softSigners())
    }
}

@Test(arguments: [(URLError.Code.cannotFindHost, EnrollError.notSent), (.notConnectedToInternet, .notSent),
                  (.timedOut, .uncertain), (.networkConnectionLost, .uncertain)])
func tellsAnUnsentRequestFromAnUncertainOne(_ failure: URLError.Code, _ want: EnrollError) async {
    let transport = FakeTransport(URLError(failure))
    await #expect(throws: want) {
        try await Enroller(transport: transport).enroll(host: host, code: code, label: "x", signers: softSigners())
    }
    #expect(transport.sent.count == 1)
}
