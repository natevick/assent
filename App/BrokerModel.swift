import Foundation
import Observation
import UIKit

@MainActor @Observable final class BrokerModel {
    private(set) var unlocked = false
    private(set) var authenticating = false {
        didSet { if !authenticating { askIfOwed() } }
    }
    private(set) var lockedWhy: String?
    private(set) var missedDecision: String?
    private(set) var live = false
    private(set) var state: BrokerState?
    private(set) var deciding: Int?
    private(set) var problem: String?
    private(set) var result: String?
    private(set) var alerts: [BrokerAlert]?
    private(set) var alertsProblem: String?
    private(set) var dismissing: Set<String> = []
    private(set) var about: About?
    private(set) var settingMode = false
    private(set) var modeProblem: String?
    private(set) var options: SessionOptions?
    private(set) var optionsProblem: String?
    var flow = SessionFlow()

    private let client: DeviceClient?
    private let http: any StreamTransport
    private let unlocker: Unlocker
    let adder = ConnectionAdder()
    private var face = FaceAsk()
    private var front = false
    private var left = false
    private var opening = 0
    private static var started = false
    private var session: String?
    private var stream: Task<Void, Never>?
    private var serverAhead: TimeInterval = 0
    private var lastPing = Date.distantPast
    private var loaded: LoadedAlerts?
    private var askedRev: UInt64?
    private var loads = 0
    private var loading = false
    private var resolving = false
    private var signing: UUID?
    private var failures = 0
    private var retryAt: TimeInterval = 0
    private var watch = RemovalWatch()
    private var sweeper: Task<Void, Never>?

    private static let streamTimeout: TimeInterval = 40
    private static let pingEvery: TimeInterval = 300

    init(enrollment: Enrollment) {
        let http = AppTailnet.gate
        self.http = http
        unlocker = Unlocker(transport: http, tailnet: { AppTailnet.keeper.unlockState })
        client = Endpoint.baseURL(enrollment.host).map {
            DeviceClient(enrollment: enrollment, transport: http, baseURL: $0)
        }
        unlocker.onOpen = { [weak self] in self?.opened($0) }
        adder.onAdded = { [weak self] in Task { await self?.unlock() } }
        unlocker.onSettled = { [weak self] in self?.askIfOwed() }
        unlocker.hold = {
            let background = BackgroundTime("unlock")
            return { background.end() }
        }
    }

    var hasSession: Bool { session != nil }

    var connection: Unlocker.Phase { unlocked && !hasSession ? unlocker.phase : .idle }

    func arrive(justEnrolled: Bool) {
        front = true
        if !Self.started {
            Self.started = true
            face.start(justEnrolled: justEnrolled)
            if justEnrolled { lockedWhy = "Enrolled." }
        } else if justEnrolled, !unlocked, problem == nil, lockedWhy == nil {
            lockedWhy = "Enrolled."
        }
        unlocker.come()
        if left {
            left = false
            face.back(session: hasSession, sendable: unlocker.sendable)
        }
        askIfOwed()
    }

    func rest() { front = false }

    func leave() {
        front = false
        left = true
        unlocker.leave()
    }

    private func askIfOwed() {
        guard client != nil,
              face.take(active: front, signing: authenticating, out: unlocker.out, sendable: unlocker.sendable, at: Self.wakeless) else { return }
        #if targetEnvironment(simulator)
        if Self.simulatedCancel() { return refuse(BrokerError.signing) }
        #endif
        Task { await unlock() }
    }

    #if targetEnvironment(simulator)
    private static var cancels = 0

    private static func simulatedCancel() -> Bool {
        cancels += 1
        switch ProcessInfo.processInfo.environment["BROKER_FACE"] {
        case "hold": return true
        case "once": return cancels == 1
        default: return false
        }
    }
    #endif

    private func refuse(_ error: any Error) {
        if unlocked { unlocker.fail(.signing) } else { problem = Self.explain(error) }
    }

