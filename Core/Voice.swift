import Foundation

struct VoiceDesk: Sendable {
    var blocked: @Sendable () async -> ActionOutcome?
    var delivered: @Sendable () async -> [DeliveredPush]
    var fetch: @Sendable (Int) async -> NotificationFetcher.Result
    var decide: @Sendable (Decision, Int, String) async -> ActionOutcome
    var remove: @Sendable ([String]) async -> Void
    var approveBlocked: @Sendable () async -> Bool = { false }

    static let nothingWaiting = "Nothing is waiting in Assent."
    static let nothingSent = "Nothing was sent."
    static let unlockToApprove = "Unlock your iPhone to approve, or connect to CarPlay."
    static let commandLimit = 140

    struct Oldest: Sendable {
        let request: DeviceRequest
        let count: Int
        let identifiers: [String]
    }

    enum Found: Sendable {
        case none
        case oldest(Oldest)
        case stopped(String)
    }

    static func approvals(_ delivered: [DeliveredPush]) -> [(id: Int, identifiers: [String])] {
        var first: [Int: Date] = [:]
        var identifiers: [Int: [String]] = [:]
        for push in delivered {
            guard case .approval(let id) = push.event else { continue }
            first[id] = min(first[id] ?? push.date, push.date)
            identifiers[id, default: []].append(push.identifier)
        }
        return first.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }
            .map { (id: $0.key, identifiers: identifiers[$0.key] ?? []) }
    }

    static func summary(_ request: DeviceRequest) -> String {
        let command = request.command.count > commandLimit ? String(request.command.prefix(commandLimit)) + "…" : request.command
        return request.pending.root ? "root: \(command)" : command
    }

    static func text(_ outcome: ActionOutcome) -> String? {
        if case .replace(let text) = outcome { return text }
        return nil
    }

    func find() async -> Found {
        if let outcome = await blocked() { return .stopped(Self.text(outcome) ?? Self.nothingSent) }
        let waiting = Self.approvals(await delivered())
        var gone = 0
        for entry in waiting {
            switch await fetch(entry.id) {
            case .gone:
                gone += 1
            case .failed:
                return .stopped(Self.text(.openApp) ?? Self.nothingSent)
            case .found(let request):
                return .oldest(Oldest(request: request, count: waiting.count - gone, identifiers: entry.identifiers))
            }
        }
        return .none
    }

    func waiting() async -> String {
        switch await find() {
        case .none: Self.nothingWaiting
        case .stopped(let text): text
        case .oldest(let oldest): "\(oldest.count) waiting. Oldest: \(Self.summary(oldest.request))."
        }
    }

    func act(_ decision: Decision, confirm: @Sendable (String) async throws -> Void) async -> String {
        if decision == .approve, await approveBlocked() { return Self.unlockToApprove }
        let oldest: Oldest
        switch await find() {
        case .none: return Self.nothingWaiting
        case .stopped(let text): return text
        case .oldest(let found): oldest = found
        }
        if decision == .approve, !oldest.request.offersQuickApprove { return Self.text(.openApp) ?? Self.nothingSent }
        let verb = decision == .approve ? "Approve" : "Deny"
        do {
            try await confirm("\(verb) \(Self.summary(oldest.request))?")
        } catch {
            return Self.nothingSent
        }
        let outcome = await decide(decision, oldest.request.pending.id, oldest.request.pending.fingerprint)
        let more = oldest.count > 1 ? " \(oldest.count - 1) more waiting." : ""
        switch outcome {
        case .done:
            await remove(oldest.identifiers)
            return (decision == .approve ? "Approved." : "Denied.") + more
        case .replace(let text):
            return text
        }
    }
}
