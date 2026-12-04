import Foundation

struct DeliveredPush: Equatable, Sendable {
    let identifier: String
    let date: Date
    let event: PushEvent
}

struct LoadedAlerts: Equatable, Sendable {
    let alerts: [BrokerAlert]
    let revBefore: UInt64
    let revAfter: UInt64

    var unread: Set<String> { Set(alerts.filter { !$0.read }.map(\.id)) }

    func agrees(with summary: AlertsSummary) -> Bool {
        revBefore == revAfter && revAfter == summary.rev && alerts.count == summary.total && unread.count == summary.unread
    }
}

struct RemovalFacts: Equatable, Sendable {
    var unlocked: Bool
    var live: Bool
    var connected: Bool
    var summary: AlertsSummary?
    var loaded: LoadedAlerts?
    var codes: Set<String>?

    private var trusted: Bool { unlocked && live && connected }

    var unreadAlerts: Set<String>? {
        guard trusted, let summary, let loaded, loaded.agrees(with: summary) else { return nil }
        return loaded.unread
    }

    var liveCodes: Set<String>? { trusted ? codes : nil }

    func absent(_ event: PushEvent) -> Bool? {
        switch event {
        case .alert(let id, let count): unreadAlerts.map { count > 1 ? $0.isEmpty : !$0.contains(id) }
        case .deviceCode(let id): liveCodes.map { !$0.contains(id) }
        case .approval, .clear: nil
        }
    }
}

struct RemovalWatch: Sendable {
    static let wait: TimeInterval = 5

    private var since: [String: (event: PushEvent, at: TimeInterval)] = [:]

    mutating func note(_ facts: RemovalFacts) {
        since = since.filter { facts.absent($0.value.event) == true }
    }

    mutating func due(_ facts: RemovalFacts, _ delivered: [DeliveredPush], at now: TimeInterval) -> [DeliveredPush] {
        note(facts)
        since = since.filter { entry in delivered.contains { $0.identifier == entry.key && $0.event == entry.value.event } }
        for push in delivered where facts.absent(push.event) == true && since[push.identifier] == nil {
            since[push.identifier] = (push.event, now)
        }
        return delivered.filter { push in since[push.identifier].map { now - $0.at >= Self.wait } ?? false }
    }

    func confirmed(_ due: [DeliveredPush], _ facts: RemovalFacts, loadStarted: Date) -> [String] {
        due.filter { since[$0.identifier] != nil && $0.date < loadStarted && facts.absent($0.event) == true }.map(\.identifier)
    }
}

enum Delivered {
    static func cleared(by event: PushEvent, among delivered: [DeliveredPush]) -> [String] {
        guard case .clear(let kind, let id) = event else { return [] }
        return delivered.filter { $0.event.kind == kind && $0.event.id == id }.map(\.identifier)
    }
}
