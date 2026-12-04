import Foundation
import Network
import Testing

private func notify(_ line: String) -> TailnetNotify { TailnetNotify(Data(line.utf8))! }

private func field(_ line: String, _ key: String) -> Any? {
    (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?[key]
}

private func freshSettings() -> TailnetSettings { TailnetSettings(defaults: UserDefaults(suiteName: "tailnet-test-\(UUID())")) }

private func reply(_ request: URLRequest, _ status: Int, _ body: String = "") -> (Data, HTTPURLResponse) {
    (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
}

private func settle() async {
    for _ in 0..<5 {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(2))
    }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }
    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
    func count(_ item: String) -> Int { all.filter { $0 == item }.count }
}

private final class FakeClock: @unchecked Sendable {
    var at = Date(timeIntervalSince1970: 1_800_000_000)
    let start: Date
    var hooks: [(Date) async -> Void] = []
    init() { start = at }
    var elapsed: TimeInterval { at.timeIntervalSince(start) }
    func advance(_ seconds: TimeInterval) async {
        at += seconds
        for hook in hooks { await hook(at) }
        await settle()
    }
}

private final class CountingStream: StreamTransport, @unchecked Sendable {
    let log: Log
    let name: String
    let failure: URLError?
    init(_ log: Log, _ name: String, failure: URLError? = nil) {
        self.log = log
        self.name = name
        self.failure = failure
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        log.add(name)
        if let failure { throw failure }
        return reply(request, 200, #"{"ok":true}"#)
    }
    func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
        throw URLError(.unsupportedURL)
    }
}

private final class TestNode: TailnetNode, @unchecked Sendable {
    let log: Log
    let name: String
    let status: String
    var notifyHandler: (@Sendable (Data) -> Void)?
    var failHandler: (@Sendable (any Error) -> Void)?
    var waitAnswer: (TimeInterval) async -> Bool = { _ in false }

    init(_ log: Log, _ name: String, status: String = TailnetRecording.runningStatus) {
        self.log = log
        self.name = name
        self.status = status
    }

    var startError: (any Error)?
    var failsWatch = false

    func start() async throws {
        log.add("start \(name)")
        if let startError { throw startError }
    }
    func watch(notify: @escaping @Sendable (Data) -> Void, failed: @escaping @Sendable (any Error) -> Void) async {
        log.add("watch \(name)")
        if failsWatch { return failed(URLError(.cannotConnectToHost)) }
        notifyHandler = notify
        failHandler = failed
    }
    func waitRunning(within seconds: TimeInterval) async -> Bool { await waitAnswer(seconds) }
    func status() async throws -> Data { Data(status.utf8) }
    func proxies() async throws -> [ProxyConfiguration] {
        log.add("proxies \(name)")
        return []
    }
    func login() async throws { log.add("login \(name)") }
    func close() async { log.add("close \(name)") }

    func emit(_ json: String) { notifyHandler?(Data(json.utf8)) }
    func fail(_ code: URLError.Code) { failHandler?(URLError(code)) }
}

private let runningLine = #"{"State":6}"#
private let startingLine = #"{"State":5}"#

@MainActor private final class KeeperRig {
    let log = Log()
    let clock = FakeClock()
    var nodes: [TestNode] = []
    var hasState = true
    var keeper: TailnetKeeper!
    let settings = freshSettings()

    var shape: (TestNode) -> Void = { _ in }
    var onMake: () -> Void = {}

    init(hasState: Bool = true, active: Bool = true) {
        self.hasState = hasState
        let place = TailnetPlace(hasState: { [unowned self] in MainActor.assumeIsolated { self.hasState } },
                                 prepare: {}, deleteFolder: { [log] in log.add("delete") },
                                 touchAppNode: { [log] in log.add("touch") }, removeAppNode: { [log] in log.add("remove") })
        keeper = TailnetKeeper(settings: settings, defaultName: "assent-simulator", place: place, make: { [unowned self] in
            let node = TestNode(self.log, "n\(self.nodes.count + 1)")
            self.shape(node)
            self.onMake()
            self.nodes.append(node)
            return node
        }, active: active, now: { [clock] in clock.at }, pause: { [clock] in await clock.advance($0) })
    }

    var node: TestNode { nodes.last! }

    func run() async {
        await settle()
        node.emit(runningLine)
        await settle()
    }
}

