import Foundation
import Network
import Observation

struct TailnetPlace: Sendable {
    let hasState: @Sendable () -> Bool
    let prepare: @Sendable () throws -> Void
    let deleteFolder: @Sendable () throws -> Void
    let touchAppNode: @Sendable () -> Void
    let removeAppNode: @Sendable () -> Void
}

private final class Seen: @unchecked Sendable {
    var first = false
}

@MainActor @Observable final class TailnetKeeper {
    private(set) var state = TailnetState.signedOut
    private(set) var status: TailnetStatus?
    private(set) var hostname: String

    @ObservationIgnored let settings: TailnetSettings
    @ObservationIgnored private let make: @MainActor () -> any TailnetNode
    @ObservationIgnored private let place: TailnetPlace
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let pause: (TimeInterval) async -> Void
    @ObservationIgnored private let defaultName: String
    @ObservationIgnored private var node: (any TailnetNode)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var sawBackground = false
    @ObservationIgnored private var startThrew = 0
    @ObservationIgnored private var lastBusRestart: Date?
    @ObservationIgnored private(set) var active: Bool
    @ObservationIgnored private var lastProxyRestart: Date?
    @ObservationIgnored private var proxied: (any StreamTransport)?
    @ObservationIgnored private var restarting: Task<Void, Never>?

    static let proxyQuiet: TimeInterval = 30
    static let actionWait: TimeInterval = 8
    static let busQuiet: TimeInterval = 30

    init(settings: TailnetSettings, defaultName: String, place: TailnetPlace, make: @escaping @MainActor () -> any TailnetNode,
         active: Bool = true, now: @escaping () -> Date = { Date() },
         pause: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.settings = settings
        self.defaultName = defaultName
        self.place = place
        self.make = make
        self.now = now
        self.pause = pause
        self.active = active
        hostname = settings.preferredHostname ?? defaultName
    }

    var builtIn: Bool { settings.builtIn }

    var hasNode: Bool { node != nil }

    var unlockState: TailnetState? { settings.builtIn ? state : nil }

    func launch() {
        if settings.builtIn, place.hasState() { start() }
    }

    func start() {
        generation += 1
        let mine = generation
        let made = make()
        node = made
        sawBackground = false
        place.touchAppNode()
        proxied = nil
        status = nil
        state = .starting
        watch(made, mine)
        Task { [weak self] in
            do {
                try await made.start()
            } catch {
                guard let self, mine == self.generation else { return }
                self.startThrew = mine
                self.state = .failed(TailnetState.stopped)
            }
        }
    }

    private func watch(_ made: any TailnetNode, _ mine: Int) {
        let seen = Seen()
        Task {
            await made.watch(notify: { [self] data in
                Task { @MainActor in self.handle(data, mine, seen) }
            }, failed: { [self] _ in
                Task { @MainActor in self.busFailed(made, mine, seen) }
            })
        }
    }

    private func busFailed(_ made: any TailnetNode, _ mine: Int, _ seen: Seen) {
        guard mine == generation else { return }
        if seen.first { return watch(made, mine) }
        if startThrew == mine { return }
        if let last = lastBusRestart, now().timeIntervalSince(last) < Self.busQuiet {
            state = .failed(TailnetState.stopped)
            return
        }
        lastBusRestart = now()
        Task { await restart() }
    }

    private func handle(_ data: Data, _ mine: Int, _ seen: Seen) {
        guard mine == generation, let notify = TailnetNotify(data) else { return }
        seen.first = true
        if notify.running, let made = node {
            Task { [weak self] in
                guard let raw = try? await made.status(), let read = TailnetStatus(raw) else { return }
                guard let self, mine == self.generation else { return }
                self.status = read
                self.state = .running(read.device)
            }
            return
        }
        if let next = notify.next(after: state) { state = next }
    }

    func restart() async {
        if let restarting { return await restarting.value }
        let job = Task { @MainActor in
            let old = node
            generation += 1
            let mine = generation
            node = nil
            place.removeAppNode()
            await old?.close()
            if mine == generation { start() }
            restarting = nil
        }
        restarting = job
        await job.value
    }

    func close() async {
        generation += 1
        let old = node
        node = nil
        place.removeAppNode()
        proxied = nil
        status = nil
        state = .signedOut
        await old?.close()
    }

    func becameActive() async {
        let back = !active
        active = true
        guard back, node != nil, sawBackground else { return }
        await restart()
    }

    func setActive(_ on: Bool) {
        active = on
    }

    func wentBackground() {
        active = false
        if node != nil { sawBackground = true }
    }

    func tick() {
        if node != nil { place.touchAppNode() }
    }

    func proxyFailed(_ code: URLError.Code) async {
        guard TailnetGate.restartCodes.contains(code.rawValue) else { return }
        if let last = lastProxyRestart, now().timeIntervalSince(last) < Self.proxyQuiet { return }
        lastProxyRestart = now()
        await restart()
    }

    func waitRunning(_ seconds: TimeInterval) async -> Bool {
        let end = now().addingTimeInterval(seconds)
        while !state.isRunning {
            guard now() < end, !Task.isCancelled else { return false }
            await pause(0.25)
        }
        return true
    }

    func readyForAction() async -> Bool {
        guard settings.builtIn else { return true }
        if !active, node != nil, sawBackground {
            await restart()
        } else if node == nil, place.hasState() {
            start()
        }
        tick()
        let ready = await waitRunning(Self.actionWait)
        if !active, node != nil { sawBackground = true }
        return ready
    }

    func signIn() {
        try? place.prepare()
        guard let node else { return start() }
        Task { try? await node.login() }
    }

    func signOut() async {
        generation += 1
        let old = node
        node = nil
        place.removeAppNode()
        proxied = nil
        await old?.close()
        try? place.deleteFolder()
        status = nil
        state = .signedOut
    }

    func setBuiltIn(_ on: Bool, lockFirst: () async -> Void = {}) async {
        await lockFirst()
        settings.builtIn = on
        if on {
            if node == nil, place.hasState() { start() }
        } else {
            await close()
        }
    }

    @discardableResult func saveHostname(_ name: String) async -> Bool {
        guard settings.save(hostname: name) else { return false }
        hostname = name
        if node != nil { await restart() }
        return true
    }

    func route() async -> TailnetRoute {
        if let restarting { await restarting.value }
        if settings.builtIn, node != nil, state == .starting { _ = await waitRunning(Self.actionWait) }
        guard state.isRunning, let made = node else { return TailnetRoute(state: state, proxied: nil) }
        if let proxied { return TailnetRoute(state: state, proxied: proxied) }
        let mine = generation
        guard let proxies = try? await made.proxies(), mine == generation else { return TailnetRoute(state: state, proxied: nil) }
        let made2 = HTTPTransport(proxies: proxies)
        proxied = made2
        return TailnetRoute(state: state, proxied: made2)
    }

    func gate(system: any StreamTransport = HTTPTransport()) -> TailnetGate {
        TailnetGate(settings: settings, system: system, route: { [weak self] in
            await self?.route() ?? TailnetRoute(state: .signedOut, proxied: nil)
        }, proxyFailed: { [weak self] code in await self?.proxyFailed(code) })
    }
}
