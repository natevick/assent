import CryptoKit
import Foundation
import Testing

let enrolled = Enrollment(host: "broker.example.ts.net", deviceID: "dev123", label: "x")

func client(_ transport: any Transport) -> DeviceClient {
    DeviceClient(enrollment: enrolled, transport: transport, baseURL: URL(string: "https://broker.example.ts.net")!)
}

func pending(_ json: String = "") throws -> PendingRequest {
    let base = #"{"id":41,"fingerprint":"abc","kind":"command","action":"a","details":"","context":"","argv":["git","fetch"],"session":null,"profile":"","creds":[],"aws":null,"cwd":"/x","reason":"r","expiresAt":1,"root":false,"future":1"#
    return try JSONDecoder().decode(PendingRequest.self, from: Data((base + json + "}").utf8))
}

struct FailingSigner: DeviceSigner {
    let publicKey = Data()
    func sign(_ message: Data) async throws -> Data { throw CocoaError(.userCancelled) }
}

@Test func decideSignsTheBytesItSendsAndTheFingerprintItWasGiven() async throws {
    let transport = FakeTransport(200, #"{"ok":true}"#)
    let signer = SoftSigner()
    try await client(transport).decide(id: 41, fingerprint: "abc", .approve, with: signer)
    let sent = try #require(transport.sent.first)
    #expect(transport.sent.count == 1)
    let body = try #require(sent.httpBody)
    let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(Set(json.keys) == ["id", "fingerprint", "decision"])
    #expect(json["fingerprint"] as? String == "abc")
    let nonce = try #require(sent.value(forHTTPHeaderField: "X-Broker-Nonce"))
    #expect(nonce.wholeMatch(of: /[A-Za-z0-9_-]{16,64}/) != nil)
    let time = try #require(Int64(sent.value(forHTTPHeaderField: "X-Broker-Time")!))
    let message = Message.request(origin: "https://broker.example.ts.net", device: "dev123", method: "POST",
                                  target: "/api/device/decide", timeMs: time, nonce: nonce, body: body)
    var b64 = sent.value(forHTTPHeaderField: "X-Broker-Signature")!.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while b64.count % 4 != 0 { b64 += "=" }
    #expect(signer.key.publicKey.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: Data(base64Encoded: b64)!), for: message))
}

@Test func aNonceIsNeverReused() async throws {
    let transport = FakeTransport(200, #"{"ok":true}"#)
    for _ in 0..<20 { try await client(transport).decide(id: 41, fingerprint: "abc", .deny, with: SoftSigner()) }
    #expect(Set(transport.sent.map { $0.value(forHTTPHeaderField: "X-Broker-Nonce") }).count == 20)
}

@Test(arguments: [(401, BrokerError.deviceRefused), (403, .notAllowed), (409, .changed), (503, .brokerDown), (502, .server(502)), (302, .server(302))])
func everyRefusalIsItsOwnError(_ status: Int, _ want: BrokerError) async throws {
    let transport = FakeTransport(status, #"{"ok":false}"#)
    await #expect(throws: want) { try await client(transport).decide(id: 41, fingerprint: "abc", .approve, with: SoftSigner()) }
    #expect(transport.sent.count == 1)
}

@Test(arguments: ["", "<html>", #"{"ok":false}"#])
func a200WithoutOkIsNotSuccess(_ body: String) async throws {
    await #expect(throws: BrokerError.uncertain) { try await client(FakeTransport(200, body)).decide(id: 41, fingerprint: "abc", .approve, with: SoftSigner()) }
}

@Test func aCancelledSignatureSendsNothing() async throws {
    let transport = FakeTransport(200, #"{"ok":true}"#)
    await #expect(throws: BrokerError.signing) { try await client(transport).decide(id: 41, fingerprint: "abc", .approve, with: FailingSigner()) }
    #expect(transport.sent.isEmpty)
}

@Test(arguments: ["", "short", "has space in it and more", "a\nbbbbbbbbbbbbbbbbbbbb"])
func anOddSessionTokenIsRefused(_ token: String) async throws {
    let body = String(decoding: try JSONEncoder().encode(["session": token]), as: UTF8.self)
    await #expect(throws: BrokerError.unreadable) { try await client(FakeTransport(200, body)).unlock(with: SoftSigner()) }
}

@Test(arguments: [(["git", "fetch"], "git fetch"), (["a b", ""], "'a b' ''"), (["it's", "$X", "*"], #"'it'\''s' '$X' '*'"#), (["a\u{00A0}b"], "'a\u{00A0}b'")])
func commandsAreQuotedAsTheServerQuotesThem(_ argv: [String], _ want: String) throws {
    var request = try pending()
    request.argv = argv
    #expect(request.command == want)
}

@Test func aRequestMissingARequiredFieldIsRefusedNotGuessed() {
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(PendingRequest.self, from: Data(#"{"id":41,"fingerprint":"abc"}"#.utf8))
    }
}

@Test func eventsParseWithAndWithoutBlankLines() {
    var parser = EventParser()
    let got = ["event: state", "data: {\"a\":1}", "", "event: ping", "data: {}", ": comment", "data: x"].compactMap { parser.take($0) }
    #expect(got == [ServerEvent(name: "state", data: "{\"a\":1}"), ServerEvent(name: "ping", data: "{}"), ServerEvent(name: "", data: "x")])
}

final class ScriptedTransport: Transport, @unchecked Sendable {
    var steps: [Result<(Int, String), URLError>]
    var sent: [URLRequest] = []
    init(_ steps: [Result<(Int, String), URLError>]) { self.steps = steps }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sent.append(request)
        let (status, body) = try (steps.count > 1 ? steps.removeFirst() : steps[0]).get()
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

func fetcher(_ transport: any Transport) -> NotificationFetcher {
    NotificationFetcher(client: client(transport), signer: SoftSigner(), pause: .milliseconds(1))
}

func requestJSON(id: Int = 41, root: Bool = false, quick: Bool = true, quickOff: String = "", fingerprint: String = "abc") -> String {
    #"{"id":\#(id),"fingerprint":"\#(fingerprint)","kind":"command","action":"a","details":"d","context":"","argv":["git","fetch"],"session":{"name":"work","nameSource":"pane","status":"verified","id":"s1","claims":"c","pane":"w1:p1","phrase":"x"},"profile":"p","creds":["GH_TOKEN"],"aws":{"profile":"ap","account":"1","role":"ro","sts":true},"cwd":"/x","reason":"r","expiresAt":1,"root":\#(root),"command":"git fetch","quick":\#(quick),"quickOff":"\#(quickOff)"}"#
}

@Test func theFetchSignsTheQueryAndFillsTheCard() async throws {
    let transport = ScriptedTransport([.success((200, requestJSON()))])
    guard case .found(let found) = await fetcher(transport).request(41) else { Issue.record("not found"); return }
    #expect(transport.sent[0].url?.absoluteString == "https://broker.example.ts.net/api/device/request?id=41")
    #expect(transport.sent[0].httpMethod == "GET")
    #expect(transport.sent[0].httpBody == nil)
    #expect(found.offersQuickApprove)
    #expect(found.thread == "session:s1")
    #expect(found.card.body == "git fetch\nCredentials: GH_TOKEN\nAWS: ap 1 ro STS minted\nIn: /x\nReason (claimed): r")
    #expect(NotificationCard.decode(["card": try #require(found.card.encoded)]) == found.card)
}

@Test(arguments: [requestJSON(root: true), requestJSON(quick: false), requestJSON(quickOff: "has details"), requestJSON(fingerprint: "")])
func approveIsOnlyOfferedWhenEveryConditionHolds(_ json: String) async {
    guard case .found(let found) = await fetcher(ScriptedTransport([.success((200, json))])).request(41) else { Issue.record("not found"); return }
    #expect(!found.offersQuickApprove)
}

@Test(arguments: [requestJSON(id: 42), "{}", "<html>"])
func aReplyForAnotherRequestOrUnreadableFailsClosed(_ json: String) async {
    #expect(await fetcher(ScriptedTransport([.success((200, json))])).request(41) == .failed)
}

@Test func aRefusedReadIsSignedAgainOnceWithANewNonce() async {
    let transport = ScriptedTransport([.success((401, "{}")), .success((200, requestJSON()))])
    guard case .found = await fetcher(transport).request(41) else { Issue.record("not found"); return }
    #expect(transport.sent.count == 2)
    #expect(transport.sent[0].value(forHTTPHeaderField: "X-Broker-Nonce") != transport.sent[1].value(forHTTPHeaderField: "X-Broker-Nonce"))
    let refused = ScriptedTransport([.success((401, "{}"))])
    #expect(await fetcher(refused).request(41) == .failed)
    #expect(refused.sent.count == 2)
}

@Test func anUnreachableBrokerGivesUpInSecondsNotTwenty() async {
    let began = ContinuousClock.now
    let transport = ScriptedTransport([.failure(URLError(.cannotFindHost))])
    let slow = NotificationFetcher(client: client(transport), signer: SoftSigner(), pause: .milliseconds(500))
    #expect(await slow.request(41) == .failed)
    #expect(began.duration(to: .now) < .seconds(6))
    #expect(transport.sent.count > 2)
}

@Test func aRequestThatIsGoneIsNotAFailure() async {
    let transport = ScriptedTransport([.success((404, "{}"))])
    #expect(await fetcher(transport).request(41) == .gone)
    #expect(transport.sent.count == 1)
}

@Test func theTailIsOnlyTakenForItsOwnRequest() async {
    #expect(await fetcher(ScriptedTransport([.success((200, #"{"id":41,"tail":"out"}"#))])).sessionTail(41) == "out")
    #expect(await fetcher(ScriptedTransport([.success((200, #"{"id":42,"tail":"out"}"#))])).sessionTail(41) == nil)
    #expect(await fetcher(ScriptedTransport([.success((404, "{}"))])).sessionTail(41) == nil)
}

@Test(arguments: [(BrokerError.changed, "Not sent. Open the app."), (.stale, "Changed. Open the app."), (.gone, "No longer waiting"), (.brokerDown, "Not sent. Open the app."), (.notAllowed, "Not sent. Open the app."), (.notSent, "Not sent. Open the app."),
                  (.signing, "Not sent. Open the app."), (.uncertain, "Not confirmed. Open the app."), (.server(500), "Not confirmed. Open the app.")])
func noErrorReadsAsSuccess(_ error: BrokerError, _ text: String) {
    #expect(ActionOutcome.of(error) == .replace(text))
}

@Test(arguments: [("41", 41), ("1795395548675", 1_795_395_548_675), ("041x", nil), ("-1", nil), ("", nil), ("9999999999999999", nil)] as [(String, Int?)])
func requestIDsAreReadStrictly(_ raw: String, _ want: Int?) {
    #expect(NotificationNames.requestID(["id": raw]) == want)
}

struct KeyUnavailable: Error {}

@Test(arguments: [(KeyUnavailable() as any Error, true, "Not sent. Unlock your iPhone, then open the app."),
                  (KeyUnavailable(), false, "Not sent. Open the app."),
                  (BrokerError.signing, true, "Not sent. Unlock your iPhone, then open the app."),
                  (BrokerError.signing, false, "Not sent. Open the app."),
                  (BrokerError.uncertain, true, "Not confirmed. Open the app."),
                  (BrokerError.stale, true, "Changed. Open the app."),
                  (BrokerError.notSent, true, "Not sent. Open the app.")])
func onlyAnUnusableKeyOnALockedDeviceSaysToUnlock(_ error: any Error, _ locked: Bool, _ text: String) {
    #expect(ActionOutcome.of(error, locked: locked, device: "iPhone") == .replace(text))
}
