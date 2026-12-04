import Foundation
import Testing

private let previewURL = ProcessInfo.processInfo.environment["BROKER_PREVIEW_URL"].flatMap(URL.init(string:))
private let previewHost = ProcessInfo.processInfo.environment["BROKER_PREVIEW_HOST"].flatMap { BrokerHost($0) }

@Suite(.serialized, .enabled(if: previewURL != nil && previewHost != nil))
struct LiveTests {
    private var enroller: Enroller { Enroller(transport: HTTPTransport(), baseURL: { _ in previewURL! }) }

    private func issue() async throws -> EnrollCode {
        let (data, _) = try await URLSession.shared.data(from: previewURL!.appending(path: "__code"))
        return try #require(EnrollCode(String(decoding: data, as: UTF8.self)))
    }

    @Test func theServerTakesACodeOnce() async throws {
        let code = try await issue()
        let done = try await enroller.enroll(host: previewHost!, code: code, label: "Swift", signers: softSigners())
        #expect(!done.deviceID.isEmpty)
        await #expect(throws: EnrollError.codeRefused) {
            try await enroller.enroll(host: previewHost!, code: code, label: "Swift", signers: softSigners())
        }
    }

    @Test func aProofForAnotherOriginIsRefusedAndKeepsTheCode() async throws {
        let code = try await issue()
        await #expect(throws: EnrollError.keysRefused) {
            try await enroller.enroll(host: BrokerHost("other.example.ts.net")!, code: code, label: "x", signers: softSigners())
        }
        _ = try await enroller.enroll(host: previewHost!, code: code, label: "x", signers: softSigners())
    }

    @Test func reusedKeysAreAConflict() async throws {
        let signers = softSigners()
        _ = try await enroller.enroll(host: previewHost!, code: try await issue(), label: "x", signers: signers)
        let code = try await issue()
        do {
            _ = try await enroller.enroll(host: previewHost!, code: code, label: "x", signers: signers)
            Issue.record("the same keys enrolled twice")
        } catch EnrollError.conflict {}
    }

    @Test func theExtensionReadsTheRequestAndItsSessionWithOnlyTheReadKey() async throws {
        let signers = softSigners()
        let enrolled = try await enroller.enroll(host: previewHost!, code: try await issue(), label: "x", signers: signers)
        let client = DeviceClient(enrollment: enrolled, transport: HTTPTransport(), baseURL: previewURL!)
        _ = try await URLSession.shared.data(from: URL(string: previewURL!.absoluteString + "/__add?id=91")!)
        let fetcher = NotificationFetcher(client: client, signer: signers.read)
        guard case .found(let found) = await fetcher.request(91) else { Issue.record("not found"); return }
        #expect(found.command == "git fetch --all")
        #expect(found.offersQuickApprove)
        #expect(await fetcher.sessionTail(91)?.isEmpty == false)
        #expect(await fetcher.request(92) == .gone)

        _ = try await URLSession.shared.data(from: URL(string: previewURL!.absoluteString + "/__add?id=93&root=1")!)
        guard case .found(let root) = await fetcher.request(93) else { Issue.record("not found"); return }
        #expect(!root.offersQuickApprove)
        await #expect(throws: BrokerError.notAllowed) {
            try await client.decide(id: 91, fingerprint: found.pending.fingerprint, .approve, with: signers.read)
        }
        await #expect(throws: BrokerError.notAllowed) {
            try await client.decide(id: 93, fingerprint: root.pending.fingerprint, .approve, with: signers.quick)
        }
        for (id, fingerprint) in [(91, found.pending.fingerprint), (93, root.pending.fingerprint)] {
            try await client.decide(id: id, fingerprint: fingerprint, .deny, with: signers.read)
        }
    }

    private func unlocked() async throws -> (client: DeviceClient, session: String) {
        try await fixture("__revoke")
        let signers = softSigners()
        let enrolled = try await enroller.enroll(host: previewHost!, code: try await issue(), label: "x", signers: signers)
        let client = DeviceClient(enrollment: enrolled, transport: HTTPTransport(), baseURL: previewURL!)
        return (client, try await client.unlock(with: signers.full))
    }

    @discardableResult private func fixture(_ path: String) async throws -> String {
        let (data, _) = try await URLSession.shared.data(from: URL(string: previewURL!.absoluteString + "/" + path)!)
        return String(decoding: data, as: UTF8.self)
    }

    private func state(_ client: DeviceClient, _ session: String) async throws -> BrokerState {
        let (data, response) = try await HTTPTransport().send(client.bearer("GET", "/api/state", session: session))
        #expect(response.statusCode == 200)
        return try JSONDecoder().decode(BrokerState.self, from: data)
    }

    private func unlockCounts() async throws -> [Int] {
        try await fixture("__unlocks").split(separator: " ").compactMap { Int($0) }
    }

    @MainActor private func unlockRun(_ net: String, then next: String? = nil) async throws -> (opened: [String], phase: Unlocker.Phase, client: DeviceClient) {
        try await fixture("__revoke")
        let signers = softSigners()
        let enrolled = try await enroller.enroll(host: previewHost!, code: try await issue(), label: "x", signers: signers)
        let client = DeviceClient(enrollment: enrolled, transport: HTTPTransport(), baseURL: previewURL!)
        try await fixture("__net?reset=1&unlock=\(net)")
        let unlocker = Unlocker(transport: HTTPTransport())
        var opened: [String] = []
        unlocker.onOpen = { opened.append($0) }
        unlocker.begin(try await client.signUnlock(with: signers.full))
        let loop = unlocker.loop
        if let next {
            try await Task.sleep(for: .seconds(2))
            try await fixture("__net?unlock=\(next)")
        }
        await loop?.value
        try await fixture("__net")
        return (opened, unlocker.phase, client)
    }

    @MainActor @Test func anUnlockSurvivesDroppedConnections() async throws {
        let run = try await unlockRun("refuse", then: "")
        #expect(run.opened.count == 1)
        let counts = try await unlockCounts()
        #expect(counts[0] >= 2 && counts[1] == 1 && counts[2] == 1)
        _ = try await state(run.client, try #require(run.opened.first))
    }

    @MainActor @Test func aLostUnlockAnswerNeedsAnotherFaceID() async throws {
        let run = try await unlockRun("lose")
        #expect(run.opened.isEmpty)
        #expect(run.phase == .gaveUp(.lost))
        let counts = try await unlockCounts()
        #expect(counts[1] == 1 && counts[2] == 1)
    }

    @MainActor @Test func aResentUnlockMakesOneSession() async throws {
        let run = try await unlockRun("busy")
        let session = try #require(run.opened.first)
        #expect(run.opened.count == 1)
        let counts = try await unlockCounts()
        #expect(counts == [2, 1, 1])
        _ = try await state(run.client, session)
    }

    @Test func theStateCarriesActivityAlertsAndMode() async throws {
        let (client, session) = try await unlocked()
        try await fixture("__activity")
        try await fixture("__alerts")
        try await fixture("__mode?mode=lockdown")
        var got = try await state(client, session)
        for _ in 0..<20 where (got.activity ?? []).count < 5 {
            try await Task.sleep(for: .milliseconds(100))
            got = try await state(client, session)
        }
        let rows = try #require(got.activity)
        #expect(rows.contains { $0.command == "echo row-allowed" && ActivityFilter.allowed.includes($0) && $0.sessionStatus == "verified" })
        #expect(rows.contains { $0.command == "echo row-denied" && ActivityFilter.denied.includes($0) })
        #expect(rows.contains { $0.command == "echo row-grant" && ActivityFilter.grants.includes($0) })
        #expect(rows.contains { $0.command == "echo row-timeout" && ActivityFilter.timeouts.includes($0) && Age.date($0.timestamp) != nil })
        #expect(rows.contains { $0.raw == "row-raw" })
        #expect(got.alerts?.unread == 2)
        #expect(got.badge == 4)
        #expect(got.deviceCodes?.map { $0.safeURL != nil } == [true, false])
        #expect(got.mode.mode == "lockdown")
        try await fixture("__mode?mode=normal")
        try await fixture("__noalerts")
    }

    @Test func dismissingAnAlertMarksItReadAndReachesTheBrokerWithItsId() async throws {
        let (client, session) = try await unlocked()
        try await fixture("__alerts")
        let before = try await fixture("__frames?type=alerts.dismiss")
        try await client.dismissAlert("a2", session: session)
        let alerts = try await client.alerts(session: session)
        #expect(Dictionary(uniqueKeysWithValues: alerts.map { ($0.id, $0.read) }) == ["a1": false, "a2": true])
        #expect(try await fixture("__frames?type=alerts.dismiss") == before + "{\"id\":\"a2\"}\n")
        try await fixture("__noalerts")
    }

    @Test func dismissingAnUnlistedAlertIsChanged() async throws {
        let (client, session) = try await unlocked()
        let before = try await fixture("__frames?type=alerts.dismiss")
        await #expect(throws: BrokerError.changed) { try await client.dismissAlert("nope", session: session) }
        #expect(try await fixture("__frames?type=alerts.dismiss") == before)
    }

    @Test func aWeakerModeIsRefusedWithoutConfirmation() async throws {
        let (client, session) = try await unlocked()
        try await fixture("__mode?mode=lockdown")
        let before = try await fixture("__frames?type=mode.set")
        await #expect(throws: BrokerError.server(400)) { try await client.setMode("normal", confirm: false, session: session) }
        await #expect(throws: BrokerError.server(400)) { try await client.setMode("bypass", duration: .hour, confirm: false, session: session) }
        await #expect(throws: BrokerError.server(400)) { try await client.setMode("bypass", confirm: true, session: session) }
        #expect(try await fixture("__frames?type=mode.set") == before)
        try await client.setMode("normal", confirm: true, session: session)
        #expect(try await fixture("__frames?type=mode.set") == before + "{\"mode\":\"normal\"}\n")
        #expect(try await state(client, session).mode.mode == "normal")
    }

    @Test func aboutIsReadWithTheSession() async throws {
        let (client, session) = try await unlocked()
        let about = try await client.about(session: session)
        #expect(about.version == (try await fixture("__version")))
        #expect(about.approvalMachines == ["norm"])
        await #expect(throws: BrokerError.locked) { try await client.about(session: String(repeating: "a", count: 32)) }
    }

    private func pushed() async throws -> (client: DeviceClient, signers: DeviceSigners) {
        try await fixture("__revoke")
        let signers = softSigners()
        let enrolled = try await enroller.enroll(host: previewHost!, code: try await issue(), label: "x", signers: signers)
        let client = DeviceClient(enrollment: enrolled, transport: HTTPTransport(), baseURL: previewURL!)
        try await client.setPush(token: String(repeating: "ab", count: 32), env: "sandbox", with: signers.read)
        return (client, signers)
    }

    private func until(_ path: String, _ want: String) async throws {
        var got = ""
        for _ in 0..<80 {
            got = try await fixture(path)
            if got == want { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(got == want, "\(path)")
    }

    private func fresh(_ prefix: String) -> String { prefix + UUID().uuidString.prefix(8).lowercased() }

    @Test func aReceiptReachesTheServerForAnAlertAndADeviceCode() async throws {
        let (client, signers) = try await pushed()
        let (alert, code) = (fresh("a"), fresh("c"))
        try await fixture("__list?alerts=\(alert)&codes=\(code)")
        for (type, id, event) in [("alert", alert, PushEvent.alert(alert, count: 1)), ("devicecode", code, .deviceCode(code))] {
            try await until("__pushed?t=\(type)&id=\(id)", "true")
            #expect(try await fixture("__acked?t=\(type)&id=\(id)") == "false")
            try await client.receipt(event, with: signers.read)
            #expect(try await fixture("__acked?t=\(type)&id=\(id)") == "true")
        }
        try await fixture("__noalerts")
    }

    @Test func anUnknownReceiptIsMissing() async throws {
        let (client, signers) = try await pushed()
        await #expect(throws: BrokerError.missing) { try await client.receipt(.alert(fresh("a"), count: 1), with: signers.read) }
    }

    @Test func aWrongFingerprintIsStale() async throws {
        let (client, signers) = try await pushed()
        try await fixture("__add?id=94")
        await #expect(throws: BrokerError.stale) { try await client.decide(id: 94, fingerprint: "wrong", .deny, with: signers.read, key: .read) }
        try await fixture("__remove?id=94")
    }

    @Test func anUnlistedRequestIsGone() async throws {
        let (client, signers) = try await pushed()
        try await until("__settled", "true")
        await #expect(throws: BrokerError.gone) { try await client.decide(id: 95, fingerprint: "x", .deny, with: signers.read, key: .read) }
    }

    @Test func aFetchSurvivesABrokerOutage() async throws {
        let (client, signers) = try await pushed()
        try await fixture("__add?id=96")
        try await fixture("__down")
        var hurried = client
        hurried.pause = { _ in }
        #expect(await NotificationFetcher(client: hurried, signer: signers.read).request(96) == .failed)
        async let waiting = NotificationFetcher(client: client, signer: signers.read).request(96)
        try await Task.sleep(for: .seconds(3))
        try await fixture("__up?add=96")
        guard case .found(let found) = await waiting else { Issue.record("not found"); return }
        #expect(found.pending.id == 96)
        try await fixture("__remove?id=96")
        try await until("__settled", "true")
    }

    @Test func aClockSixtySecondsAheadIsClockOff() async throws {
        let (client, signers) = try await pushed()
        var ahead = client
        ahead.now = { Date().addingTimeInterval(60) }
        ahead.pause = { _ in }
        await #expect(throws: BrokerError.clockOff) { try await ahead.unlock(with: signers.full) }
        await #expect(throws: BrokerError.clockOff) { try await ahead.get("/api/device/pending", signer: signers.read, timeout: 8) }
    }

    private func starting(_ query: String = "") async throws -> (client: DeviceClient, signers: DeviceSigners) {
        let made = try await pushed()
        try await fixture("__list?alerts=s1")
        try await fixture("__sessions?" + query)
        return made
    }

    private func request(_ alert: String = "s1", message: String = "edited text") -> SessionRequest {
        SessionRequest(alert: alert, machine: "local", label: "Live start", cwd: "/srv/web", kind: "claude", prompt: message)
    }

    private func argv() async throws -> [[String]] {
        try await fixture("__argv").split(separator: "\n").map { try JSONDecoder().decode([String].self, from: Data($0.utf8)) }
    }

    @Test func aStartReachesTheServerWithTheEditedText() async throws {
        let (client, signers) = try await starting()
        let options = try await client.sessionOptions(session: client.unlock(with: signers.full))
        #expect(options.usable && options.machines.first == "")
        #expect(options.directories(on: "") == ["/home/natevick/app", "/srv/web"])
        #expect(options.directories(on: "norm") == ["/home/norm/app"])
        let outcome = await client.startSession(request(message: "line one\nédité"), with: signers.full)
        #expect(outcome == StartOutcome(kind: .started, sentence: "Started.", session: "w7"))
        let calls = try await argv()
        #expect(calls.count == 3)
        #expect(calls.last == ["agent", "prompt", "w7:p1", "line one\nédité"])
        #expect(calls.first?.contains("/srv/web") == true && calls.first?.contains("Live start") == true)
        #expect(try await fixture("__posts") == "1 0")
    }

    @Test func anUnlistedAlertStartsNothing() async throws {
        let (client, signers) = try await starting()
        let outcome = await client.startSession(request("nope"), with: signers.full)
        #expect(outcome == StartOutcome(kind: .notStarted, sentence: "That alert is not listed now. Nothing was started."))
        #expect(await client.startSession(request(), with: signers.read).kind == .notStarted)
        #expect(try await argv().isEmpty)
    }

    @Test func aStartWhoseMessageFailsIsInPartAndShowable() async throws {
        let (client, signers) = try await starting("env=BW_FAKE_STEP_FAIL%3Dprompt")
        let outcome = await client.startSession(request(), with: signers.full)
        #expect(outcome.kind == .partial && outcome.session == "w7")
        #expect(outcome.sentence.hasPrefix("the agent is running, but the first message was not sent"), "\(outcome.sentence)")
        #expect(await client.showSession("w7", with: signers.full).done)
        try await fixture("__sessions?env=BW_FAKE_OPENED_CWD%3D/elsewhere")
        let moved = await client.startSession(request(), with: signers.full)
        #expect(moved.kind == .partial && moved.session == "w7")
        try await fixture("__sessions")
    }

    @Test func aStartWithoutAPaneIsNotRetried() async throws {
        let (client, signers) = try await starting("env=BW_FAKE_CREATE_OUT%3D%7B%7D")
        let outcome = await client.startSession(request(), with: signers.full)
        #expect(outcome.kind == .partial && outcome.session.isEmpty)
        #expect(outcome.sentence.contains("may have been created"), "\(outcome.sentence)")
        #expect(try await fixture("__posts") == "1 0")
        #expect(try await argv().count == 1)
        try await fixture("__sessions")
    }

    @Test func aStartWithoutASessionIsStarted() async throws {
        let reply = #"{"result":{"root_pane":{"pane_id":"w7:p1","cwd":"/srv/web"}}}"#
        let escaped = try #require(reply.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let (client, signers) = try await starting("env=BW_FAKE_CREATE_OUT%3D" + escaped)
        let outcome = await client.startSession(request(), with: signers.full)
        #expect(outcome == StartOutcome(kind: .started, sentence: "Started. Open it in Rex by name."))
        try await fixture("__sessions")
    }

    @Test func tooManyStartsAreRefused() async throws {
        let (client, signers) = try await starting()
        for _ in 0..<10 { #expect(await client.startSession(request(), with: signers.full).kind == .started) }
        let outcome = await client.startSession(request(), with: signers.full)
        #expect(outcome == StartOutcome(kind: .notStarted, sentence: "Too many new sessions. Wait and try again. Nothing was started."))
        #expect(try await argv().count == 30)
    }

    @Test func aRevokedDeviceStartsNothing() async throws {
        let (client, signers) = try await starting()
        try await fixture("__revoke")
        let outcome = await client.startSession(request(), with: signers.full)
        #expect(outcome == StartOutcome(kind: .unknown, sentence: "The broker refused this device. " + StartOutcome.unconfirmed))
        #expect(try await argv().isEmpty)
    }

    @Test func aShowIsDoneThroughTheFakeRex() async throws {
        let (client, signers) = try await starting("ios=no_ios_client%20ok")
        #expect(await client.startSession(request(), with: signers.full).kind == .started)
        #expect(await client.showSession("w7", with: signers.full) == ShowAnswer(done: true, sentence: "Rex has it."))
        let asks = try await argv().filter { $0.first == "ios" }
        #expect(asks.count == 2)
        #expect(asks.last?.starts(with: ["ios", "select"]) == true && asks.last?.contains("w7") == true, "\(asks)")
    }

    @Test func aShowOfAnUnknownSessionIsMissing() async throws {
        let (client, signers) = try await starting()
        #expect(await client.showSession("w8", with: signers.full).sentence == "Too old, or the broker restarted. Open it in Rex yourself.")
        try await fixture("__sessions?mux=herdr")
        #expect(await client.showSession("w8", with: signers.full).sentence == "Rex is not in use on the broker.")
        try await fixture("__sessions")
    }

    @Test func aSilentRexIsUnknown() async throws {
        let (client, signers) = try await starting("ios=silent")
        #expect(await client.startSession(request(), with: signers.full).kind == .started)
        #expect(await client.showSession("w7", with: signers.full) == .silent)
        try await fixture("__sessions")
    }

    @Test func showAnswersFromTheServer() async throws {
        let (client, signers) = try await starting()
        #expect(await client.startSession(request(), with: signers.full).kind == .started)
        for (ios, words) in [("no_ios_client", "Rex is not connected there. "), ("ambiguous_ios_client", "More than one Rex. None was asked. "),
                             ("rex_refused", "Rex refused. "), ("usage", "The broker cannot ask Rex. "), ("silent", ShowAnswer.silent.sentence)] {
            try await fixture("__sessions?ios=\(ios)")
            let answer = await client.showSession("w7", with: signers.full)
            #expect(!answer.done && answer.sentence.hasPrefix(words), "\(ios): \(answer.sentence)")
        }
        try await fixture("__sessions")
        for _ in 0..<5 { #expect(await client.showSession("w7", with: signers.full).done) }
        #expect(await client.showSession("w7", with: signers.full).sentence == "Too many tries. Wait a minute.")
    }
}
