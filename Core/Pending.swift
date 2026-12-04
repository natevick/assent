import Foundation

struct PendingRequest: Decodable, Hashable, Identifiable, Sendable {
    struct Session: Decodable, Hashable, Sendable {
        var name: String
        var status: String
        var id: String
        var claims: String
        var pane: String
    }

    struct AWS: Decodable, Hashable, Sendable {
        var profile: String
        var account: String
        var role: String
        var sts: Bool
    }

    var id: Int
    var fingerprint: String
    var kind: String
    var action: String
    var details: String
    var context: String
    var argv: [String]?
    var session: Session?
    var profile: String
    var creds: [String]
    var aws: AWS?
    var cwd: String
    var reason: String
    var expiresAt: Int64
    var root: Bool

    var command: String {
        guard let argv, !argv.isEmpty else { return action }
        return argv.map(Self.quote).joined(separator: " ")
    }

    private static let shellMeta = Set("'\"`\\$&|;<>()*?[]{}!#~")

    private static func quote(_ token: String) -> String {
        let t = token.replacingOccurrences(of: "\n", with: " ")
        if !t.isEmpty, !t.contains(where: { shellMeta.contains($0) || $0.isWhitespace }) { return t }
        return "'" + t.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

struct BrokerState: Decodable, Equatable, Sendable {
    struct Mode: Decodable, Equatable, Sendable {
        var mode: String
        var expiresAt: Int64?
    }

    var connected: Bool
    var serverNow: Int64
    var pending: [PendingRequest]
    var mode: Mode
    var notice: String
    var activity: [ActivityEntry]?
    var alerts: AlertsSummary?
    var deviceCodes: [DeviceCode]?

    private enum Fields: String, CodingKey { case connected, serverNow, pending, mode, notice, activity, alerts, deviceCodes }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Fields.self)
        connected = try c.decode(Bool.self, forKey: .connected)
        serverNow = try c.decode(Int64.self, forKey: .serverNow)
        pending = try c.decode([PendingRequest].self, forKey: .pending)
        mode = try c.decode(Mode.self, forKey: .mode)
        notice = (try? c.decode(String.self, forKey: .notice)) ?? ""
        activity = try? c.decode([ActivityEntry].self, forKey: .activity)
        alerts = try? c.decode(AlertsSummary.self, forKey: .alerts)
        deviceCodes = try? c.decode([DeviceCode].self, forKey: .deviceCodes)
    }

    var badge: Int { (alerts?.unread ?? 0) + (deviceCodes?.count ?? 0) }
}

struct ServerEvent: Equatable, Sendable {
    var name: String
    var data: String
}

struct EventParser {
    private var name = ""

    mutating func take(_ line: String) -> ServerEvent? {
        if let value = Self.field("event", line) {
            name = value
        } else if let value = Self.field("data", line) {
            defer { name = "" }
            return ServerEvent(name: name, data: value)
        }
        return nil
    }

    private static func field(_ key: String, _ line: String) -> String? {
        guard line.hasPrefix(key + ":") else { return nil }
        let rest = line.dropFirst(key.count + 1)
        return String(rest.first == " " ? rest.dropFirst() : rest)
    }
}
