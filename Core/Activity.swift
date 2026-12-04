import Foundation

struct ActivityEntry: Decodable, Equatable, Sendable {
    var raw = ""
    var tone = ""
    var command = ""
    var decision = ""
    var tail = ""
    var kind = ""
    var sessionId = ""
    var session = ""
    var sessionStatus = ""
    var failed = false
    var grantId = ""
    var timestamp = ""

    private enum Fields: String, CodingKey {
        case raw, tone, command, decision, tail, kind, sessionId, session, sessionStatus, failed, grantId, timestamp
    }

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Fields.self)
        func text(_ field: Fields) throws -> String { try c.decodeIfPresent(String.self, forKey: field) ?? "" }
        raw = try text(.raw)
        tone = try text(.tone)
        command = try text(.command)
        decision = try text(.decision)
        tail = try text(.tail)
        kind = try text(.kind)
        sessionId = try text(.sessionId)
        session = try text(.session)
        sessionStatus = try text(.sessionStatus)
        failed = try c.decodeIfPresent(Bool.self, forKey: .failed) ?? false
        grantId = try text(.grantId)
        timestamp = try text(.timestamp)
    }

    func matches(_ query: String) -> Bool {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        if wanted.isEmpty { return true }
        return [raw, command, decision, session, sessionId, grantId].contains { $0.localizedCaseInsensitiveContains(wanted) }
    }
}

enum ActivityFilter: String, CaseIterable, Identifiable, Sendable {
    case all, alerts, allowed, denied, grants, timeouts

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    func includes(_ entry: ActivityEntry) -> Bool {
        switch self {
        case .all: true
        case .alerts: false
        case .allowed: entry.kind == "allow" || entry.kind == "approved"
        case .denied: ["deny", "denied", "lockdown"].contains(entry.kind)
        case .grants: entry.kind.hasPrefix("grant-")
        case .timeouts: entry.kind == "timeout"
        }
    }
}

struct ActivityRow: Identifiable, Equatable, Sendable {
    let id: String
    let entry: ActivityEntry

    static func newestFirst(_ entries: [ActivityEntry], _ filter: ActivityFilter, _ query: String) -> [ActivityRow] {
        var seen: [String: Int] = [:]
        let rows = entries.map { entry in
            let key = [entry.timestamp, entry.raw, entry.command, entry.decision].joined(separator: "\u{0}")
            seen[key, default: 0] += 1
            return ActivityRow(id: "\(key)\u{0}\(seen[key]!)", entry: entry)
        }
        return rows.filter { filter.includes($0.entry) && $0.entry.matches(query) }.reversed()
    }
}

struct AlertsSummary: Decodable, Equatable, Sendable {
    var total: Int
    var unread: Int
    var rev: UInt64
}

struct DeviceCode: Decodable, Equatable, Identifiable, Sendable {
    var id: String
    var session: String
    var url: String
    var link: Bool
    var code: String
    var expiresAt: Int64

    var safeURL: URL? {
        guard link, let parsed = URL(string: url), parsed.scheme == "https", parsed.user() == nil, let host = parsed.host()?.lowercased(),
              host.wholeMatch(of: /device\.sso\.[a-z0-9-]+\.amazonaws\.com|[a-z0-9-]+\.awsapps\.com|[a-z0-9-]+\.signin\.aws/) != nil
        else { return nil }
        return parsed
    }

    func expiry(at now: Date) -> String {
        let left = Int((Double(expiresAt) / 1000 - now.timeIntervalSince1970).rounded(.down))
        if left <= 0 { return "expired" }
        return left < 60 ? "expires in \(left)s" : "expires in \((left + 59) / 60)m"
    }
}

struct BrokerAlert: Decodable, Equatable, Identifiable, Sendable {
    var id: String
    var at: Int64
    var text: String
    var session: String
    var status: String
    var pane: String
    var read: Bool

    var caller: String { session.isEmpty ? "unknown caller" : session }
}

struct About: Decodable, Equatable, Sendable {
    var version: String
    var brokerConnected: Bool
    var mux: String
    var machines: [String]
    var approvalMachines: [String]

    private enum Fields: String, CodingKey { case version, brokerConnected, mux, machines, approvalMachines }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Fields.self)
        version = try c.decode(String.self, forKey: .version)
        brokerConnected = try c.decode(Bool.self, forKey: .brokerConnected)
        mux = try c.decodeIfPresent(String.self, forKey: .mux) ?? ""
        machines = try c.decodeIfPresent([String].self, forKey: .machines) ?? []
        approvalMachines = try c.decodeIfPresent([String].self, forKey: .approvalMachines) ?? []
    }
}

enum BypassDuration: String, CaseIterable, Identifiable, Sendable {
    case quarter = "15m", hour = "1h", workday = "8h", today = "until-midnight"

    var id: String { rawValue }
    var label: String { self == .today ? "today" : rawValue }
}

struct ModeLabel: Equatable, Sendable {
    enum Tone: Sendable { case plain, warning, danger }

    var text: String
    var tone: Tone

    init(_ mode: String, expiresAt: Int64?, at now: Date) {
        switch mode {
        case "": self.init(text: "Unknown", tone: .plain)
        case "normal": self.init(text: "NORMAL", tone: .plain)
        case "lockdown": self.init(text: "LOCKDOWN", tone: .danger)
        case "bypass":
            guard let expiresAt else {
                self.init(text: "BYPASS", tone: .warning)
                return
            }
            let left = Int((Double(expiresAt) / 1000 - now.timeIntervalSince1970).rounded(.down))
            if left <= 0 {
                self.init(text: "NORMAL", tone: .plain)
            } else {
                let clock = left >= 3600 ? String(format: "%d:%02d:%02d", left / 3600, left / 60 % 60, left % 60) : String(format: "%d:%02d", left / 60, left % 60)
                self.init(text: "BYPASS \(clock)", tone: .warning)
            }
        default: self.init(text: mode.uppercased(), tone: .warning)
        }
    }

    private init(text: String, tone: Tone) {
        self.text = text
        self.tone = tone
    }
}

enum Age {
    static func date(_ timestamp: String) -> Date? {
        (try? Date(timestamp, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)))
            ?? (try? Date(timestamp, strategy: .iso8601))
    }

    static func text(_ date: Date?, at now: Date) -> String {
        guard let date else { return "" }
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86400)d"
    }
}
