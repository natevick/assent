import Foundation
import Network

protocol TailnetNode: AnyObject, Sendable {
    func start() async throws
    func watch(notify: @escaping @Sendable (Data) -> Void, failed: @escaping @Sendable (any Error) -> Void) async
    func waitRunning(within seconds: TimeInterval) async -> Bool
    func status() async throws -> Data
    func proxies() async throws -> [ProxyConfiguration]
    func login() async throws
    func close() async
}

struct TailnetDevice: Equatable, Sendable {
    let login: String
    let tailnet: String
    let name: String
    let address: String
}

enum TailnetState: Equatable, Sendable {
    case signedOut
    case starting
    case needsLogin(URL?)
    case needsApproval
    case running(TailnetDevice)
    case failed(String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    var words: String {
        switch self {
        case .running: "Connected"
        case .starting: "Connecting…"
        case .signedOut, .needsLogin: "Signed out"
        case .needsApproval: "Waiting for approval"
        case .failed(let sentence): sentence
        }
    }

    static let stopped = "Built-in Tailscale stopped."
}

struct TailnetNotify: Sendable {
    let state: Int?
    let browseToURL: String?
    let errMessage: String?

    private struct Raw: Decodable {
        var State: Int?
        var BrowseToURL: String?
        var ErrMessage: String?
    }

    init?(_ data: Data) {
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data) else { return nil }
        state = raw.State
        browseToURL = raw.BrowseToURL
        errMessage = raw.ErrMessage
    }

    func next(after current: TailnetState) -> TailnetState? {
        if let errMessage, !errMessage.isEmpty { return .failed(errMessage) }
        if let browseToURL, !browseToURL.isEmpty {
            return .needsLogin(TailnetLogin.checked(browseToURL))
        }
        switch state {
        case 0, 5: return .starting
        case 1, 4: return .failed(TailnetState.stopped)
        case 2:
            if case .needsLogin(let url) = current { return .needsLogin(url) }
            return .needsLogin(nil)
        case 3: return .needsApproval
        case 6: return nil
        default: return current == .signedOut ? .starting : current
        }
    }

    var running: Bool { state == 6 }
}

enum TailnetLogin {
    static let hosts: Set<String> = ["login.tailscale.com", "controlplane.tailscale.com"]

    static func checked(_ text: String) -> URL? {
        guard let parts = URLComponents(string: text), parts.scheme == "https", let host = parts.host?.lowercased(),
              hosts.contains(host), parts.user == nil, parts.password == nil, parts.port == nil, let url = parts.url else { return nil }
        return url
    }
}

struct TailnetStatus: Sendable {
    struct Peer: Decodable, Sendable {
        var DNSName: String?
        var Relay: String?
        var CurAddr: String?
        var TailscaleIPs: [String]?
    }

    private struct Raw: Decodable {
        struct Me: Decodable {
            var DNSName: String?
            var TailscaleIPs: [String]?
            var KeyExpiry: String?
            var Relay: String?
            var UserID: Int64?
        }
        struct Net: Decodable {
            var Name: String?
            var MagicDNSSuffix: String?
        }
        struct Who: Decodable { var LoginName: String? }
        var BackendState: String?
        var `Self`: Me?
        var CurrentTailnet: Net?
        var User: [String: Who]?
        var Peer: [String: Peer]?
    }

    let device: TailnetDevice
    let keyExpiry: Date?
    let relay: String
    let peers: [Peer]

    init?(_ data: Data) {
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data), let me = raw.Self else { return nil }
        let user = me.UserID.flatMap { raw.User?[String($0)] }?.LoginName ?? raw.User?.values.first?.LoginName ?? ""
        let address = (me.TailscaleIPs ?? []).first { $0.wholeMatch(of: /100\.\d+\.\d+\.\d+/) != nil } ?? ""
        var name = me.DNSName ?? ""
        if name.hasSuffix(".") { name.removeLast() }
        device = TailnetDevice(login: user, tailnet: raw.CurrentTailnet?.Name ?? "", name: name, address: address)
        keyExpiry = me.KeyExpiry.flatMap(Self.date)
        relay = me.Relay ?? ""
        peers = Array((raw.Peer ?? [:]).values)
    }

    static func date(_ text: String) -> Date? {
        var trimmed = text
        if let dot = trimmed.firstIndex(of: "."), let end = trimmed[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            trimmed.removeSubrange(dot..<end)
        }
        guard !trimmed.hasPrefix("0001-") else { return nil }
        return ISO8601DateFormatter().date(from: trimmed)
    }

    var devices: Int { peers.count }

    var udp: String { peers.contains { !($0.CurAddr ?? "").isEmpty } ? "Yes" : "Not seen" }

    var relayWords: String { relay.isEmpty ? "None" : relay }

    func expiryWords(_ format: (Date) -> String) -> String { keyExpiry.map(format) ?? "Never" }

    func brokerRow(host: String) -> String {
        let want = host.lowercased()
        guard !want.isEmpty, let peer = peers.first(where: { ($0.DNSName ?? "").lowercased().trimmingSuffix(".") == want }) else { return "Not visible" }
        if !(peer.CurAddr ?? "").isEmpty { return "Direct" }
        return "Relay \(peer.Relay ?? "")"
    }
}

extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}

struct TailnetConfig: Equatable, Sendable {
    static let controlURL = "https://controlplane.tailscale.com"
    static let controlHost = "controlplane.tailscale.com"

    let hostName: String
    let folder: URL
    let ephemeral: Bool
    let controlURL: String

    enum Idiom: Sendable { case phone, pad, simulator }

    static func defaultName(_ idiom: Idiom) -> String {
        switch idiom {
        case .phone: "assent-iphone"
        case .pad: "assent-ipad"
        case .simulator: "assent-simulator"
        }
    }

    static func make(idiom: Idiom, container: URL, preferred: String?) -> TailnetConfig {
        TailnetConfig(hostName: preferred ?? defaultName(idiom), folder: folder(in: container), ephemeral: false, controlURL: controlURL)
    }

    static func folder(in container: URL) -> URL { container.appending(path: "tailscale", directoryHint: .isDirectory) }

    static func appNode(in container: URL) -> URL { container.appending(path: "app-node") }

    static func prepare(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var marked = folder
        try marked.setResourceValues(values)
    }

    static func hasState(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: "tailscaled.state").path)
    }
}

final class TailnetSettings: @unchecked Sendable {
    static let suite = "group.codes.vick.broker"
    static let hyphenSentence = "Use lowercase letters, digits and hyphens."

    private let defaults: UserDefaults

    init(defaults: UserDefaults? = UserDefaults(suiteName: TailnetSettings.suite)) {
        self.defaults = defaults ?? .standard
    }

    var builtIn: Bool {
        get { defaults.object(forKey: "builtIn") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "builtIn") }
    }

    var preferredHostname: String? { defaults.string(forKey: "preferredHostname") }

    @discardableResult func save(hostname: String) -> Bool {
        guard Self.valid(hostname) else { return false }
        defaults.set(hostname, forKey: "preferredHostname")
        return true
    }

    static func valid(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?/) != nil
    }
}
