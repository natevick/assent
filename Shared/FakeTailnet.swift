#if targetEnvironment(simulator)
import Foundation
import Network

actor FakeTailnetNode: TailnetNode {
    private let config: TailnetConfig
    private var state: String
    private let after: (TimeInterval, String)?
    private var notify: (@Sendable (Data) -> Void)?
    private var switcher: Task<Void, Never>?

    init(config: TailnetConfig, state: String, after: String?) {
        self.config = config
        self.state = state
        self.after = after.flatMap { text in
            let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let seconds = TimeInterval(parts[0]) else { return nil }
            return (seconds, parts[1])
        }
    }

    static func hasState(_ state: String, folder: URL) -> Bool {
        state != "signedOut" || TailnetConfig.hasState(folder)
    }

    func start() async throws {
        if state == "signedOut" { state = "needsLogin" }
        if switcher == nil, let after {
            switcher = Task { [weak self] in
                try? await Task.sleep(for: .seconds(after.0))
                await self?.become(after.1)
            }
        }
        send()
    }

    private func become(_ next: String) {
        state = next
        send()
    }

    private var code: Int {
        switch state {
        case "starting": 5
        case "needsLogin": 2
        case "needsApproval": 3
        case "running": 6
        case "failed": 4
        default: 0
        }
    }

    private func send() {
        var fields: [String: Any] = ["State": code]
        if state == "needsLogin" { fields["BrowseToURL"] = "https://login.tailscale.com/a/preview" }
        if state == "failed" { fields["ErrMessage"] = "The fake node failed." }
        guard let data = try? JSONSerialization.data(withJSONObject: fields) else { return }
        notify?(data)
    }

    func watch(notify: @escaping @Sendable (Data) -> Void, failed: @escaping @Sendable (any Error) -> Void) async {
        self.notify = notify
        send()
    }

    func waitRunning(within seconds: TimeInterval) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while state != "running", Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
        return state == "running"
    }

    func status() async throws -> Data {
        let fields: [String: Any] = [
            "BackendState": "Running",
            "Self": ["DNSName": "\(config.hostName).tailnet-test.ts.net.", "TailscaleIPs": ["100.64.0.7", "fd7a:115c:a1e0::7"],
                     "KeyExpiry": "2027-06-01T00:00:00Z", "Relay": "sea", "UserID": 1],
            "CurrentTailnet": ["Name": "tailnet-test.ts.net", "MagicDNSSuffix": "tailnet-test.ts.net"],
            "User": ["1": ["LoginName": "owner@example.com", "DisplayName": "Owner"]],
            "Peer": ["nodekey:broker": ["DNSName": "broker.tailnet-test.ts.net.", "TailscaleIPs": ["100.64.0.1"],
                                        "CurAddr": "203.0.113.7:41641", "Relay": "sea"]],
        ]
        return try JSONSerialization.data(withJSONObject: fields)
    }

    func proxies() async throws -> [ProxyConfiguration] { [] }

    func login() async throws {
        send()
    }

    func close() async {
        switcher?.cancel()
        switcher = nil
        notify = nil
    }
}
#endif