@Test func tailnetStatesComeFromRecordedBusLines() throws {
    let urlLine = try #require(TailnetRecording.emptyFolder.first { field($0, "BrowseToURL") != nil })
    let recorded = try #require(URL(string: field(urlLine, "BrowseToURL") as! String))
    #expect(recorded.host == "login.tailscale.com")
    var state = TailnetState.starting
    for line in TailnetRecording.emptyFolder {
        if let next = notify(line).next(after: state) { state = next }
    }
    #expect(state == .needsLogin(recorded))
    for line in TailnetRecording.signedInSpikeNode {
        let read = notify(line)
        switch field(line, "State") as? Int {
        case 0, 5: #expect(read.next(after: .signedOut) == .starting)
        case 6: #expect(read.running && read.next(after: .starting) == nil)
        default: #expect(read.next(after: .running(TailnetDevice(login: "", tailnet: "", name: "", address: ""))) != .signedOut)
        }
    }
    #expect(TailnetRecording.signedInSpikeNode.contains { field($0, "State") as? Int == 6 })
    #expect(notify(TailnetRecording.derivedNeedsMachineAuth).next(after: .starting) == .needsApproval)
    #expect(notify(#"{"ErrMessage":"control said no"}"#).next(after: .starting) == .failed("control said no"))
    #expect(notify(#"{"BrowseToURL":"https://evil.example/a/x"}"#).next(after: .starting) == .needsLogin(nil))
    #expect(notify(#"{"State":4}"#).next(after: .starting) == .failed("Built-in Tailscale stopped."))
    #expect(notify(#"{"State":1}"#).next(after: .starting) == .failed("Built-in Tailscale stopped."))
}

@Test func runningShowsTheRecordedStatus() throws {
    let status = try #require(TailnetStatus(Data(TailnetRecording.runningStatus.utf8)))
    #expect(status.device.login == "owner@example.com")
    #expect(status.device.tailnet == "tailnet-test.ts.net")
    #expect(status.device.name == "assent-simulator.tailnet-test.ts.net")
    #expect(status.device.address.hasPrefix("100."))
    #expect(status.device.address != "100.64.0.1")
    #expect(TailnetRecording.runningStatus.contains("\"\(status.device.address)\""))
}

@Test func loginURLsAreChecked() {
    for good in ["https://login.tailscale.com/a/abc123", "https://controlplane.tailscale.com/a/xyz"] {
        #expect(TailnetLogin.checked(good)?.absoluteString == good, "\(good)")
    }
    for bad in ["http://login.tailscale.com/a/abc", "https://login.tailscale.com.evil.example/a/abc", "https://evil.example/a/abc",
                "https://user@login.tailscale.com/a/abc", "https://user:pw@login.tailscale.com/a/abc",
                "https://login.tailscale.com:8443/a/abc", "not a url", "", "login.tailscale.com/a/abc"] {
        #expect(TailnetLogin.checked(bad) == nil, "\(bad)")
    }
}

@Test func theNodeSettingsAreFixed() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: "tailnet-\(UUID())")
    for (idiom, name) in [(TailnetConfig.Idiom.phone, "assent-iphone"), (.pad, "assent-ipad"), (.simulator, "assent-simulator")] {
        let config = TailnetConfig.make(idiom: idiom, container: container, preferred: nil)
        #expect(config.hostName == name)
        #expect(config.folder == container.appending(path: "tailscale", directoryHint: .isDirectory))
        #expect(!config.ephemeral)
        #expect(config.controlURL == "https://controlplane.tailscale.com")
    }
    #expect(TailnetConfig.make(idiom: .phone, container: container, preferred: "my-phone").hostName == "my-phone")
    let folder = TailnetConfig.folder(in: container)
    try TailnetConfig.prepare(folder)
    #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    #expect(!TailnetConfig.hasState(folder))
    try Data().write(to: folder.appending(path: "tailscaled.state"))
    #expect(TailnetConfig.hasState(folder))
    try? FileManager.default.removeItem(at: container)
}

@Test func nothingIsSentBeforeTheNodeRuns() async throws {
    let request = URLRequest(url: URL(string: "https://broker.example.ts.net/api/device/unlock")!)
    let running = TailnetState.running(TailnetDevice(login: "a", tailnet: "b", name: "c", address: "100.64.0.7"))
    for state in [TailnetState.signedOut, .starting, .needsLogin(nil), .needsApproval, .failed("x")] {
        let log = Log()
        let gate = TailnetGate(settings: freshSettings(), system: CountingStream(log, "system"),
                               route: { TailnetRoute(state: state, proxied: CountingStream(log, "proxy")) })
        await #expect(throws: URLError(.cannotConnectToHost)) { try await gate.send(request) }
        await #expect(throws: URLError(.cannotConnectToHost)) { try await gate.lines(request) }
        #expect(log.all.isEmpty, "\(state)")
    }
    let log = Log()
    let gate = TailnetGate(settings: freshSettings(), system: CountingStream(log, "system"),
                           route: { TailnetRoute(state: running, proxied: CountingStream(log, "proxy")) })
    _ = try await gate.send(request)
    #expect(log.all == ["proxy"])
}

@Test func theProxySessionKeepsTheTransportRules() async throws {
    let proxy = ProxyConfiguration(socksv5Proxy: NWEndpoint.hostPort(host: "127.0.0.1", port: 1080))
    let transport = HTTPTransport(proxies: [proxy])
    let config = transport.configuration
    #expect(config.proxyConfigurations.count == 1)
    #expect(config.httpCookieStorage == nil)
    #expect(config.httpShouldSetCookies == false)
    #expect(config.urlCache == nil)
    #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
    #expect(config.urlCredentialStorage !== URLCredentialStorage.shared)
    let url = URL(string: "https://broker.example.ts.net/x")!
    let session = URLSession(configuration: .ephemeral)
    let redirected = await transport.urlSession(session, task: session.dataTask(with: url),
                                                willPerformHTTPRedirection: HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!,
                                                newRequest: URLRequest(url: URL(string: "https://evil.example/")!))
    #expect(redirected == nil)
}

