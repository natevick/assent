import Foundation
import Testing

final class ReplyTransport: Transport, @unchecked Sendable {
    var replies: [(Int, String, [String: String])]
    var sent: [URLRequest] = []
    init(_ replies: [(Int, String, [String: String])]) { self.replies = replies }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sent.append(request)
        let (status, body, headers) = replies.count > 1 ? replies.removeFirst() : replies[0]
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
    var nonces: Set<String?> { Set(sent.map { $0.value(forHTTPHeaderField: "X-Broker-Nonce") }) }
}

final class Pauses: @unchecked Sendable { var taken: [Duration] = [] }

func patient(_ transport: any Transport, _ pauses: Pauses = Pauses()) -> DeviceClient {
    var made = client(transport)
    made.pause = { pauses.taken.append($0) }
    return made
}

let clockReply = (401, #"{"ok":false,"error":"device refused","code":"clock"}"#, [String: String]())
let okReply = (200, #"{"ok":true}"#, [String: String]())

@Test func eventsAreReadByTypeNotByTheShapeOfTheId() {
    #expect(PushEvent(["t": "approval", "id": "41"]) == .approval(41))
    #expect(PushEvent(["t": "approval", "id": 41]) == .approval(41))
    #expect(PushEvent(["t": "approval", "id": "999999999999999"]) == .approval(999_999_999_999_999))
    #expect(PushEvent(["t": "alert", "id": "0123456789"]) == .alert("0123456789", count: 1))
    #expect(PushEvent(["t": "alert", "id": "41"])?.opens == .alerts)
    #expect(PushEvent(["t": "alert", "id": "ab", "n": 3]) == .alert("ab", count: 3))
    #expect(PushEvent(["t": "devicecode", "id": "c_1-x"]) == .deviceCode("c_1-x"))
    #expect(PushEvent(["t": "devicecode", "id": "7"])?.opens == .alerts)
    #expect(PushEvent(["t": "approval", "id": 41])?.opens == .approval(41))
    #expect(PushEvent(["t": "clear", "id": "41"]) == .clear(.approval, "41"))
    #expect(PushEvent(["t": "alert-clear", "id": "41"]) == .clear(.alert, "41"))
    #expect(PushEvent(["t": "devicecode-clear", "id": "41"]) == .clear(.devicecode, "41"))
    #expect(PushEvent(["t": "alert-clear", "id": "41"])?.opens == nil)
}

@Test func oddCountsAreOne() {
    for n: Any in [0, -2, "3", 1.5] { #expect(PushEvent(["t": "alert", "id": "a", "n": n]) == .alert("a", count: 1)) }
}

@Test func anythingElseIsNoEvent() {
    let odd: [[AnyHashable: Any]] = [[:], ["id": 41], ["t": "other", "id": "a"], ["t": "approval"], ["t": "approval", "id": "ab"], ["t": "approval", "id": -1],
                                     ["t": "approval", "id": "1234567890123456"], ["t": "approval", "id": 1_234_567_890_123_456], ["t": "alert", "id": 41],
                                     ["t": "alert", "id": ""], ["t": "alert", "id": "a b"], ["t": "alert", "id": String(repeating: "a", count: 33)],
                                     ["t": "alert-clear", "id": "a/b"], ["t": "clear", "id": "ab"]]
    for info in odd { #expect(PushEvent(info) == nil, "\(info)") }
    #expect(PushEvent(["t": "alert", "id": String(repeating: "a", count: 32)]) != nil)
}

@Test func theReplacementIsAnApprovalThatOpensAndClears() {
    #expect(PushEvent(PushEvent.approvalInfo(52)) == .approval(52))
    let pushes = [DeliveredPush(identifier: "x", date: .now, event: .approval(52))]
    #expect(Delivered.cleared(by: .clear(.approval, "52"), among: pushes) == ["x"])
}

@Test func aReceiptSendsExactlyTypeAndId() async throws {
    for (event, type) in [(PushEvent.alert("a1", count: 2), "alert"), (.deviceCode("a1"), "devicecode")] {
        let transport = ReplyTransport([okReply])
        try await patient(transport).receipt(event, with: SoftSigner())
        #expect(transport.sent.count == 1)
        #expect(transport.sent[0].httpMethod == "POST")
        #expect(transport.sent[0].url?.path() == "/api/device/receipt")
        let body = try #require(try JSONSerialization.jsonObject(with: transport.sent[0].httpBody!) as? [String: String])
        #expect(body == ["t": type, "id": "a1"])
    }
    let transport = ReplyTransport([okReply])
    try await patient(transport).receipt(.approval(1), with: SoftSigner())
    try await patient(transport).receipt(.clear(.alert, "a1"), with: SoftSigner())
    #expect(transport.sent.isEmpty)
}

@Test func aReceiptIsSignedAgainOnceAfterOneSecondOnClockOnly() async throws {
    let pauses = Pauses()
    let transport = ReplyTransport([clockReply, okReply])
    try await patient(transport, pauses).receipt(.alert("a1", count: 1), with: SoftSigner())
    #expect(transport.sent.count == 2 && transport.nonces.count == 2)
    #expect(pauses.taken == [.seconds(1)])
    for status in [400, 401, 403, 404, 409, 500, 503] {
        let refused = ReplyTransport([(status, "{}", [:])])
        await #expect(throws: BrokerError.self) { try await patient(refused).receipt(.alert("a1", count: 1), with: SoftSigner()) }
        #expect(refused.sent.count == 1, "\(status)")
    }
    for code in [URLError.Code.timedOut, .networkConnectionLost, .cannotFindHost] {
        let lost = ScriptedTransport([.failure(URLError(code)), .success((200, #"{"ok":true}"#))])
        await #expect(throws: BrokerError.self) { try await patient(lost).receipt(.alert("a1", count: 1), with: SoftSigner()) }
        #expect(lost.sent.count == 1)
    }
    let always = ReplyTransport([clockReply])
    await #expect(throws: BrokerError.clockOff) { try await patient(always).receipt(.alert("a1", count: 1), with: SoftSigner()) }
    #expect(always.sent.count == 2)
}

struct SlowTransport: Transport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: .seconds(60))
        throw URLError(.timedOut)
    }
}

@Test func aReceiptGivesUpAfterEightSeconds() async {
    let began = ContinuousClock.now
    await #expect(throws: BrokerError.self) { try await client(SlowTransport()).receipt(.alert("a1", count: 1), with: SoftSigner()) }
    let took = began.duration(to: .now)
    #expect(took > .seconds(7) && took < .seconds(9))
}

private func decide(_ transport: any Transport, _ key: KeyKind?, _ pauses: Pauses = Pauses()) async throws {
    let made = patient(transport, pauses)
    if let key {
        try await made.decide(id: 41, fingerprint: "abc", .deny, with: SoftSigner(), key: key)
    } else {
        try await made.decide(id: 41, fingerprint: "abc", .deny, with: SoftSigner())
    }
}

@Test func aDecisionIsSignedAgainOnceOnClock() async throws {
    for key in [KeyKind.read, .quick] {
        let pauses = Pauses()
        let transport = ReplyTransport([clockReply, okReply])
        try await decide(transport, key, pauses)
        #expect(transport.sent.count == 2 && transport.nonces.count == 2)
        #expect(transport.sent[0].httpBody == transport.sent[1].httpBody)
        #expect(pauses.taken == [.seconds(3)])
        let always = ReplyTransport([clockReply])
        await #expect(throws: BrokerError.clockOff) { try await decide(always, key) }
        #expect(always.sent.count == 2)
    }
}

@Test func theFullKeyNeverSignsTwice() async {
    for key in [KeyKind.full, nil] {
        let transport = ReplyTransport([clockReply, okReply])
        await #expect(throws: BrokerError.clockOff) { try await decide(transport, key) }
        #expect(transport.sent.count == 1)
    }
    let unlock = ReplyTransport([clockReply, okReply])
    await #expect(throws: BrokerError.clockOff) { try await patient(unlock).unlock(with: SoftSigner()) }
    let token = ReplyTransport([clockReply, okReply])
    await #expect(throws: BrokerError.clockOff) { try await patient(token).setPush(token: "", env: "", with: SoftSigner()) }
    #expect(unlock.sent.count == 1 && token.sent.count == 1)
}

@Test func noOtherRefusalResendsADecision() async {
    for key in [KeyKind.read, .quick, .full] {
        for (status, body) in [(401, "{}"), (401, #"{"code":"other"}"#), (403, "{}"), (404, "{}"), (409, "{}"), (409, #"{"code":"stale"}"#), (409, #"{"code":"gone"}"#),
                               (409, #"{"code":"clock"}"#), (500, "{}"), (502, "{}"), (503, "{}"), (200, "{}")] {
            let transport = ReplyTransport([(status, body, [:]), okReply])
            await #expect(throws: BrokerError.self) { try await decide(transport, key) }
            #expect(transport.sent.count == 1, "\(key) \(status) \(body)")
        }
    }
}

@Test func anUncertainDecisionIsNotResent() async {
    for code in [URLError.Code.timedOut, .networkConnectionLost, .cannotFindHost] {
        let transport = ScriptedTransport([.failure(URLError(code)), .success((200, #"{"ok":true}"#))])
        await #expect(throws: BrokerError.self) { try await decide(transport, .read) }
        #expect(transport.sent.count == 1)
    }
}

@Test func theDateFallbackIsClockOffAndNeverResends() async {
    let transport = ReplyTransport([(401, "{}", ["Date": "Thu, 01 Jan 2015 00:00:00 GMT"]), okReply])
    await #expect(throws: BrokerError.clockOff) { try await decide(transport, .read) }
    #expect(transport.sent.count == 1)
}

@Test func theDateFallbackStartsAboveOneHundredFifteenSeconds() async {
    let date = Date(timeIntervalSince1970: 1_420_070_400)
    for (ahead, want) in [(115.0, BrokerError.deviceRefused), (116, .clockOff), (-115, .deviceRefused), (-116, .clockOff)] {
        var made = patient(ReplyTransport([(401, "{}", ["Date": "Thu, 01 Jan 2015 00:00:00 GMT"])]))
        made.now = { date.addingTimeInterval(ahead) }
        let frozen = made
        await #expect(throws: want) { try await frozen.unlock(with: SoftSigner()) }
    }
}

@Test func clockIsNotADeviceRefusal() async {
    await #expect(throws: BrokerError.clockOff) { try await decide(ReplyTransport([clockReply]), .full) }
    await #expect(throws: BrokerError.deviceRefused) { try await decide(ReplyTransport([(401, "{}", [:])]), .full) }
    await #expect(throws: BrokerError.deviceRefused) {
        try await decide(ReplyTransport([(401, #"{"code":"other"}"#, ["Date": "Thu, 01 Jan 2015 00:00:00 GMT"])]), .full)
    }
}

@Test func aBearerPostIsSentOnce() async {
    for (status, body) in [(401, clockReply.1), (409, "{}"), (503, "{}")] {
        let transport = ReplyTransport([(status, body, [:]), okReply])
        await #expect(throws: BrokerError.self) { try await patient(transport).dismissAlert("a1", session: "s") }
        #expect(transport.sent.count == 1)
    }
}

@Test func aFetchIsSignedAgainOnClockAndAtMostThreeTimes() async {
    let pauses = Pauses()
    let transport = ReplyTransport([clockReply, (200, requestJSON(), [:])])
    let once = NotificationFetcher(client: patient(transport, pauses), signer: SoftSigner(), pause: .milliseconds(1))
    guard case .found = await once.request(41) else { Issue.record("not found"); return }
    #expect(transport.sent.count == 2 && transport.nonces.count == 2 && pauses.taken == [.seconds(3)])
    let odd = ReplyTransport([clockReply, (401, "{}", [:]), clockReply, (200, requestJSON(), [:])])
    let capped = NotificationFetcher(client: patient(odd), signer: SoftSigner(), pause: .milliseconds(1))
    #expect(await capped.request(41) == .failed)
    #expect(odd.sent.count == 3)
}

@Test func anUnavailableRequestIsTriedAgainAndNeverGone() async {
    let transport = ReplyTransport([(503, "{}", [:]), (503, "{}", [:]), (200, requestJSON(), [:])])
    let quick = NotificationFetcher(client: patient(transport), signer: SoftSigner(), pause: .milliseconds(1), downPause: .milliseconds(1))
    guard case .found = await quick.request(41) else { Issue.record("not found"); return }
    #expect(transport.sent.count == 3)
    #expect(NotificationFetcher(client: patient(transport), signer: SoftSigner()).downPause == .seconds(2))
}

@Test func anUnavailableBrokerFailsWithinTheBudget() async {
    let began = ContinuousClock.now
    let transport = ReplyTransport([(503, "{}", [:])])
    #expect(await NotificationFetcher(client: patient(transport), signer: SoftSigner()).request(41) == .failed)
    #expect(began.duration(to: .now) <= .seconds(18))
    #expect((7...9).contains(transport.sent.count))
}

@Test func eachConflictIsItsOwnError() async {
    for (body, want) in [(#"{"code":"stale"}"#, BrokerError.stale), (#"{"code":"gone"}"#, .gone), ("{}", .changed), (#"{"code":"x"}"#, .changed), ("<html>", .changed)] {
        await #expect(throws: want) { try await decide(ReplyTransport([(409, body, [:])]), .read) }
    }
}

@Test func notificationSentences() {
    #expect(ActionOutcome.of(.stale) == .replace("Changed. Open the app."))
    #expect(ActionOutcome.of(.gone) == .replace("No longer waiting"))
    #expect(ActionOutcome.of(.changed) == .replace("Not sent. Open the app."))
    #expect(ActionOutcome.of(.brokerDown) == .replace("Not sent. Open the app."))
    #expect(ActionOutcome.of(.clockOff) == .replace("Not sent. This device's clock is off."))
}

@Test func appSentencesDifferAndNeverClaimADecision() {
    let errors: [BrokerError] = [.stale, .gone, .changed, .brokerDown]
    #expect(errors.map(\.sentence) == ["This changed. Nothing was decided. Go back and open it again.", "No longer waiting. Nothing was decided here.",
                                       "Not sent. The broker just reconnected and cannot tell whether this is still waiting.",
                                       "The broker is down. Nothing was decided."])
    #expect(DeviceRequest.notListed == "No longer listed.")
    let all: [BrokerError] = errors + [.signing, .notSent, .uncertain, .clockOff, .deviceRefused, .notAllowed, .missing, .locked, .refused(""), .server(500), .unreadable]
    for error in all {
        let text = error.sentence.lowercased()
        #expect(!text.contains("already decided") && !text.contains("approved") && !text.contains("denied") && !text.contains("minutes"), "\(text)")
    }
    #expect(!BrokerError.clockOff.sentence.contains("revoked"))
    for error in [BrokerError.changed, .stale, .gone] { #expect(error.dismissSentence == "That alert is no longer listed.") }
    #expect(BrokerError.notSent.dismissSentence == BrokerError.notSent.sentence)
}

@Test func aClearRemovesOnlyItsOwnTypeAndId() {
    let events: [(String, PushEvent)] = [("p", .approval(41)), ("a", .alert("41", count: 1)), ("c", .deviceCode("41")), ("b", .alert("42", count: 1))]
    let pushes = events.map { DeliveredPush(identifier: $0.0, date: .now, event: $0.1) }
    #expect(Delivered.cleared(by: .clear(.approval, "41"), among: pushes) == ["p"])
    #expect(Delivered.cleared(by: .clear(.alert, "41"), among: pushes) == ["a"])
    #expect(Delivered.cleared(by: .clear(.devicecode, "41"), among: pushes) == ["c"])
    #expect(Delivered.cleared(by: .clear(.alert, "43"), among: pushes).isEmpty)
    #expect(Delivered.cleared(by: .alert("41", count: 1), among: pushes).isEmpty)
}

private let old = Date(timeIntervalSince1970: 1000)
private let loadStarted = Date(timeIntervalSince1970: 2000)

private func alertItem(_ id: String, read: Bool = false) -> BrokerAlert {
    BrokerAlert(id: id, at: 0, text: "", session: "", status: "", pane: "", read: read)
}

private func facts(_ unread: [String] = ["keep"], codes: Set<String>? = [], rev: UInt64 = 5) -> RemovalFacts {
    RemovalFacts(unlocked: true, live: true, connected: true, summary: AlertsSummary(total: unread.count, unread: unread.count, rev: rev),
                 loaded: LoadedAlerts(alerts: unread.map { alertItem($0) }, revBefore: rev, revAfter: rev), codes: codes)
}

private func push(_ id: String, _ event: PushEvent, at date: Date = old) -> DeliveredPush {
    DeliveredPush(identifier: id, date: date, event: event)
}

private let gone = push("gone", .alert("gone", count: 1))
private let kept = push("kept", .alert("keep", count: 1))
private let codePush = push("code", .deviceCode("c1"))
private let approval = push("approval", .approval(41))

private func removed(_ facts: RemovalFacts, _ delivered: [DeliveredPush] = [gone, kept, codePush, approval], after: TimeInterval = 5) -> [String] {
    var watch = RemovalWatch()
    _ = watch.due(facts, delivered, at: 100)
    let due = watch.due(facts, delivered, at: 100 + after)
    return watch.confirmed(due, facts, loadStarted: loadStarted)
}

@Test func onlyAbsentAlertsAndCodesAreRemovedAfterTheWait() {
    #expect(removed(facts()) == ["gone", "code"])
    #expect(removed(facts(codes: ["c1"])) == ["gone"])
    #expect(removed(facts(["keep", "gone"])) == ["code"])
}

@Test func aReadAlertCountsAsAbsent() {
    var now = facts()
    now.summary = AlertsSummary(total: 2, unread: 1, rev: 5)
    now.loaded = LoadedAlerts(alerts: [alertItem("keep"), alertItem("gone", read: true)], revBefore: 5, revAfter: 5)
    #expect(removed(now) == ["gone", "code"])
}

@Test func nothingIsRemovedBeforeFiveSeconds() {
    #expect(removed(facts(), after: 4.9).isEmpty)
    #expect(removed(facts(), after: 5) == ["gone", "code"])
}

@Test func nothingIsRemovedWhileLockedOrNotLive() {
    for field in [\RemovalFacts.unlocked, \.live] {
        var now = facts()
        now[keyPath: field] = false
        #expect(removed(now).isEmpty)
    }
}

@Test func nothingIsRemovedWhileDisconnected() {
    var now = facts()
    now.connected = false
    #expect(removed(now).isEmpty)
}

@Test func missingFactsRemoveNothingOfTheirKind() {
    var now = facts()
    now.summary = nil
    #expect(removed(now) == ["code"])
    now = facts()
    now.loaded = nil
    #expect(removed(now) == ["code"])
    #expect(removed(facts(codes: nil)) == ["gone"])
}

@Test func disagreeingTotalsRemoveNoAlerts() {
    for summary in [AlertsSummary(total: 2, unread: 1, rev: 5), AlertsSummary(total: 1, unread: 0, rev: 5)] {
        var now = facts()
        now.summary = summary
        #expect(removed(now) == ["code"])
    }
}

@Test func aChangedRevisionRemovesNoAlerts() {
    for (before, after, summary) in [(4, 5, 5), (5, 4, 5), (5, 5, 6)] as [(UInt64, UInt64, UInt64)] {
        var now = facts()
        now.loaded = LoadedAlerts(alerts: [alertItem("keep")], revBefore: before, revAfter: after)
        now.summary = AlertsSummary(total: 1, unread: 1, rev: summary)
        #expect(removed(now) == ["code"], "\(before) \(after) \(summary)")
    }
}

@Test func anInterruptedWaitStartsAgain() {
    for field in [\RemovalFacts.unlocked, \.live, \.connected] {
        var watch = RemovalWatch()
        var bad = facts()
        bad[keyPath: field] = false
        _ = watch.due(facts(), [gone, codePush], at: 100)
        watch.note(bad)
        #expect(watch.due(facts(), [gone, codePush], at: 105).isEmpty)
        #expect(watch.due(facts(), [gone, codePush], at: 109.9).isEmpty)
        #expect(watch.due(facts(), [gone, codePush], at: 110) == [gone, codePush])
    }
}

@Test func anIdThatComesBackStartsTheWaitAgain() {
    var watch = RemovalWatch()
    _ = watch.due(facts(), [gone], at: 100)
    watch.note(facts(["keep", "gone"]))
    #expect(watch.due(facts(), [gone], at: 106).isEmpty)
}

@Test func anInterruptionDuringTheLastLoadRemovesNothing() {
    var watch = RemovalWatch()
    _ = watch.due(facts(), [gone], at: 100)
    let due = watch.due(facts(), [gone], at: 105)
    #expect(due == [gone])
    var bad = facts()
    bad.connected = false
    watch.note(bad)
    #expect(watch.confirmed(due, facts(), loadStarted: loadStarted).isEmpty)
    #expect(watch.confirmed(due, facts(["keep", "gone"]), loadStarted: loadStarted).isEmpty)
}

@Test func theLastLookMustStillFindItAbsent() {
    var watch = RemovalWatch()
    _ = watch.due(facts(), [gone, codePush], at: 100)
    let due = watch.due(facts(), [gone, codePush], at: 105)
    #expect(watch.confirmed(due, facts(["keep", "gone"], codes: ["c1"]), loadStarted: loadStarted).isEmpty)
    #expect(watch.confirmed(due, facts(codes: ["c1"]), loadStarted: loadStarted) == ["gone"])
}

@Test func onlyPushesDeliveredBeforeTheLastLoadAreRemoved() {
    #expect(removed(facts(), [push("late", .alert("gone", count: 1), at: loadStarted)]).isEmpty)
    #expect(removed(facts(), [push("late", .deviceCode("c1"), at: loadStarted.addingTimeInterval(1))]).isEmpty)
    #expect(removed(facts(), [push("early", .alert("gone", count: 1), at: loadStarted.addingTimeInterval(-1))]) == ["early"])
}

@Test func aGroupedAlertStaysWhileAnyAlertIsUnread() {
    let grouped = push("grouped", .alert("gone", count: 3))
    #expect(removed(facts(), [grouped]).isEmpty)
    #expect(removed(facts([]), [grouped]) == ["grouped"])
}
