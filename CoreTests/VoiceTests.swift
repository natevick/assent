import Foundation
import Testing

private actor VoiceLog {
    var fetched: [Int] = []
    var decided: [String] = []
    var removed: [[String]] = []
    var asked: [String] = []

    func fetch(_ id: Int) { fetched.append(id) }
    func decide(_ entry: String) { decided.append(entry) }
    func remove(_ ids: [String]) { removed.append(ids) }
    func ask(_ prompt: String) { asked.append(prompt) }
}

private struct Declined: Error {}

private func request(_ id: Int, quick: Bool = true, fingerprint: String = "fp") -> DeviceRequest {
    try! JSONDecoder().decode(DeviceRequest.self, from: Data(requestJSON(id: id, quick: quick, fingerprint: fingerprint).utf8))
}

private func push(_ id: Int, at seconds: TimeInterval, _ identifier: String? = nil) -> DeliveredPush {
    DeliveredPush(identifier: identifier ?? "n\(id)", date: Date(timeIntervalSince1970: seconds), event: .approval(id))
}

private func desk(_ log: VoiceLog, delivered: [DeliveredPush], results: [Int: NotificationFetcher.Result],
                  blocked: ActionOutcome? = nil, outcome: ActionOutcome = .done, approveBlocked: Bool = false) -> VoiceDesk {
    VoiceDesk(
        blocked: { blocked },
        delivered: { delivered },
        fetch: { id in
            await log.fetch(id)
            return results[id] ?? .failed
        },
        decide: { decision, id, fingerprint in
            await log.decide("\(decision.rawValue) \(id) \(fingerprint)")
            return outcome
        },
        remove: { await log.remove($0) },
        approveBlocked: { approveBlocked })
}

@Test func theOldestWaitingApprovalIsChosen() async {
    let log = VoiceLog()
    let delivered = [push(9, at: 300), push(7, at: 100), .init(identifier: "a", date: Date(timeIntervalSince1970: 50), event: .alert("x", count: 1)),
                     push(8, at: 200), push(7, at: 400, "n7b")]
    let spoken = await desk(log, delivered: delivered, results: [7: .found(request(7)), 8: .found(request(8)), 9: .found(request(9))]).waiting()
    #expect(spoken == "3 waiting. Oldest: Approval #7: git fetch.")
    #expect(await log.fetched == [7])
    let acted = await desk(log, delivered: delivered, results: [7: .found(request(7, fingerprint: "f7"))]).act(.deny) { await log.ask($0) }
    #expect(acted == "Denied. 2 more waiting.")
    #expect(await log.decided == ["deny 7 f7"])
    #expect(await log.removed == [["n7", "n7b"]])
}

@Test func nothingWaitingSaysSo() async {
    let log = VoiceLog()
    #expect(await desk(log, delivered: [], results: [:]).waiting() == "Nothing is waiting in Assent.")
    #expect(await desk(log, delivered: [], results: [:]).act(.approve) { await log.ask($0) } == "Nothing is waiting in Assent.")
    #expect(await log.asked.isEmpty)
    #expect(await log.decided.isEmpty)
}

@Test func goneRequestsAreSkippedAndNotCounted() async {
    let log = VoiceLog()
    let delivered = [push(1, at: 10), push(2, at: 20), push(3, at: 30)]
    let results: [Int: NotificationFetcher.Result] = [1: .gone, 2: .found(request(2)), 3: .found(request(3))]
    #expect(await desk(log, delivered: delivered, results: results).waiting() == "2 waiting. Oldest: Approval #2: git fetch.")
    #expect(await log.fetched == [1, 2])
    #expect(await desk(log, delivered: [push(1, at: 10)], results: [1: .gone]).waiting() == "Nothing is waiting in Assent.")
}

