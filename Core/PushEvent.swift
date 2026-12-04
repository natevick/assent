import Foundation

enum PushKind: String, Sendable {
    case approval, alert, devicecode
}

enum PushEvent: Equatable, Sendable {
    case approval(Int)
    case alert(String, count: Int)
    case deviceCode(String)
    case clear(PushKind, String)

    static let clears = ["clear": PushKind.approval, "alert-clear": .alert, "devicecode-clear": .devicecode]

    init?(_ userInfo: [AnyHashable: Any]) {
        guard let type = userInfo["t"] as? String else { return nil }
        if let kind = Self.clears[type] {
            guard let id = Self.id(kind, userInfo) else { return nil }
            self = .clear(kind, id)
            return
        }
        guard let kind = PushKind(rawValue: type), let id = Self.id(kind, userInfo) else { return nil }
        switch kind {
        case .approval: self = .approval(Int(id)!)
        case .alert: self = .alert(id, count: max(1, userInfo["n"] as? Int ?? 1))
        case .devicecode: self = .deviceCode(id)
        }
    }

    private static func id(_ kind: PushKind, _ userInfo: [AnyHashable: Any]) -> String? {
        if kind == .approval {
            guard let n = NotificationNames.requestID(userInfo), (0...999_999_999_999_999).contains(n) else { return nil }
            return String(n)
        }
        guard let id = userInfo["id"] as? String, id.wholeMatch(of: /[A-Za-z0-9_-]{1,32}/) != nil else { return nil }
        return id
    }

    var kind: PushKind {
        switch self {
        case .approval: .approval
        case .alert: .alert
        case .deviceCode: .devicecode
        case .clear(let kind, _): kind
        }
    }

    var id: String {
        switch self {
        case .approval(let id): String(id)
        case .alert(let id, _), .deviceCode(let id), .clear(_, let id): id
        }
    }

    var opens: PushTarget? {
        switch self {
        case .approval(let id): .approval(id)
        case .alert, .deviceCode: .alerts
        case .clear: nil
        }
    }

    var starts: PushTarget? {
        guard case .alert(let id, let count) = self else { return nil }
        return count == 1 ? .session(id) : .alerts
    }

    static func approvalInfo(_ id: Int) -> [String: Any] { ["t": PushKind.approval.rawValue, "id": id] }
}

enum PushTarget: Equatable, Sendable {
    case approval(Int)
    case alerts
    case session(String)
}