private final class UnlockClock: @unchecked Sendable {
    var at = Date()
    let start: Date
    var onAdvance: (Date) -> Void = { _ in }
    init() { start = at }
    func pause(_ seconds: TimeInterval) async throws {
        at += seconds
        onAdvance(at)
        if at.timeIntervalSince(start) > 600 { try await Task.sleep(for: .seconds(3600)) }
    }
}

private final class TimedTransport: Transport, @unchecked Sendable {
    let clock: UnlockClock
    var sends: [TimeInterval] = []
    let answer: Result<(Int, String), URLError>
    init(_ clock: UnlockClock, _ answer: Result<(Int, String), URLError>) {
        self.clock = clock
        self.answer = answer
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sends.append(clock.at.timeIntervalSince(clock.start))
        let (status, body) = try answer.get()
        return reply(request, status, body)
    }
}

private final class StateBox: @unchecked Sendable {
    var state: TailnetState?
    init(_ state: TailnetState?) { self.state = state }
}

private let runningState = TailnetState.running(TailnetDevice(login: "a", tailnet: "b", name: "c", address: "100.64.0.7"))

@MainActor private func unlocker(_ transport: any Transport, _ clock: UnlockClock, _ box: StateBox) -> Unlocker {
    Unlocker(transport: transport, tailnet: { box.state }, now: { clock.at }, pause: { try await clock.pause($0) },
             cut: { _ in try await Task.sleep(for: .seconds(3600)) })
}

@MainActor private func signed(_ transport: any Transport, at: Date) async throws -> SignedUnlock {
    let made = try await client(transport).signUnlock(with: SoftSigner())
    return SignedUnlock(request: made.request, signedAt: at)
}

@MainActor @Test func theUnlockWaitsForTheNodeWithoutSpendingItsTime() async throws {
    let clock = UnlockClock()
    let box = StateBox(.starting)
    clock.onAdvance = { now in if now.timeIntervalSince(clock.start) >= 15 { box.state = runningState } }
    let transport = TimedTransport(clock, .failure(URLError(.cannotConnectToHost)))
    let unlock = unlocker(transport, clock, box)
    unlock.begin(try await signed(transport, at: clock.at))
    await unlock.loop?.value
    let first = try #require(transport.sends.first)
    #expect(first >= 15 && first < 15.5)
    #expect(transport.sends.count > 5)
    #expect(transport.sends.last! <= first + 45)
    #expect(transport.sends.last! > 50)
    #expect(clock.at.timeIntervalSince(clock.start) <= 90)
    #expect(unlock.phase == .gaveUp(.unreachable))
}

