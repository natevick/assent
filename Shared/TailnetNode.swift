import Foundation
import Network
import TailscaleKit

private struct QuietLog: LogSink {
    var logFileHandle: Int32? { nil }
    func log(_ message: String) {}
}

private actor BusConsumer: MessageConsumer {
    private let deliver: @Sendable (Data) -> Void
    private let failed: @Sendable (any Error) -> Void
    private let record: (@Sendable (Data) -> Void)?

    init(deliver: @escaping @Sendable (Data) -> Void, failed: @escaping @Sendable (any Error) -> Void, record: (@Sendable (Data) -> Void)?) {
        self.deliver = deliver
        self.failed = failed
        self.record = record
    }

    func notify(_ notify: Ipn.Notify) async {
        guard let data = try? JSONEncoder().encode(notify) else { return }
        record?(data)
        deliver(data)
    }

    func error(_ error: any Error) {
        failed(error)
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}

actor KitNode: TailnetNode {
    static let closeWait: TimeInterval = 3
    private let config: TailnetConfig
    private let record: URL?
    private var node: TailscaleNode?
    private var processor: MessageProcessor?
    private var up: Task<Bool, Never>?
    private var closed = false

    init(config: TailnetConfig, record: URL?) {
        self.config = config
        self.record = record
    }

    private func made() throws -> TailscaleNode {
        if let node { return node }
        if closed { throw TailscaleError.badInterfaceHandle }
        try TailnetConfig.prepare(config.folder)
        let made = try TailscaleNode(config: Configuration(hostName: config.hostName, path: config.folder.path, authKey: nil,
                                                           controlURL: config.controlURL, ephemeral: config.ephemeral),
                                     logger: QuietLog())
        node = made
        return made
    }

    func start() async throws {
        let made = try made()
        if up == nil {
            up = Task { (try? await made.up()) != nil }
        }
    }

    func watch(notify: @escaping @Sendable (Data) -> Void, failed: @escaping @Sendable (any Error) -> Void) async {
        await processor?.cancel()
        processor = nil
        do {
            let made = try made()
            let client = LocalAPIClient(localNode: made, logger: QuietLog())
            let line = record.map { file in { @Sendable (data: Data) in Self.append(data, to: file) } }
            processor = try await client.watchIPNBus(mask: [.initialState, .prefs, .noPrivateKeys],
                                                     consumer: BusConsumer(deliver: notify, failed: failed, record: line))
        } catch {
            failed(error)
        }
    }

    func waitRunning(within seconds: TimeInterval) async -> Bool {
        guard let made = try? made() else { return false }
        let running = up ?? Task { (try? await made.up()) != nil }
        up = running
        let timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { try? await made.close() }
        }
        let result = await running.value
        timer.cancel()
        return result
    }

    func status() async throws -> Data {
        let data = try await made().statusJSON()
        if let record { Self.append(data, to: record) }
        return data
    }

    func proxies() async throws -> [ProxyConfiguration] {
        let session = URLSessionConfiguration.ephemeral
        try await session.proxyVia(try made())
        return session.proxyConfigurations
    }

    func login() async throws {
        try await LocalAPIClient(localNode: try made(), logger: QuietLog()).startLoginInteractive()
    }

    func close() async {
        closed = true
        await processor?.cancel()
        processor = nil
        up?.cancel()
        up = nil
        if let node {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let once = Once()
                Task {
                    try? await node.close()
                    once.run { done.resume() }
                }
                Task {
                    try? await Task.sleep(for: .seconds(Self.closeWait))
                    once.run { done.resume() }
                }
            }
        }
        node = nil
    }

    private static func append(_ data: Data, to file: URL) {
        let line = data + Data("\n".utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: file)
        }
    }
}

enum TailnetHome {
    static var idiom: TailnetConfig.Idiom {
        #if targetEnvironment(simulator)
        .simulator
        #else
        var name = utsname()
        uname(&name)
        let machine = withUnsafeBytes(of: name.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return machine.hasPrefix("iPad") ? .pad : .phone
        #endif
    }

    static var container: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: TailnetSettings.suite)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    static var folder: URL { TailnetConfig.folder(in: container) }

    static func config(idiom: TailnetConfig.Idiom, settings: TailnetSettings) -> TailnetConfig {
        TailnetConfig.make(idiom: idiom, container: container, preferred: settings.preferredHostname)
    }

    static var appNodeAge: TimeInterval? {
        let file = TailnetConfig.appNode(in: container)
        guard let when = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return nil }
        return Date().timeIntervalSince(when)
    }

    static var place: TailnetPlace {
        let folder = folder
        let appNode = TailnetConfig.appNode(in: container)
        return TailnetPlace(
            hasState: { TailnetFactory.hasState(folder) },
            prepare: { try TailnetConfig.prepare(folder) },
            deleteFolder: { try FileManager.default.removeItem(at: folder) },
            touchAppNode: { try? Data().write(to: appNode) },
            removeAppNode: { try? FileManager.default.removeItem(at: appNode) })
    }
}

enum TailnetFactory {
    static func make(_ config: TailnetConfig) -> any TailnetNode {
        #if targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        if env["BROKER_TAILNET"] == "real" {
            return KitNode(config: config, record: env["BROKER_TAILNET_RECORD"].map { URL(fileURLWithPath: $0) })
        }
        return FakeTailnetNode(config: config, state: env["BROKER_TAILNET"] ?? "running", after: env["BROKER_TAILNET_AFTER"])
        #else
        return KitNode(config: config, record: nil)
        #endif
    }

    static func hasState(_ folder: URL) -> Bool {
        #if targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        if env["BROKER_TAILNET"] != "real" { return FakeTailnetNode.hasState(env["BROKER_TAILNET"] ?? "running", folder: folder) }
        #endif
        return TailnetConfig.hasState(folder)
    }

    static func launchSettings(_ settings: TailnetSettings) {
        #if targetEnvironment(simulator)
        settings.builtIn = ProcessInfo.processInfo.environment["BROKER_BUILTIN"] != "off"
        #endif
    }
}
