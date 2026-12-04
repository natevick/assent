import Foundation

struct DeviceRequest: Decodable, Equatable, Sendable {
    let pending: PendingRequest
    let command: String
    let quick: Bool
    let quickOff: String

    private enum Fields: String, CodingKey { case command, quick, quickOff }

    init(from decoder: any Decoder) throws {
        pending = try PendingRequest(from: decoder)
        let fields = try decoder.container(keyedBy: Fields.self)
        command = try fields.decode(String.self, forKey: .command)
        quick = try fields.decode(Bool.self, forKey: .quick)
        quickOff = try fields.decode(String.self, forKey: .quickOff)
    }

    var card: NotificationCard {
        let session = pending.session
        let aws = pending.aws.map { [$0.profile, $0.account, $0.role, $0.sts ? "STS minted" : ""].filter { !$0.isEmpty }.joined(separator: " ") }
        return NotificationCard(
            id: pending.id, fingerprint: pending.fingerprint, kind: pending.kind, root: pending.root, command: command,
            creds: pending.creds, profile: pending.profile, aws: aws ?? "", context: pending.context, details: pending.details,
            cwd: pending.cwd, sessionCheck: session.map { $0.id.isEmpty ? $0.status : "\($0.id): \($0.status)" } ?? "none",
            reason: pending.reason, sessionName: session?.name ?? "", claims: session?.claims ?? "", pane: session?.pane ?? "",
            quickOff: quickOff, tail: nil)
    }

    var offersQuickApprove: Bool { quick && quickOff.isEmpty && !pending.root && !pending.fingerprint.isEmpty && !command.isEmpty }

    static let notListed = "No longer listed."

    var thread: String {
        guard let session = pending.session else { return "approval" }
        return session.id.isEmpty ? "pane:\(session.pane)" : "session:\(session.id)"
    }
}

struct NotificationFetcher: Sendable {
    enum Result: Equatable, Sendable {
        case found(DeviceRequest)
        case gone
        case failed
    }

    static let budget: TimeInterval = 20
    static let unreachableBudget: TimeInterval = 4

    let client: DeviceClient
    let signer: any DeviceSigner
    var pause: Duration = .milliseconds(500)
    var downPause: Duration = .seconds(2)
    var started = ContinuousClock.now

    private var elapsed: TimeInterval {
        let d = started.duration(to: .now).components
        return Double(d.seconds) + Double(d.attoseconds) / 1e18
    }

    func request(_ id: Int) async -> Result {
        do {
            let data = try await get("/api/device/request?id=\(id)")
            guard let found = try? JSONDecoder().decode(DeviceRequest.self, from: data), found.pending.id == id else { return .failed }
            return .found(found)
        } catch BrokerError.missing {
            return .gone
        } catch {
            return .failed
        }
    }

    func sessionTail(_ id: Int) async -> String? {
        struct Reply: Decodable {
            var id: Int
            var tail: String
        }
        guard let data = try? await get("/api/device/session?id=\(id)"),
              let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.id == id, !reply.tail.isEmpty else { return nil }
        return reply.tail
    }

    private func get(_ target: String) async throws -> Data {
        var resent = false
        while true {
            let left = Self.budget - 2 - elapsed
            guard left > 1, !Task.isCancelled else { throw BrokerError.uncertain }
            do {
                return try await client.get(target, signer: signer, timeout: min(left, 8), resend: !resent,
                                            until: started + .seconds(Self.budget - 2))
            } catch BrokerError.notSent where elapsed < Self.unreachableBudget {
                try await Task.sleep(for: pause)
            } catch BrokerError.brokerDown {
                let wait = Double(downPause.components.seconds) + Double(downPause.components.attoseconds) / 1e18
                guard Self.budget - 2 - elapsed - wait > 1 else { throw BrokerError.brokerDown }
                try await Task.sleep(for: downPause)
            } catch let error as BrokerError where !resent && (error == .deviceRefused || error == .uncertain) {
                resent = true
            }
        }
    }
}

enum ActionOutcome: Equatable, Sendable {
    case done
    case replace(String)

    static let openApp = ActionOutcome.replace("Not sent. Open the app.")
    static let tailnetDown = ActionOutcome.replace("Not sent. Built-in Tailscale did not connect. Open the app.")
    static let tailnetSignedOut = ActionOutcome.replace("Not sent. Built-in Tailscale is signed out. Open the app.")

    static func tailnet(_ state: TailnetState) -> ActionOutcome {
        switch state {
        case .signedOut, .needsLogin: tailnetSignedOut
        default: tailnetDown
        }
    }
    static let unknownNode = ActionOutcome.replace("Not sent. Open the app to add this connection.")

    static func of(_ error: any Error, locked: Bool, device: String) -> ActionOutcome {
        if let error = error as? BrokerError, error != .signing { return of(error) }
        return locked ? .replace("Not sent. Unlock your \(device), then open the app.") : .openApp
    }

    static func of(_ error: BrokerError) -> ActionOutcome {
        switch error {
        case .stale: .replace("Changed. Open the app.")
        case .gone: .replace("No longer waiting")
        case .uncertain, .server, .unreadable: .replace("Not confirmed. Open the app.")
        case .clockOff: .replace("Not sent. This device's clock is off.")
        case .unknownNode: .unknownNode
        default: .openApp
        }
    }
}