@MainActor @Test func theUnlockGivesUpWithTheTailnetSentence() async throws {
    let cases: [(TailnetState, UnlockFailure, String)] = [
        (.signedOut, .tailnetSignedOut, "Built-in Tailscale is signed out. Sign in in Settings, or turn it off to use the Tailscale app."),
        (.needsLogin(nil), .tailnetSignedOut, "Built-in Tailscale is signed out. Sign in in Settings, or turn it off to use the Tailscale app."),
        (.needsApproval, .tailnetApproval, "This device is waiting for approval in the Tailscale admin console."),
        (.failed("The node broke."), .tailnetFailed("The node broke."), "The node broke."),
        (.starting, .tailnetStarting, "Built-in Tailscale could not connect."),
    ]
    for (state, failure, sentence) in cases {
        let clock = UnlockClock()
        let box = StateBox(state)
        let transport = TimedTransport(clock, .success((200, #"{"session":"abcdefghijklmnopqrstuvwx"}"#)))
        let unlock = unlocker(transport, clock, box)
        unlock.begin(try await signed(transport, at: clock.at))
        await unlock.loop?.value
        #expect(transport.sends.isEmpty, "\(state)")
        #expect(unlock.phase == .gaveUp(failure), "\(state)")
        #expect(failure.sentence == sentence)
        let waited = clock.at.timeIntervalSince(clock.start)
        if state == .starting { #expect(waited >= 20 && waited < 20.5) } else { #expect(waited == 0, "\(state)") }
        var opened: [String] = []
        unlock.onOpen = { opened.append($0) }
        box.state = runningState
        unlock.begin(try await signed(transport, at: clock.at))
        await unlock.loop?.value
        #expect(transport.sends.count == 1)
        #expect(opened == ["abcdefghijklmnopqrstuvwx"])
    }
}

@MainActor @Test func aProxyErrorRestartsTheNodeOnce() async throws {
    let rig = KeeperRig()
    rig.keeper.launch()
    await rig.run()
    let request = URLRequest(url: URL(string: "https://broker.example.ts.net/api/device/unlock")!)
    let send = { (code: URLError.Code) async in
        let gate = TailnetGate(settings: rig.settings, system: CountingStream(rig.log, "system"),
                               route: { TailnetRoute(state: runningState, proxied: CountingStream(rig.log, "proxy", failure: URLError(code))) },
                               proxyFailed: { code in await rig.keeper.proxyFailed(code) })
        await #expect(throws: URLError(code)) { try await gate.send(request) }
        await settle()
    }
    await send(.timedOut)
    #expect(rig.log.count("close n1") == 0)
    await send(URLError.Code(rawValue: -1000))
    #expect(rig.log.count("close n1") == 1 && rig.log.count("start n2") == 1)
    rig.clock.at += 10
    await send(URLError.Code(rawValue: -1004))
    #expect(rig.nodes.count == 2)
    rig.clock.at += 25
    await send(URLError.Code(rawValue: -1004))
    #expect(rig.log.count("close n2") == 1 && rig.nodes.count == 3)
    await send(URLError.Code(rawValue: -1001))
    #expect(rig.nodes.count == 3)
    #expect(rig.log.count("system") == 0)
}

@MainActor @Test func theAppRestartsItsNodeWhenItReturns() async throws {
    let none = KeeperRig(hasState: false)
    none.keeper.launch()
    #expect(none.nodes.isEmpty && none.keeper.state == .signedOut)

    let rig = KeeperRig()
    rig.keeper.launch()
    await rig.run()
    #expect(rig.nodes.count == 1 && rig.keeper.state.isRunning)
    rig.keeper.wentBackground()
    rig.clock.at += 60
    await rig.keeper.becameActive()
    await settle()
    #expect(rig.log.all.filter { $0.hasPrefix("start") || $0.hasPrefix("close") } == ["start n1", "close n1", "start n2"])

    await rig.run()
    let watches = rig.log.count("watch n2")
    rig.node.fail(URLError.Code(rawValue: -1001))
    await settle()
    #expect(rig.log.count("watch n2") == watches + 1, "\(rig.log.all)")
    #expect(rig.log.count("close n2") == 0 && rig.nodes.count == 2)

    rig.node.fail(.cannotConnectToHost)
    await settle()
    #expect(rig.log.count("close n2") == 1 && rig.nodes.count == 3)
    #expect(Array(rig.log.all.suffix(3)).contains("start n3"))
}

@MainActor @Test func signingOutClosesTheNodeAndDeletesItsFolder() async throws {
    let rig = KeeperRig()
    rig.keeper.launch()
    await rig.run()
    await rig.keeper.signOut()
    let order = rig.log.all.filter { $0 == "close n1" || $0 == "delete" }
    #expect(order == ["close n1", "delete"])
    #expect(rig.keeper.state == .signedOut && !rig.keeper.hasNode)

    let container = FileManager.default.temporaryDirectory.appending(path: "tailnet-\(UUID())")
    let folder = TailnetConfig.folder(in: container)
    try TailnetConfig.prepare(folder)
    try Data().write(to: folder.appending(path: "tailscaled.state"))
    let log = Log()
    let place = TailnetPlace(hasState: { TailnetConfig.hasState(folder) }, prepare: { try TailnetConfig.prepare(folder) },
                             deleteFolder: { try FileManager.default.removeItem(at: folder) }, touchAppNode: {}, removeAppNode: {})
    let keeper = TailnetKeeper(settings: freshSettings(), defaultName: "assent-simulator", place: place, make: { TestNode(log, "real") })
    keeper.launch()
    await settle()
    #expect(keeper.hasNode)
    await keeper.signOut()
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    #expect(keeper.state == .signedOut)
    #expect(log.all.contains("close real"))
    try? FileManager.default.removeItem(at: container)
}

@MainActor @Test func aNotificationActionWaitsForTheNodeThenGivesUp() async throws {
    let rig = KeeperRig()
    rig.keeper.launch()
    await settle()
    rig.clock.hooks.append { @MainActor now in
        if now.timeIntervalSince(rig.clock.start) >= 3, !rig.keeper.state.isRunning { rig.node.emit(runningLine) }
    }
    #expect(await rig.keeper.readyForAction())
    #expect(rig.clock.elapsed >= 3 && rig.clock.elapsed < 3.5)
    let log = Log()
    try await client(CountingStream(log, "decision")).decide(id: 41, fingerprint: "abc", .approve, with: SoftSigner(), key: .quick)
    #expect(log.all == ["decision"])

    let never = KeeperRig()
    never.keeper.launch()
    await settle()
    #expect(await never.keeper.readyForAction() == false)
    #expect(never.clock.elapsed >= 8 && never.clock.elapsed < 8.5)
    #expect(never.log.count("close n1") == 0)
    #expect(ActionOutcome.tailnetDown == .replace("Not sent. Built-in Tailscale did not connect. Open the app."))

    let stale = KeeperRig()
    stale.keeper.launch()
    await stale.run()
    stale.clock.at += 5
    stale.keeper.wentBackground()
    stale.clock.hooks.append { @MainActor _ in
        if stale.nodes.count == 2, !stale.keeper.state.isRunning { stale.node.emit(runningLine) }
    }
    #expect(await stale.keeper.readyForAction())
    #expect(stale.log.all.filter { $0.hasPrefix("start") || $0.hasPrefix("close") } == ["start n1", "close n1", "start n2"])
    _ = await stale.keeper.route()
    #expect(stale.log.count("proxies n2") == 1 && stale.log.count("proxies n1") == 0)

    let fresh = KeeperRig()
    fresh.keeper.launch()
    await fresh.run()
    #expect(await fresh.keeper.readyForAction())
    fresh.keeper.wentBackground()
    fresh.clock.at += 5
    await fresh.keeper.restart()
    await fresh.run()
    #expect(await fresh.keeper.readyForAction())
    #expect(fresh.nodes.count == 2)
}

@Test func theServiceWaitsForTheNodeWithinItsBudget() async throws {
    let clock = FakeClock()
    let received = clock.at
    let receivedAt = ContinuousClock.now
    let log = Log()
    let node = TestNode(log, "s1")
    node.waitAnswer = { within in
        #expect(within == 10)
        await clock.advance(4)
        return true
    }
    let budget = Log()
    await ServiceRun.deliver(received: received, receivedAt: receivedAt, now: { clock.at }, nodes: ServiceNodes(make: { node }),
                             fetch: { transport, started in
                                 _ = try? await transport.send(URLRequest(url: URL(string: "https://127.0.0.1:9/")!))
                                 log.add("send")
                                 log.add("write")
                                 budget.add(started == receivedAt ? "from didReceive" : "late")
                             }, finish: { log.add("handler") })
    #expect(log.all.filter { !$0.hasPrefix("proxies") } == ["start s1", "send", "write", "handler", "close s1"])
    #expect(budget.all == ["from didReceive"])
    #expect(NotificationFetcher.budget == 20)

    let never = Log()
    let late = TestNode(never, "s2")
    let clock2 = FakeClock()
    late.waitAnswer = { within in
        await clock2.advance(within)
        return false
    }
    await ServiceRun.deliver(received: clock2.at, receivedAt: .now, now: { clock2.at }, nodes: ServiceNodes(make: { late }),
                             fetch: { _, _ in never.add("send") }, finish: { never.add("handler \(clock2.elapsed)") })
    #expect(never.all == ["start s2", "close s2", "handler 10.0"])

    let both = Log()
    let shared = TestNode(both, "s3")
    shared.waitAnswer = { _ in
        try? await Task.sleep(for: .milliseconds(50))
        return true
    }
    let nodes = ServiceNodes(make: { shared })
    async let one: Void = ServiceRun.deliver(received: Date(), receivedAt: .now, now: { Date() }, nodes: nodes,
                                             fetch: { _, _ in try? await Task.sleep(for: .milliseconds(100)) }, finish: {})
    async let two: Void = ServiceRun.deliver(received: Date(), receivedAt: .now, now: { Date() }, nodes: nodes,
                                             fetch: { _, _ in try? await Task.sleep(for: .milliseconds(10)) }, finish: {})
    _ = await (one, two)
    #expect(both.count("start s3") == 1 && both.count("close s3") == 1)
    #expect(both.all.last == "close s3")
}

@MainActor @Test func theServiceLeavesTheNodeToTheApp() async throws {
    #expect(!ServiceNodeRule.starts(builtIn: true, hasState: true, appNodeAge: 5))
    #expect(ServiceNodeRule.starts(builtIn: true, hasState: true, appNodeAge: 31))
    #expect(ServiceNodeRule.starts(builtIn: true, hasState: true, appNodeAge: nil))
    #expect(!ServiceNodeRule.starts(builtIn: true, hasState: false, appNodeAge: nil))
    #expect(!ServiceNodeRule.starts(builtIn: false, hasState: true, appNodeAge: nil))
    #expect(ServiceNodeRule.needsBroker(.approval(41)))
    #expect(ServiceNodeRule.needsBroker(.alert("a1", count: 1)))
    #expect(!ServiceNodeRule.needsBroker(.clear(.approval, "41")))

    let rig = KeeperRig()
    rig.keeper.tick()
    #expect(rig.log.count("touch") == 0)
    rig.keeper.launch()
    #expect(rig.log.count("touch") == 1)
    await rig.run()
    rig.keeper.tick()
    #expect(rig.log.count("touch") == 2)
    rig.keeper.wentBackground()
    rig.keeper.tick()
    #expect(rig.log.count("touch") == 3 && rig.log.count("remove") == 0)
    await rig.keeper.close()
    #expect(rig.log.count("remove") == 1)
    rig.keeper.tick()
    #expect(rig.log.count("touch") == 3)
}

@MainActor @Test func theSwitchChoosesThePath() async throws {
    let suite = "tailnet-test-\(UUID())"
    let app = TailnetSettings(defaults: UserDefaults(suiteName: suite))
    let service = TailnetSettings(defaults: UserDefaults(suiteName: suite))
    #expect(app.builtIn && service.builtIn)
    app.builtIn = false
    #expect(!service.builtIn)
    let request = URLRequest(url: URL(string: "https://broker.example.ts.net/api/device/unlock")!)
    for state in [TailnetState.signedOut, .starting, .needsLogin(nil), .needsApproval, .failed("x"), runningState] {
        let log = Log()
        let gate = TailnetGate(settings: app, system: CountingStream(log, "system"),
                               route: { TailnetRoute(state: state, proxied: CountingStream(log, "proxy")) })
        _ = try await gate.send(request)
        #expect(log.all == ["system"], "\(state)")
    }
    app.builtIn = true
    let log = Log()
    let gate = TailnetGate(settings: app, system: CountingStream(log, "system"),
                           route: { TailnetRoute(state: runningState, proxied: CountingStream(log, "proxy")) })
    _ = try await gate.send(request)
    #expect(log.all == ["proxy"])

    let rig = KeeperRig()
    rig.keeper.launch()
    await rig.run()
    let order = Log()
    await rig.keeper.setBuiltIn(false) { order.add("lock while \(rig.settings.builtIn ? "on" : "off")") }
    order.add("now \(rig.settings.builtIn ? "on" : "off")")
    #expect(order.all == ["lock while on", "now off"])
    #expect(rig.log.count("close n1") == 1)
    await rig.keeper.setBuiltIn(true)
    #expect(rig.nodes.count == 2)
}

@MainActor @Test func anUnknownNodeIsItsOwnAnswer() async throws {
    let unknown = #"{"ok":false,"error":"device refused","code":"unknown_node"}"#
    let clock = UnlockClock()
    let transport = TimedTransport(clock, .success((401, unknown)))
    let unlock = unlocker(transport, clock, StateBox(nil))
    unlock.begin(try await signed(transport, at: clock.at))
    await unlock.loop?.value
    #expect(transport.sends.count == 1)
    #expect(unlock.phase == .gaveUp(.unknownNode))
    #expect(!UnlockFailure.unknownNode.resent)

    let decide = ScriptedTransport([.success((401, unknown))])
    await #expect(throws: BrokerError.unknownNode) {
        try await client(decide).decide(id: 41, fingerprint: "abc", .approve, with: SoftSigner(), key: .quick)
    }
    #expect(decide.sent.count == 1)

    let url = URL(string: "https://broker.example.ts.net/api/device/unlock")!
    let plain = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
    #expect(UnlockAnswer.of(Data(#"{"code":"clock"}"#.utf8), plain, unseen: false, now: Date()) == .failed(.clock, seen: true))
    #expect(UnlockAnswer.of(Data(), plain, unseen: false, now: Date()) == .failed(.refused, seen: true))
    #expect(UnlockAnswer.of(Data(unknown.utf8), plain, unseen: true, now: Date()) == .failed(.unknownNode, seen: true))
    #expect(UnlockFailure.unknownNode.sentence == "The broker does not know this connection yet.")
    #expect(BrokerError.unknownNode.sentence == "The broker does not know this connection yet. Open the app to add it.")
    #expect(ActionOutcome.of(BrokerError.unknownNode) == .replace("Not sent. Open the app to add this connection."))
}

private final class Asks: @unchecked Sendable {
    var at: [TimeInterval] = []
}

@MainActor @Test func addingAConnectionPollsForApproval() async throws {
    let iso = ISO8601DateFormatter()
    func rig(_ steps: [Result<(Int, String), URLError>], signer: any DeviceSigner = SoftSigner()) -> (ConnectionAdder, ScriptedTransport, FakeClock, Asks, () async throws -> NodeAddAnswer) {
        let clock = FakeClock()
        let transport = ScriptedTransport(steps)
        let asks = Asks()
        let adder = ConnectionAdder(now: { clock.at }, pause: { await clock.advance($0) })
        let deviceClient = client(transport)
        return (adder, transport, clock, asks, {
            asks.at.append(clock.elapsed)
            return try await deviceClient.addNode(with: signer)
        })
    }
    let far = #"{"ok":true,"status":"pending","expires":"2099-01-01T00:00:00.123456789Z"}"#
    let quick = SoftSigner()
    let (adder, transport, _, asks, ask) = rig([.success((202, far)), .success((202, far)), .success((200, #"{"ok":true,"status":"bound"}"#))], signer: quick)
    var added = 0
    adder.onAdded = { added += 1 }
    await adder.add(ask)
    #expect(adder.phase == .added && added == 1)
    #expect(asks.at == [0, 3, 6])
    let first = try #require(transport.sent.first)
    #expect(first.httpMethod == "POST" && first.url?.path == "/api/device/node")
    #expect((first.httpBody ?? Data()).isEmpty)
    let signature = try #require(first.value(forHTTPHeaderField: "X-Broker-Signature"))
    let message = Message.request(origin: "https://broker.example.ts.net", device: "dev123", method: "POST", target: "/api/device/node",
                                  timeMs: Int64(first.value(forHTTPHeaderField: "X-Broker-Time")!)!,
                                  nonce: first.value(forHTTPHeaderField: "X-Broker-Nonce")!, body: Data())
    let raw = try #require(Data(base64Encoded: signature.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        .padding(toLength: (signature.count + 3) / 4 * 4, withPad: "=", startingAt: 0)))
    #expect(quick.key.publicKey.isValidSignature(try .init(derRepresentation: raw), for: message))

    let (retry, retried, _, retryAsks, retryAsk) = rig([.failure(URLError(.timedOut)), .success((200, #"{"ok":true,"status":"bound"}"#))])
    await retry.add(retryAsk)
    #expect(retry.phase == .added && retried.sent.count == 2 && retryAsks.at == [0, 3])

    let (refused, _, _, _, refusedAsk) = rig([.success((403, #"{"ok":false,"error":"that key cannot add a node"}"#))])
    await refused.add(refusedAsk)
    #expect(refused.phase == .stopped("The broker does not allow this from this device."))

    let soonClock = FakeClock()
    let soon = #"{"ok":true,"status":"pending","expires":"\#(iso.string(from: soonClock.at.addingTimeInterval(20)))"}"#
    let soonTransport = ScriptedTransport([.success((202, soon))])
    let soonAdder = ConnectionAdder(now: { soonClock.at }, pause: { await soonClock.advance($0) })
    let soonClient = client(soonTransport)
    await soonAdder.add { try await soonClient.addNode(with: SoftSigner()) }
    #expect(soonAdder.phase == .stopped("Not approved in time. Try again."))
    #expect(soonClock.elapsed == 20)

    let (capped, _, cappedClock, _, cappedAsk) = rig([.success((202, far))])
    await capped.add(cappedAsk)
    #expect(capped.phase == .stopped("Not approved in time. Try again."))
    #expect(cappedClock.elapsed == 600)

    let hold = ConnectionAdder(now: { Date() }, pause: { _ in try? await Task.sleep(for: .seconds(3600)) })
    let held = Asks()
    let first2 = Task { await hold.add { held.at.append(0); return .pending(nil) } }
    await settle()
    await hold.add { held.at.append(1); return .bound }
    #expect(held.at == [0])
    #expect(hold.running)
    hold.stop()
    first2.cancel()
}

@Test func theConnectionRowsComeFromTheStatus() throws {
    let recorded = try #require(TailnetStatus(Data(TailnetRecording.runningStatus.utf8)))
    #expect(recorded.device.address.hasPrefix("100."))
    let expiry = try #require(recorded.keyExpiry)
    #expect(recorded.expiryWords { ISO8601DateFormatter().string(from: $0) } == ISO8601DateFormatter().string(from: expiry))
    #expect(recorded.relayWords == recorded.relay && !recorded.relay.isEmpty)
    #expect(recorded.devices == 1)
    var copy = try #require(JSONSerialization.jsonObject(with: Data(TailnetRecording.runningStatus.utf8)) as? [String: Any])
    var me = copy["Self"] as! [String: Any]
    me.removeValue(forKey: "KeyExpiry")
    me["Relay"] = ""
    copy["Self"] = me
    let stripped = try #require(TailnetStatus(try JSONSerialization.data(withJSONObject: copy)))
    #expect(stripped.expiryWords { _ in "date" } == "Never")
    #expect(stripped.relayWords == "None")

    let direct = try #require(TailnetStatus(Data(TailnetRecording.derivedDirectStatus.utf8)))
    #expect(direct.udp == "Yes")
    #expect(direct.brokerRow(host: "broker.tailnet-test.ts.net") == "Direct")
    let relayed = try #require(TailnetStatus(Data(TailnetRecording.derivedRelayedStatus.utf8)))
    let region = try #require(relayed.peers.first?.Relay)
    #expect(relayed.udp == "Not seen")
    #expect(relayed.brokerRow(host: "broker.tailnet-test.ts.net") == "Relay \(region)")
    #expect(recorded.brokerRow(host: "other.tailnet-test.ts.net") == "Not visible")
}

@Test func hostnamesAreChecked() {
    let settings = freshSettings()
    #expect(settings.preferredHostname == nil)
    #expect(settings.save(hostname: "assent-ipad"))
    #expect(settings.preferredHostname == "assent-ipad")
    let longest = String(repeating: "a", count: 63)
    #expect(settings.save(hostname: longest))
    for bad in ["", String(repeating: "a", count: 64), "Assent", "-assent", "assent-", "assent.ipad", "assent ipad"] {
        #expect(!settings.save(hostname: bad), "\(bad)")
        #expect(settings.preferredHostname == longest)
    }
    #expect(TailnetSettings.hyphenSentence == "Use lowercase letters, digits and hyphens.")
}

@MainActor @Test func aBackgroundLaunchRestartsAStaleNodeForTheNextAction() async throws {
    let rig = KeeperRig(active: false)
    rig.keeper.launch()
    await rig.run()
    #expect(await rig.keeper.readyForAction())
    #expect(rig.nodes.count == 1)
    rig.clock.hooks.append { @MainActor _ in
        if rig.nodes.count == 2, !rig.keeper.state.isRunning { rig.node.emit(runningLine) }
    }
    #expect(await rig.keeper.readyForAction())
    #expect(rig.log.all.filter { $0.hasPrefix("start") || $0.hasPrefix("close") } == ["start n1", "close n1", "start n2"])

    let launched = KeeperRig()
    launched.keeper.setActive(false)
    launched.keeper.launch()
    await launched.run()
    await launched.keeper.becameActive()
    #expect(launched.nodes.count == 1)
}

@MainActor @Test func theNodeMarkerFollowsTheNodeNotTheScreen() async throws {
    let rig = KeeperRig()
    rig.keeper.launch()
    await rig.run()
    #expect(rig.log.count("touch") == 1)
    rig.keeper.wentBackground()
    #expect(rig.log.count("remove") == 0)
    await rig.keeper.becameActive()
    await settle()
    #expect(rig.nodes.count == 2)
    let marks = rig.log.all.filter { ["touch", "remove", "close n1", "start n2"].contains($0) }
    #expect(marks == ["touch", "remove", "close n1", "touch", "start n2"])
    await rig.keeper.signOut()
    #expect(rig.log.all.last(where: { $0 == "touch" || $0 == "remove" }) == "remove")
}

@MainActor @Test func aNodeThatCannotStartIsNotRestartedInALoop() async throws {
    let rig = KeeperRig()
    rig.shape = { node in
        node.startError = URLError(.cannotCreateFile)
        node.failsWatch = true
    }
    rig.keeper.launch()
    for _ in 0..<10 { await settle() }
    #expect(rig.nodes.count <= 2)
    #expect(rig.keeper.state == .failed(TailnetState.stopped))

    let bus = KeeperRig()
    bus.shape = { node in node.failsWatch = true }
    bus.keeper.launch()
    for _ in 0..<10 { await settle() }
    #expect(bus.nodes.count == 2)
    bus.clock.at += 31
    await bus.keeper.restart()
    for _ in 0..<10 { await settle() }
    #expect(bus.nodes.count == 4)
}

@MainActor @Test func addingAConnectionStopsOnAHardError() async throws {
    let iso = ISO8601DateFormatter()
    for (status, body, sentence) in [(404, "", BrokerError.missing.sentence),
                                     (409, #"{"ok":false,"code":"gone"}"#, BrokerError.gone.sentence),
                                     (400, "", BrokerError.server(400).sentence)] {
        let clock = FakeClock()
        let transport = ScriptedTransport([.success((status, body))])
        let adder = ConnectionAdder(now: { clock.at }, pause: { await clock.advance($0) })
        let deviceClient = client(transport)
        await adder.add { try await deviceClient.addNode(with: SoftSigner()) }
        #expect(adder.phase == .stopped(sentence), "\(status)")
        #expect(transport.sent.count == 1, "\(status)")
    }
    for status in [500, 502, 503] {
        let clock = FakeClock()
        let far = #"{"ok":true,"status":"pending","expires":"\#(iso.string(from: clock.at.addingTimeInterval(9)))"}"#
        let transport = ScriptedTransport([.success((status, "")), .success((202, far))])
        let adder = ConnectionAdder(now: { clock.at }, pause: { await clock.advance($0) })
        let deviceClient = client(transport)
        await adder.add { try await deviceClient.addNode(with: SoftSigner()) }
        #expect(transport.sent.count > 1, "\(status)")
        #expect(adder.phase == .stopped("Not approved in time. Try again."), "\(status)")
    }
    #expect(ConnectionAdder.transient(.clockOff) && ConnectionAdder.transient(.uncertain) && ConnectionAdder.transient(.notSent))
}

@MainActor @Test func aRestartAskedAsTheLastOneEndsStillRuns() async throws {
    let rig = KeeperRig()
    rig.keeper.launch()
    await rig.run()
    var asked = false
    rig.onMake = {
        guard !asked else { return }
        asked = true
        Task { @MainActor in await rig.keeper.restart() }
    }
    await rig.keeper.restart()
    for _ in 0..<5 { await settle() }
    #expect(rig.nodes.count == 3)
}

@MainActor @Test func aSignedOutNodeSaysSoOnTheLockScreen() async throws {
    #expect(ActionOutcome.tailnet(.signedOut) == .replace("Not sent. Built-in Tailscale is signed out. Open the app."))
    #expect(ActionOutcome.tailnet(.needsLogin(nil)) == .tailnetSignedOut)
    #expect(ActionOutcome.tailnet(.starting) == .tailnetDown)
    #expect(ActionOutcome.tailnet(.needsApproval) == .tailnetDown)
    let rig = KeeperRig(hasState: false)
    rig.keeper.launch()
    #expect(await rig.keeper.readyForAction() == false)
    #expect(ActionOutcome.tailnet(rig.keeper.state) == .tailnetSignedOut)
}