    private func opened(_ token: String) {
        session = token
        face.drop()
        if front { connect() }
        startSweeping()
    }

    func unlock() async {
        guard let client, !authenticating, !hasSession else { return }
        authenticating = true
        problem = nil
        let mine = opening
        defer { authenticating = false }
        do {
            let signed = try await client.signUnlock(with: try Vault.fullSigner(prompt: "Unlock the broker"))
            guard mine == opening else { return }
            face.drop()
            lockedWhy = nil
            unlocked = true
            flow.unlocked()
            unlocker.begin(signed)
        } catch {
            if mine == opening { refuse(error) }
        }
    }

    func addConnection() async {
        guard let client else { return }
        await adder.add { try await client.addNode(with: try Vault.quickSigner()) }
    }

    func lockForSwitch() async {
        if let client, let session { _ = try? await http.send(client.bearer("POST", "/api/lock", session: session)) }
        lock()
    }

    func lock(tellServer: Bool = true) {
        if tellServer, let client, let session {
            let request = client.bearer("POST", "/api/lock", session: session)
            Task { [http] in _ = try? await http.send(request) }
        }
        sweeper?.cancel()
        sweeper = nil
        disconnect()
        adder.stop()
        opening += 1
        unlocker.drop()
        session = nil
        state = nil
        unlocked = false
        loaded = nil
        loads += 1
        loading = false
        failures = 0
        retryAt = 0
        watch.note(facts)
        result = nil
        alerts = nil
        alertsProblem = nil
        dismissing = []
        about = nil
        modeProblem = nil
        options = nil
        optionsProblem = nil
        flow.lock()
        problem = nil
        lockedWhy = tellServer ? "Locked." : "The broker ended this session."
        if tellServer { missedDecision = nil }
        if tellServer { face.drop() } else { face.ended(at: Self.wakeless) }
        askIfOwed()
    }

