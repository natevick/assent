import Foundation
import Network

enum ServiceNodeRule {
    static let appQuiet: TimeInterval = 30
    static let wait: TimeInterval = 10

    static func starts(builtIn: Bool, hasState: Bool, appNodeAge: TimeInterval?) -> Bool {
        guard builtIn, hasState else { return false }
        guard let appNodeAge else { return true }
        return appNodeAge > appQuiet
    }

    static func needsBroker(_ event: PushEvent) -> Bool {
        if case .approval = event { return true }
        return event.kind != .approval && event.opens != nil
    }
}

actor ServiceNodes {
    private let make: @Sendable () -> any TailnetNode
    private var node: (any TailnetNode)?
    private var users = 0

    init(make: @escaping @Sendable () -> any TailnetNode) {
        self.make = make
    }

    func acquire() async -> any TailnetNode {
        users += 1
        if let node { return node }
        let made = make()
        node = made
        try? await made.start()
        return made
    }

    func closeNow() async {
        users = 0
        let old = node
        node = nil
        await old?.close()
    }

    func release() async {
        users = max(0, users - 1)
        guard users == 0, let old = node else { return }
        node = nil
        await old.close()
    }
}

enum ServiceRun {
    static func deliver(received: Date, receivedAt: ContinuousClock.Instant, now: @Sendable () -> Date, nodes: ServiceNodes,
                        fetch: @Sendable (any StreamTransport, ContinuousClock.Instant) async -> Void, finish: @Sendable () -> Void) async {
        let node = await nodes.acquire()
        let left = max(0, ServiceNodeRule.wait - now().timeIntervalSince(received))
        guard await node.waitRunning(within: left), let proxies = try? await node.proxies() else {
            await nodes.release()
            return finish()
        }
        await fetch(HTTPTransport(proxies: proxies), receivedAt)
        finish()
        await nodes.release()
    }
}
