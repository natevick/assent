import Foundation
import Testing

private let token = "abcdefghijklmnopqrstuvwx"

private final class CountingSigner: DeviceSigner, @unchecked Sendable {
    let inner = SoftSigner()
    var count = 0
    var publicKey: Data { inner.publicKey }
    func sign(_ message: Data) async throws -> Data {
        count += 1
        return try await inner.sign(message)
    }
}

private final class HangingTransport: Transport, @unchecked Sendable {
    var sent = 0
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sent += 1
        try await Task.sleep(for: .seconds(3600))
        throw URLError(.timedOut)
    }
}

private final class StubbornTransport: Transport, @unchecked Sendable {
    var sent = 0
    var answer: CheckedContinuation<Void, Never>?
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sent += 1
        await withCheckedContinuation { answer = $0 }
        return (Data(#"{"session":"\#(token)"}"#.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private final class Clock: @unchecked Sendable {
    var at: Date
    var waits: [TimeInterval] = []
    var cuts: [TimeInterval] = []
    var cutsAtOnce = false
    init(_ at: Date = Date()) { self.at = at }

    func pause(_ seconds: TimeInterval) async throws {
        waits.append(seconds)
        at += seconds
        if waits.count > 60 { try await Task.sleep(for: .seconds(3600)) }
    }

    func cut(_ seconds: TimeInterval) async throws {
        cuts.append(seconds)
        if cutsAtOnce {
            at += seconds
        } else {
            try await Task.sleep(for: .seconds(3600))
        }
    }
}

@MainActor private final class Rig {
    let clock: Clock
    let unlocker: Unlocker
    var opened: [String] = []

    init(_ transport: any Transport, _ clock: Clock = Clock()) {
        self.clock = clock
        unlocker = Unlocker(transport: transport, now: { clock.at }, pause: { try await clock.pause($0) }, cut: { try await clock.cut($0) })
        unlocker.onOpen = { [weak self] in self?.opened.append($0) }
    }

    func run(_ transport: any Transport, signer: any DeviceSigner = SoftSigner(), age: TimeInterval = 0) async throws {
        unlocker.begin(try await signed(transport, signer, age))
        await unlocker.loop?.value
    }

    func signed(_ transport: any Transport, _ signer: any DeviceSigner = SoftSigner(), _ age: TimeInterval = 0) async throws -> SignedUnlock {
        let made = try await client(transport).signUnlock(with: signer)
        return SignedUnlock(request: made.request, signedAt: clock.at.addingTimeInterval(-age))
    }
}

private let answered: Result<(Int, String), URLError> = .success((200, #"{"session":"\#(token)"}"#))

@MainActor private func gaveUp(_ steps: [Result<(Int, String), URLError>]) async throws -> Unlocker.Phase {
    let transport = ScriptedTransport(steps)
    let rig = Rig(transport)
    try await rig.run(transport)
    #expect(rig.opened.isEmpty)
    return rig.unlocker.phase
}

@MainActor @Test func theSameSignedBytesAreResent() async throws {
    let transport = ScriptedTransport([.failure(URLError(.timedOut)), .success((503, "")), .failure(URLError(.notConnectedToInternet)), answered])
    let rig = Rig(transport)
    try await rig.run(transport)
    #expect(rig.opened == [token])
    #expect(transport.sent.count == 4)
    let first = try #require(transport.sent.first)
    #expect(first.httpMethod == "POST" && first.url?.path == "/api/device/unlock")
    for sent in transport.sent {
        #expect(sent.httpMethod == first.httpMethod && sent.url == first.url && sent.httpBody == first.httpBody)
        #expect(sent.allHTTPHeaderFields == first.allHTTPHeaderFields)
    }
}

@MainActor @Test func aResendNeverSignsAgain() async throws {
    let transport = ScriptedTransport(Array(repeating: .failure(URLError(.networkConnectionLost)), count: 5) + [answered])
    let rig = Rig(transport)
    let signer = CountingSigner()
    try await rig.run(transport, signer: signer)
    #expect(transport.sent.count == 6)
    #expect(signer.count == 1)
    #expect(Set(transport.sent.map { $0.value(forHTTPHeaderField: "X-Broker-Nonce") }).count == 1)
    #expect(rig.opened == [token])
}

@MainActor @Test func resendingStopsAtTheDeadline() async throws {
    let transport = ScriptedTransport([.failure(URLError(.cannotConnectToHost))])
    let rig = Rig(transport)
    let began = rig.clock.at
    try await rig.run(transport)
    #expect(Array(rig.clock.waits.prefix(5)) == [1, 2, 3, 3, 3])
    #expect(rig.clock.at.timeIntervalSince(began) < 45)
    #expect(transport.sent.count == rig.clock.waits.count + 1)
    #expect(rig.clock.waits.reduce(0, +) == 42)
    #expect(rig.unlocker.phase == .gaveUp(.unreachable))
    #expect(!rig.unlocker.sendable)

    let hanging = HangingTransport()
    let cut = Rig(hanging)
    cut.clock.cutsAtOnce = true
    try await cut.run(hanging)
    #expect(hanging.sent > 2 && hanging.sent < 7)
    #expect(Set(cut.clock.cuts) == [8])
    #expect(cut.unlocker.phase == .gaveUp(.unreachable))
}

@MainActor @Test func aLateFaceIDShortensTheDeadline() async throws {
    let transport = ScriptedTransport([.failure(URLError(.cannotConnectToHost))])
    let rig = Rig(transport)
    try await rig.run(transport, age: 70)
    #expect(rig.clock.waits.reduce(0, +) == 18)
    #expect(rig.unlocker.phase == .gaveUp(.unreachable))

    let hanging = HangingTransport()
    let cut = Rig(hanging)
    cut.clock.cutsAtOnce = true
    try await cut.run(hanging, age: 85)
    #expect(hanging.sent == 1)
    #expect(cut.clock.cuts == [5])
}

@MainActor @Test func aSlowFaceIDSendsNothing() async throws {
    let transport = ScriptedTransport([answered])
    let rig = Rig(transport)
    try await rig.run(transport, age: 91)
    #expect(transport.sent.isEmpty)
    #expect(rig.opened.isEmpty)
    #expect(rig.unlocker.phase == .gaveUp(.slowFaceID))
    #expect(UnlockFailure.slowFaceID.sentence == "Face ID took too long. Try again.")
}

@MainActor @Test func onlyTheseFailuresAreResent() async throws {
    let resent: [(URLError.Code, UnlockFailure)] = [
        (.notConnectedToInternet, .offline), (.dataNotAllowed, .offline), (.internationalRoamingOff, .offline), (.callIsActive, .offline),
        (.cannotFindHost, .unreachable), (.dnsLookupFailed, .unreachable), (.cannotConnectToHost, .unreachable), (.timedOut, .unreachable),
        (.networkConnectionLost, .unreachable), (.secureConnectionFailed, .unreachable), (.badServerResponse, .unreachable),
        (.cancelled, .unreachable), (.unknown, .unreachable),
    ]
    for (code, failure) in resent {
        let transport = ScriptedTransport([.failure(URLError(code)), answered])
        let rig = Rig(transport)
        try await rig.run(transport)
        #expect(transport.sent.count == 2 && rig.opened == [token], "\(code)")
        guard case .failed(let got, _) = UnlockAnswer.of(URLError(code)) else { Issue.record("\(code)"); continue }
        #expect(got == failure)
    }
    #expect(UnlockAnswer.of(CocoaError(.fileNoSuchFile)) == .failed(.unreachable, seen: false))
    for status in [502, 503, 504] {
        let transport = ScriptedTransport([.success((status, "")), answered])
        let rig = Rig(transport)
        try await rig.run(transport)
        #expect(transport.sent.count == 2 && rig.opened == [token], "\(status)")
    }
    let final: [URLError.Code] = [.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                                  .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired,
                                  .appTransportSecurityRequiresSecureConnection]
    for code in final {
        let transport = ScriptedTransport([.failure(URLError(code)), answered])
        let rig = Rig(transport)
        try await rig.run(transport)
        #expect(transport.sent.count == 1 && rig.unlocker.phase == .gaveUp(.certificate), "\(code)")
    }
    for status in [201, 302, 400, 401, 403, 404, 409, 429, 500, 501] {
        let transport = ScriptedTransport([.success((status, "{}")), answered])
        let rig = Rig(transport)
        try await rig.run(transport)
        #expect(transport.sent.count == 1 && rig.opened.isEmpty, "\(status)")
    }
    for body in ["", "{}", #"{"session":"short"}"#] {
        let transport = ScriptedTransport([.success((200, body)), answered])
        let rig = Rig(transport)
        try await rig.run(transport)
        #expect(transport.sent.count == 1 && rig.unlocker.phase == .gaveUp(.unreadable))
    }
}

@MainActor @Test func aRefusalAfterALostAnswerIsNotARevocation() async throws {
    #expect(try await gaveUp([.failure(URLError(.networkConnectionLost)), .success((401, "{}"))]) == .gaveUp(.lost))
    #expect(try await gaveUp([.success((503, "")), .success((401, "{}"))]) == .gaveUp(.lost))
    #expect(try await gaveUp([.failure(URLError(.networkConnectionLost)), .success((401, #"{"code":"clock"}"#))]) == .gaveUp(.clock))
    #expect(try await gaveUp([.failure(URLError(.networkConnectionLost)), .success((401, #"{"code":"other"}"#))]) == .gaveUp(.refused))
    #expect(try await gaveUp([.success((401, "{}"))]) == .gaveUp(.refused))
}

@MainActor @Test func anUnsentTryIsNotALostAnswer() async throws {
    for code in [URLError.Code.notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .dataNotAllowed] {
        #expect(try await gaveUp([.failure(URLError(code)), .success((401, "{}"))]) == .gaveUp(.refused), "\(code)")
    }
    for code in [URLError.Code.timedOut, .networkConnectionLost, .secureConnectionFailed, .cancelled] {
        #expect(try await gaveUp([.failure(URLError(code)), .success((401, "{}"))]) == .gaveUp(.lost), "\(code)")
    }
}

@MainActor @Test func anOlderAnswerOpensNothing() async throws {
    for newer in [false, true] {
        let transport = StubbornTransport()
        let rig = Rig(transport)
        rig.unlocker.begin(try await rig.signed(transport))
        let loop = rig.unlocker.loop
        while transport.answer == nil { await Task.yield() }
        let late = transport.answer
        transport.answer = nil
        #expect(rig.unlocker.out)
        if newer { rig.unlocker.fail(.signing) } else { rig.unlocker.drop() }
        #expect(!rig.unlocker.out && !rig.unlocker.sendable)
        late?.resume()
        await loop?.value
        #expect(rig.opened.isEmpty)
        #expect(rig.unlocker.phase == (newer ? .gaveUp(.signing) : .idle))
    }
    let transport = StubbornTransport()
    let rig = Rig(transport)
    rig.unlocker.begin(try await rig.signed(transport))
    let old = rig.unlocker.loop
    while transport.answer == nil { await Task.yield() }
    let late = transport.answer
    transport.answer = nil
    rig.unlocker.begin(try await rig.signed(transport))
    while transport.answer == nil { await Task.yield() }
    late?.resume()
    await old?.value
    #expect(rig.opened.isEmpty && rig.unlocker.out)
    let loop = rig.unlocker.loop
    transport.answer?.resume()
    await loop?.value
    #expect(rig.opened == [token])
}

@MainActor @Test func leavingParksTheTries() async throws {
    let transport = ScriptedTransport([.failure(URLError(.cannotConnectToHost)), answered])
    let rig = Rig(transport)
    rig.unlocker.begin(try await rig.signed(transport))
    rig.unlocker.leave()
    await rig.unlocker.loop?.value
    #expect(transport.sent.isEmpty && rig.unlocker.sendable)
    rig.unlocker.come()
    await rig.unlocker.loop?.value
    #expect(transport.sent.count == 2 && rig.opened == [token])

    let late = Rig(ScriptedTransport([answered]))
    late.unlocker.begin(try await late.signed(transport))
    late.unlocker.leave()
    await late.unlocker.loop?.value
    late.clock.at += 91
    late.unlocker.come()
    #expect(!late.unlocker.sendable && late.unlocker.phase == .gaveUp(.slowFaceID))
}

@Test func theSignedTimeIsTheOneOnTheWire() async throws {
    struct SlowSigner: DeviceSigner {
        let inner = SoftSigner()
        var publicKey: Data { inner.publicKey }
        func sign(_ message: Data) async throws -> Data {
            try await Task.sleep(for: .milliseconds(300))
            return try await inner.sign(message)
        }
    }
    let made = try await client(FakeTransport(200, "{}")).signUnlock(with: SlowSigner())
    let sent = try #require(Int64(made.request.value(forHTTPHeaderField: "X-Broker-Time") ?? ""))
    #expect(sent == Int64(made.signedAt.timeIntervalSince1970 * 1000))
    #expect(Date().timeIntervalSince(made.signedAt) >= 0.3)
}

@Test func unlockSentences() {
    let rows: [(UnlockFailure, String)] = [
        (.offline, "This phone is offline."),
        (.unreachable, "Cannot reach the broker. Check that Tailscale is on."),
        (.webServer, "The broker's web server is not answering."),
        (.certificate, "The broker's certificate was refused."),
        (.clock, "This device's clock is off, or the broker just restarted. Try again in a moment."),
        (.lost, "The broker got this but its answer was lost. Try again."),
        (.refused, "The broker refused this device. If it repeats, the device may be revoked."),
        (.notAllowed, "The broker does not allow this from this device."),
        (.server(418), "The broker failed (HTTP 418)."),
        (.unreadable, "The broker's reply could not be read. The app may need an update."),
        (.slowFaceID, "Face ID took too long. Try again."),
    ]
    for (failure, sentence) in rows {
        #expect(failure.sentence == sentence)
        for word in ["pending", "decided", "Not sent"] { #expect(!sentence.contains(word)) }
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func answer(_ status: Int, _ body: String, unseen: Bool = false, skew: TimeInterval = 0) -> UnlockAnswer {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let response = HTTPURLResponse(url: URL(string: "https://broker.example.ts.net")!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Date": format.string(from: now.addingTimeInterval(skew))])!
        return .of(Data(body.utf8), response, unseen: unseen, now: now)
    }
    #expect(answer(401, "{}", skew: 116) == .failed(.clock, seen: true))
    #expect(answer(401, "{}", skew: -116) == .failed(.clock, seen: true))
    #expect(answer(401, "{}", unseen: true, skew: 116) == .failed(.lost, seen: true))
    #expect(answer(401, "{}", skew: 114) == .failed(.refused, seen: true))
    #expect(answer(401, #"{"code":"clock"}"#) == .failed(.clock, seen: true))
    #expect(answer(401, #"{"code":"other"}"#, skew: 116) == .failed(.refused, seen: true))
    #expect(answer(403, "") == .failed(.notAllowed, seen: true))
    #expect(answer(418, "") == .failed(.server(418), seen: true))
    #expect(answer(503, "") == .failed(.webServer, seen: false))
    #expect(answer(200, "no") == .failed(.unreadable, seen: true))
    #expect(answer(200, #"{"session":"\#(token)"}"#) == .opened(token))
}

@Test func facePromptsOnlyWhenItShould() {
    func asks(_ face: inout FaceAsk, active: Bool = true, signing: Bool = false, out: Bool = false, sendable: Bool = false,
              at now: TimeInterval = 0) -> Bool {
        face.take(active: active, signing: signing, out: out, sendable: sendable, at: now)
    }
    func expect(_ face: inout FaceAsk, _ want: [Bool], at now: TimeInterval = 0, _ note: Comment) {
        let got = want.map { _ in asks(&face, at: now) }
        #expect(got == want, note)
    }

    var none = FaceAsk()
    expect(&none, [false, false], "nothing happened")

    var start = FaceAsk()
    start.start(justEnrolled: false)
    expect(&start, [true, false, false], "start asks once")

    var enrolled = FaceAsk()
    enrolled.start(justEnrolled: true)
    expect(&enrolled, [false], "enrolling asks nothing")

    var back = FaceAsk()
    back.back(session: true, sendable: false)
    expect(&back, [false], "a session is kept")
    back.back(session: false, sendable: true)
    expect(&back, [false], "a request can still be sent")
    back.back(session: false, sendable: false)
    expect(&back, [true, false], "back while locked")

    var waits = FaceAsk()
    waits.ended(at: 0)
    let blocked = [asks(&waits, active: false), asks(&waits, signing: true), asks(&waits, out: true), asks(&waits, sendable: true)]
    #expect(blocked == [false, false, false, false])
    expect(&waits, [true, false], "an owed ask is kept")

    var tryOut = FaceAsk()
    tryOut.back(session: false, sendable: false)
    let whileOut = asks(&tryOut, out: true)
    #expect(!whileOut)
    tryOut.drop()
    expect(&tryOut, [false], "its session drops the ask")
    tryOut.back(session: false, sendable: false)
    let stillOut = asks(&tryOut, out: true)
    #expect(!stillOut)
    expect(&tryOut, [true, false], "its failure makes the ask")

    var signed = FaceAsk()
    signed.back(session: false, sendable: false)
    let whileSigning = asks(&signed, signing: true)
    #expect(!whileSigning)
    signed.drop()
    expect(&signed, [false], "a good signature drops the ask")

    var ended = FaceAsk()
    ended.ended(at: 100)
    expect(&ended, [true], at: 100, "the broker ended it")
    ended.ended(at: 699)
    expect(&ended, [false], at: 699, "again within ten minutes")
    ended.ended(at: 701)
    expect(&ended, [true], at: 701, "after ten minutes")
    ended.ended(at: 702)
    expect(&ended, [false], at: 702, "again")
    ended.back(session: false, sendable: false)
    expect(&ended, [true], at: 703, "back asks")
    ended.ended(at: 704)
    expect(&ended, [true], at: 704, "back clears the limit")
    ended.ended(at: 705)
    expect(&ended, [false], at: 705, "again")
    ended.start(justEnrolled: false)
    expect(&ended, [true], at: 706, "start asks")

    var locked = FaceAsk()
    locked.start(justEnrolled: false)
    locked.drop()
    expect(&locked, [false], "Lock now or Forget drops the ask")
}
