import Foundation

struct NotificationCard: Codable, Equatable, Sendable {
    static let userInfoName = "card"

    var id: Int
    var fingerprint: String
    var kind: String
    var root: Bool
    var command: String
    var creds: [String]
    var profile: String
    var aws: String
    var context: String
    var details: String
    var cwd: String
    var sessionCheck: String
    var reason: String
    var sessionName: String
    var claims: String
    var pane: String
    var quickOff: String
    var tail: String?

    var title: String { root ? "ROOT: approval #\(id)" : "Approval #\(id)" }

    var body: String {
        var lines = [command]
        if !creds.isEmpty { lines.append("Credentials: " + creds.joined(separator: ", ")) }
        if !aws.isEmpty { lines.append("AWS: " + aws) }
        if !cwd.isEmpty { lines.append("In: " + cwd) }
        if !reason.isEmpty { lines.append("Reason (claimed): " + reason) }
        return lines.joined(separator: "\n")
    }

    var subtitle: String { sessionName.isEmpty ? "" : "\(sessionName) (claimed)" }

    var encoded: String? { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } }

    static func decode(_ userInfo: [AnyHashable: Any]) -> NotificationCard? {
        guard let text = userInfo[userInfoName] as? String else { return nil }
        return try? JSONDecoder().decode(Self.self, from: Data(text.utf8))
    }
}

enum NotificationNames {
    static let pending = "BROKER_PENDING"
    static let quick = "BROKER_QUICK"
    static let alert = "BROKER_ALERT"
    static let deviceCode = "BROKER_DEVICECODE"
    static let approve = "APPROVE"
    static let deny = "DENY"
    static let open = "OPEN"
    static let start = "START_SESSION"

    static func requestID(_ userInfo: [AnyHashable: Any]) -> Int? {
        if let n = userInfo["id"] as? Int { return n }
        return (userInfo["id"] as? String).flatMap { $0.wholeMatch(of: /[0-9]{1,15}/) == nil ? nil : Int($0) }
    }
}