@Test func approvalIsSentOnlyAfterConfirmation() async {
    let log = VoiceLog()
    let spoken = await desk(log, delivered: [push(5, at: 1)], results: [5: .found(request(5, fingerprint: "f5"))]).act(.approve) { prompt in
        #expect(await log.decided.isEmpty)
        await log.ask(prompt)
    }
    #expect(await log.asked == ["Approve Approval #5: git fetch?"])
    #expect(await log.decided == ["approve 5 f5"])
    #expect(spoken == "Approved.")
}

@Test func aDeclinedConfirmationSendsNothing() async {
    let log = VoiceLog()
    for decision in [Decision.approve, .deny] {
        let spoken = await desk(log, delivered: [push(5, at: 1)], results: [5: .found(request(5))]).act(decision) { _ in throw Declined() }
        #expect(spoken == "Nothing was sent.")
    }
    #expect(await log.decided.isEmpty)
    #expect(await log.removed.isEmpty)
}

@Test func approveIsRefusedWhenQuickApproveIsOff() async {
    let log = VoiceLog()
    let slow = desk(log, delivered: [push(5, at: 1)], results: [5: .found(request(5, quick: false))])
    #expect(await slow.act(.approve) { await log.ask($0) } == "Not sent. Open the app.")
    #expect(await log.asked.isEmpty)
    #expect(await log.decided.isEmpty)
    #expect(await slow.act(.deny) { await log.ask($0) } == "Denied.")
    #expect(await log.decided == ["deny 5 fp"])
}

@Test func errorsUseTheNotificationSentences() async {
    let log = VoiceLog()
    let delivered = [push(5, at: 1), push(6, at: 2)]
    for error in [BrokerError.stale, .gone, .uncertain, .clockOff, .unknownNode] {
        let outcome = ActionOutcome.of(error)
        guard case .replace(let sentence) = outcome else { Issue.record("no sentence for \(error)"); continue }
        let spoken = await desk(log, delivered: delivered, results: [5: .found(request(5))], outcome: outcome).act(.deny) { _ in }
        #expect(spoken == sentence)
    }
    #expect(await log.removed.isEmpty)
    #expect(await desk(log, delivered: delivered, results: [5: .failed]).waiting() == "Not sent. Open the app.")
    #expect(await desk(log, delivered: delivered, results: [5: .failed]).act(.deny) { await log.ask($0) } == "Not sent. Open the app.")
    #expect(await log.asked.isEmpty)
}

@Test func aTailnetThatIsNotReadySendsNothing() async {
    let log = VoiceLog()
    for (state, sentence) in [(TailnetState.signedOut, "Not sent. Built-in Tailscale is signed out. Open the app."),
                              (.starting, "Not sent. Built-in Tailscale did not connect. Open the app.")] {
        let blocked = desk(log, delivered: [push(5, at: 1)], results: [5: .found(request(5))], blocked: .tailnet(state))
        #expect(await blocked.waiting() == sentence)
        #expect(await blocked.act(.approve) { await log.ask($0) } == sentence)
    }
    #expect(await log.fetched.isEmpty)
    #expect(await log.asked.isEmpty)
    #expect(await log.decided.isEmpty)
}

@Test func aLockedPhoneOffCarPlayCannotApproveButCanDeny() async {
    let log = VoiceLog()
    let delivered = [push(7, at: 100)]
    let blocked = desk(log, delivered: delivered, results: [7: .found(request(7, fingerprint: "f7"))], approveBlocked: true)
    #expect(await blocked.act(.approve) { await log.ask($0) } == "Unlock your iPhone to approve, or connect to CarPlay.")
    #expect(await log.fetched.isEmpty)
    #expect(await log.asked.isEmpty)
    #expect(await log.decided.isEmpty)
    #expect(await blocked.act(.deny) { await log.ask($0) } == "Denied.")
    #expect(await log.decided == ["deny 7 f7"])
    let open = desk(log, delivered: delivered, results: [7: .found(request(7, fingerprint: "f7"))])
    #expect(await open.act(.approve) { await log.ask($0) } == "Approved.")
    #expect(await log.decided == ["deny 7 f7", "approve 7 f7"])
}