    func connect() {
        guard unlocked, hasSession, stream == nil else { return }
        stream = Task { [weak self] in
            while !Task.isCancelled {
                await self?.follow()
                if Task.isCancelled { return }
                self?.lost()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func disconnect() {
        stream?.cancel()
        stream = nil
        lost()
    }

    private func lost() {
        live = false
        flow.doubt()
        askedRev = nil
        loaded = nil
        watch.note(facts)
    }

    func touch() {
        guard let client, let session, Date().timeIntervalSince(lastPing) > Self.pingEvery else { return }
        lastPing = Date()
        let request = client.bearer("POST", "/api/ping", session: session)
        Task { [http] in _ = try? await http.send(request) }
    }

    func current(_ id: Int) -> PendingRequest? { state?.pending.first { $0.id == id } }

    func secondsLeft(_ request: PendingRequest, at now: Date) -> Int {
        Int((Double(request.expiresAt) / 1000 - now.timeIntervalSince1970 - serverAhead).rounded(.down))
    }

    func decide(_ request: PendingRequest, _ decision: Decision) async -> Bool {
        guard let client, deciding == nil else { return false }
        deciding = request.id
        authenticating = decision == .approve
        problem = nil
        missedDecision = nil
        let began = session
        result = nil
        defer {
            deciding = nil
            authenticating = false
        }
        do {
            let signer = decision == .approve
                ? try Vault.fullSigner(prompt: "Approve request \(request.id)")
                : try SharedVault.readSigner()
            try await client.decide(id: request.id, fingerprint: request.fingerprint, decision, with: signer,
                                    key: decision == .approve ? .full : .read)
            result = "\(decision == .approve ? "Approved" : "Denied") #\(request.id)"
            return true
        } catch {
            let why = Self.explain(error)
            if began == session { problem = why } else { missedDecision = "#\(request.id): \(why)" }
            return false
        }
    }

    var usable: Bool { live && state?.connected == true }

    func serverDate(_ now: Date) -> Date { now.addingTimeInterval(serverAhead) }

    @discardableResult func loadAlerts() async -> Bool {
        guard let client, let session else { return false }
        loads += 1
        let load = loads
        let before = state?.alerts?.rev
        loading = true
        do {
            let list = try await client.alerts(session: session)
            guard session == self.session, load == loads else { return false }
            loading = false
            failures = 0
            if let before, let after = state?.alerts?.rev {
                loaded = LoadedAlerts(alerts: list, revBefore: before, revAfter: after)
            } else {
                loaded = nil
            }
            watch.note(facts)
            alerts = list.reversed()
            alertsProblem = nil
            return true
        } catch {
            guard load == loads else { return false }
            loading = false
            failures += 1
            holdOff(min(60, 5 * pow(2, Double(failures - 1))))
            loaded = nil
            watch.note(facts)
            fail(error, session) { alertsProblem = $0 }
            return false
        }
    }

    private var facts: RemovalFacts {
        RemovalFacts(unlocked: unlocked, live: live, connected: state?.connected == true, summary: state?.alerts,
                     loaded: loaded, codes: state?.deviceCodes.map { Set($0.map(\.id)) })
    }

    private func startSweeping() {
        sweeper?.cancel()
        sweeper = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sweep()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static var wakeless: TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    private func holdOff(_ seconds: TimeInterval) { retryAt = uptime + seconds }

    private func sweep() async {
        if usable, !loading, uptime >= retryAt, failures > 0 || alerts == nil { await loadAlerts() }
        if uptime >= retryAt { await resolveWish() }
        let delivered = await DeliveredCenter.list()
        let due = watch.due(facts, delivered, at: uptime)
        guard !due.isEmpty, uptime >= retryAt, !Task.isCancelled, let client, let session else { return }
        let started = Date()
        guard await loadAlerts(), !Task.isCancelled else { return }
        guard let fresh = try? await client.state(session: session), session == self.session, !Task.isCancelled else { return holdOff(10) }
        var last = facts
        last.connected = last.connected && fresh.connected
        last.summary = fresh.alerts
        last.codes = fresh.deviceCodes.map { Set($0.map(\.id)) }
        let gone = watch.confirmed(due, last, loadStarted: started)
        DeliveredCenter.remove(gone)
        if gone.count < due.count { holdOff(10) }
    }

    private func follow(rev: UInt64?) {
        guard state?.connected == true, let rev, rev != askedRev else { return }
        askedRev = rev
        Task { await loadAlerts() }
    }

    func dismiss(_ alert: BrokerAlert) async {
        guard let client, let session, dismissing.insert(alert.id).inserted else { return }
        defer { dismissing.remove(alert.id) }
        do {
            try await client.dismissAlert(alert.id, session: session)
            guard session == self.session else { return }
            alertsProblem = nil
            await loadAlerts()
        } catch {
            fail(error, session, say: \.dismissSentence) { alertsProblem = $0 }
        }
    }

    func resolveWish() async {
        guard !resolving, let id = flow.ready(unlocked: unlocked, connected: usable) else { return }
        resolving = true
        defer { resolving = false }
        guard await loadAlerts(), let alerts else { return }
        if !alerts.contains(where: { $0.id == id }) {
            guard usable, let loaded, let summary = state?.alerts, loaded.agrees(with: summary) else { return flow.doubt() }
            guard summary.total > 0 || flow.confirmed(rev: summary.rev, at: uptime) else { return }
        }
        flow.resolve(id, alerts, at: uptime)
    }

    var alertsSentence: String? { alertsProblem ?? (flow.missed == nil ? nil : "That alert is not listed now.") }

    var signingSession: Bool { signing != nil }

    func wantSession(_ id: String) {
        flow.want(id)
        Task { await resolveWish() }
    }

    func tryAlertsAgain() async {
        guard flow.missed != nil || flow.wish != nil else { return _ = await loadAlerts() }
        alertsProblem = nil
        flow.retry()
        await resolveWish()
    }

    func openSession(_ alert: BrokerAlert) { flow.open(alert, at: uptime) }

    func loadOptions() async {
        guard let client, let session else { return }
        optionsProblem = nil
        do {
            let loaded = try await client.sessionOptions(session: session)
            guard session == self.session else { return }
            options = loaded
            flow.fill(loaded, at: uptime)
        } catch {
            fail(error, session, say: \.loadSentence) { optionsProblem = $0 }
        }
    }

    func startSession() async {
        guard let client, let request = flow.begin(at: uptime, connected: usable, options) else { return }
        let background = BackgroundTime("start session")
        let turn = sign()
        defer {
            signed(turn)
            background.end()
        }
        let outcome: StartOutcome
        do {
            let full = try Vault.fullSigner(prompt: "Start \(request.label)")
            outcome = await client.startSession(request, with: full) { [weak self] in await self?.signed(turn) }
        } catch {
            outcome = .of(BrokerError.signing)
        }
        flow.finish(outcome, at: uptime)
    }

    func showSession() async {
        guard let client, let id = flow.beginShow() else { return }
        let background = BackgroundTime("show session")
        let turn = sign()
        defer {
            signed(turn)
            background.end()
        }
        let answer: ShowAnswer
        do {
            let full = try Vault.fullSigner(prompt: "Show \(flow.sent?.label ?? id) in Rex")
            answer = await client.showSession(id, with: full) { [weak self] in await self?.asked(id, turn) }
        } catch {
            answer = .of(BrokerError.signing)
        }
        flow.answer(id, answer)
    }

    private func sign() -> UUID {
        let turn = UUID()
        signing = turn
        authenticating = true
        return turn
    }

    private func signed(_ turn: UUID) {
        guard signing == turn else { return }
        signing = nil
        authenticating = false
    }

    private func asked(_ id: String, _ turn: UUID) {
        signed(turn)
        flow.asked(id)
    }

    func setMode(_ mode: String, duration: BypassDuration? = nil, confirm: Bool) async {
        guard let client, let session, !settingMode else { return }
        settingMode = true
        modeProblem = nil
        defer { settingMode = false }
        do {
            try await client.setMode(mode, duration: duration, confirm: confirm, session: session)
        } catch {
            fail(error, session) { modeProblem = $0 }
        }
    }

    func loadAbout() async {
        guard let client, let session else { return }
        if let loaded = try? await client.about(session: session), session == self.session { about = loaded }
    }

    private func fail(_ error: any Error, _ session: String, say: KeyPath<BrokerError, String> = \.sentence, _ show: (String) -> Void) {
        guard session == self.session else { return }
        if case BrokerError.locked = error { return lock(tellServer: false) }
        show(Self.explain(error, say))
    }

    func clearProblem() { problem = nil }

    private func follow() async {
        guard let client, let session else { return }
        var request = client.bearer("GET", "/api/events", session: session)
        request.timeoutInterval = Self.streamTimeout
        do {
            let (response, lines) = try await http.lines(request)
            if Task.isCancelled { return }
            if response.statusCode == 401 { return lock(tellServer: false) }
            guard response.statusCode == 200 else { return }
            var parser = EventParser()
            for try await line in lines {
                if Task.isCancelled { return }
                guard let event = parser.take(line) else { continue }
                switch event.name {
                case "state":
                    let next = try JSONDecoder().decode(BrokerState.self, from: Data(event.data.utf8))
                    serverAhead = Double(next.serverNow) / 1000 - Date().timeIntervalSince1970
                    state = next
                    live = true
                    watch.note(facts)
                    follow(rev: next.alerts?.rev)
                case "locked":
                    return lock(tellServer: false)
                default:
                    continue
                }
            }
        } catch is DecodingError {
            if !Task.isCancelled { problem = Self.explain(BrokerError.unreadable) }
        } catch {
            return
        }
    }

    private static func explain(_ error: any Error, _ say: KeyPath<BrokerError, String> = \.sentence) -> String {
        if error is VaultError { return BrokerError.signing.sentence }
        return (error as? BrokerError)?[keyPath: say] ?? "That did not work."
    }
}

@MainActor final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
