import Foundation
import Observation

struct SignedUnlock: Sendable {
    let request: URLRequest
    let signedAt: Date
}

enum UnlockFailure: Equatable, Sendable {
    case offline
    case unreachable
    case webServer
    case certificate
    case clock
    case lost
    case refused
    case notAllowed
    case server(Int)
    case unreadable
    case slowFaceID
    case signing
    case unknownNode
    case tailnetSignedOut
    case tailnetApproval
    case tailnetStarting
    case tailnetFailed(String)

    var resent: Bool {
        switch self {
        case .offline, .unreachable, .webServer: true
        case .certificate, .clock, .lost, .refused, .notAllowed, .server, .unreadable, .slowFaceID, .signing, .unknownNode,
             .tailnetSignedOut, .tailnetApproval, .tailnetStarting, .tailnetFailed: false
        }
    }

    var sentence: String {
        switch self {
        case .offline: "This phone is offline."
        case .unreachable: "Cannot reach the broker. Check that Tailscale is on."
        case .webServer: "The broker's web server is not answering."
        case .certificate: "The broker's certificate was refused."
        case .clock: "This device's clock is off, or the broker just restarted. Try again in a moment."
        case .lost: "The broker got this but its answer was lost. Try again."
        case .refused: "The broker refused this device. If it repeats, the device may be revoked."
        case .notAllowed: "The broker does not allow this from this device."
        case .server(let status): "The broker failed (HTTP \(status))."
        case .unreadable: "The broker's reply could not be read. The app may need an update."
        case .slowFaceID: "Face ID took too long. Try again."
        case .signing: BrokerError.signing.sentence
        case .unknownNode: "The broker does not know this connection yet."
        case .tailnetSignedOut: "Built-in Tailscale is signed out. Sign in in Settings, or turn it off to use the Tailscale app."
        case .tailnetApproval: "This device is waiting for approval in the Tailscale admin console."
        case .tailnetStarting: "Built-in Tailscale could not connect."
        case .tailnetFailed(let sentence): sentence
        }
    }
}

enum UnlockAnswer: Equatable, Sendable {
    case opened(String)
    case failed(UnlockFailure, seen: Bool)

    private static let certificate: Set<URLError.Code> = [
        .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
        .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired,
        .appTransportSecurityRequiresSecureConnection,
    ]
    private static let offline: Set<URLError.Code> = [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive]

    static func of(_ error: any Error) -> Self {
        guard let code = (error as? URLError)?.code else { return .failed(.unreachable, seen: false) }
        if certificate.contains(code) { return .failed(.certificate, seen: true) }
        if offline.contains(code) { return .failed(.offline, seen: true) }
        return .failed(.unreachable, seen: SendFailure.neverLeft.contains(code))
    }

    static func of(_ data: Data, _ response: HTTPURLResponse, unseen: Bool, now: Date) -> Self {
        switch response.statusCode {
        case 200: DeviceClient.token(data).map(Self.opened) ?? .failed(.unreadable, seen: true)
        case 401: .failed(refusal(data, response, unseen: unseen, now: now), seen: true)
        case 403: .failed(.notAllowed, seen: true)
        case 502, 503, 504: .failed(.webServer, seen: false)
        default: .failed(.server(response.statusCode), seen: true)
        }
    }

    private static func refusal(_ data: Data, _ response: HTTPURLResponse, unseen: Bool, now: Date) -> UnlockFailure {
        switch DeviceClient.code(data) {
        case "clock": .clock
        case "unknown_node": .unknownNode
        case nil where unseen: .lost
        case nil where DeviceClient.clockOff(response, now): .clock
        default: .refused
        }
    }
}

struct FaceAsk: Equatable, Sendable {
    enum Cause: Equatable, Sendable { case start, back, ended }

    static let quiet: TimeInterval = 600

    private(set) var owed: Cause?
    private var endAsked: TimeInterval?

    mutating func start(justEnrolled: Bool) {
        endAsked = nil
        if !justEnrolled { owed = .start }
    }

    mutating func back(session: Bool, sendable: Bool) {
        guard !session, !sendable else { return }
        endAsked = nil
        owed = .back
    }

    mutating func ended(at now: TimeInterval) {
        if let endAsked, now - endAsked < Self.quiet { return }
        if owed == nil { owed = .ended }
    }

    mutating func drop() { owed = nil }

    mutating func take(active: Bool, signing: Bool, out: Bool, sendable: Bool, at now: TimeInterval) -> Bool {
        guard let cause = owed, active, !signing, !out, !sendable else { return false }
        owed = nil
        if cause == .ended { endAsked = now }
        return true
    }
}

@MainActor @Observable final class Unlocker {
    enum Phase: Equatable {
        case idle
        case tailnet
        case connecting(UnlockFailure?)
        case gaveUp(UnlockFailure)
    }

    private struct Pending {
        let signed: SignedUnlock
        var firstSend: Date?
        var tries = 0
        var unseen = false
        var out = false
        var last: UnlockFailure?
    }

    private enum Raw: Sendable {
        case answer(Data, HTTPURLResponse)
        case failed(any Error)
        case cut
    }

    nonisolated static let resendFor: TimeInterval = 45
    nonisolated static let signatureLife: TimeInterval = 90
    nonisolated static let tryLimit: TimeInterval = 8
    nonisolated static let waits: [TimeInterval] = [1, 2, 3]
    nonisolated static let tailnetWait: TimeInterval = 20
    nonisolated static let tailnetPoll: TimeInterval = 0.25

    private(set) var phase = Phase.idle
    @ObservationIgnored var onOpen: (String) -> Void = { _ in }
    @ObservationIgnored var onSettled: () -> Void = {}
    @ObservationIgnored var hold: () -> () -> Void = { {} }

    @ObservationIgnored private let transport: any Transport
    @ObservationIgnored private let tailnet: () -> TailnetState?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let pause: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private let cut: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private var pending: Pending?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var active = true
    @ObservationIgnored private(set) var loop: Task<Void, Never>?

    init(transport: any Transport, tailnet: @escaping () -> TailnetState? = { nil }, now: @escaping () -> Date = { Date() },
         pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         cut: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.transport = transport
        self.tailnet = tailnet
        self.now = now
        self.pause = pause
        self.cut = cut
    }

    var out: Bool { pending?.out == true }

    var sendable: Bool { pending != nil && now() < deadline }

    private var deadline: Date {
        guard let pending else { return .distantPast }
        let life = pending.signed.signedAt.addingTimeInterval(Self.signatureLife)
        return pending.firstSend.map { min(life, $0.addingTimeInterval(Self.resendFor)) } ?? life
    }

    func begin(_ signed: SignedUnlock) {
        drop()
        pending = Pending(signed: signed)
        phase = .connecting(nil)
        guard sendable else { return giveUp(.slowFaceID) }
        start()
    }

    func fail(_ failure: UnlockFailure) {
        drop()
        phase = .gaveUp(failure)
    }

    func drop() {
        turn += 1
        loop?.cancel()
        loop = nil
        pending = nil
        phase = .idle
    }

    func leave() { active = false }

    func come() {
        active = true
        guard let pending, !pending.out, loop == nil else { return }
        if sendable { start() } else { giveUp(pending.last ?? .slowFaceID) }
    }

    private func start() {
        let mine = turn
        loop = Task { [weak self] in await self?.run(mine) }
    }

    private func giveUp(_ failure: UnlockFailure) {
        pending = nil
        loop = nil
        phase = .gaveUp(failure)
        onSettled()
    }

    private func run(_ mine: Int) async {
        while mine == turn, active, let last = pending.map(\.last) {
            guard sendable else { return giveUp(last ?? .slowFaceID) }
            switch await tailnetReady(mine) {
            case .stop:
                if mine == turn { loop = nil }
                return
            case .gaveUp(let failure): return giveUp(failure)
            case .send: break
            }
            guard sendable else { return giveUp(pending?.last ?? .slowFaceID) }
            let answer = await attempt()
            guard mine == turn else { return }
            pending?.out = false
            switch answer {
            case .opened(let session):
                drop()
                return onOpen(session)
            case .failed(let failure, let seen):
                guard failure.resent else { return giveUp(failure) }
                if !seen { pending?.unseen = true }
                pending?.last = failure
                phase = .connecting(failure)
            }
            let tries = pending?.tries ?? 1
            let wait = Self.waits[min(tries, Self.waits.count) - 1]
            guard now().addingTimeInterval(wait) < deadline else { return giveUp(pending?.last ?? .unreachable) }
            onSettled()
            guard active else { break }
            try? await pause(wait)
        }
        if mine == turn { loop = nil }
    }

    private enum Ready { case send, stop, gaveUp(UnlockFailure) }

    private func tailnetReady(_ mine: Int) async -> Ready {
        guard var state = tailnet() else { return .send }
        if state == .starting {
            let last = pending?.last
            phase = .tailnet
            let life = pending?.signed.signedAt.addingTimeInterval(Self.signatureLife) ?? now()
            let end = min(now().addingTimeInterval(Self.tailnetWait), life)
            while state == .starting, now() < end {
                try? await pause(Self.tailnetPoll)
                guard mine == turn, active else {
                    if mine == turn { phase = .connecting(last) }
                    return .stop
                }
                state = tailnet() ?? .starting
            }
            phase = .connecting(last)
        }
        switch state {
        case .running: return .send
        case .signedOut, .needsLogin: return .gaveUp(.tailnetSignedOut)
        case .needsApproval: return .gaveUp(.tailnetApproval)
        case .starting: return .gaveUp(.tailnetStarting)
        case .failed(let sentence): return .gaveUp(.tailnetFailed(sentence))
        }
    }

    private func attempt() async -> UnlockAnswer {
        guard var current = pending else { return .failed(.unreachable, seen: true) }
        let began = now()
        current.firstSend = current.firstSend ?? began
        current.tries += 1
        current.out = true
        pending = current
        let left = current.signed.signedAt.addingTimeInterval(Self.signatureLife).timeIntervalSince(began)
        let request = current.signed.request
        let limit = min(Self.tryLimit, left)
        let release = hold()
        defer { release() }
        let raw = await withTaskGroup(of: Raw.self) { [transport, cut] group in
            group.addTask {
                do {
                    let (data, response) = try await transport.send(request)
                    return .answer(data, response)
                } catch {
                    return .failed(error)
                }
            }
            group.addTask {
                try? await cut(limit)
                return .cut
            }
            defer { group.cancelAll() }
            return await group.next() ?? .cut
        }
        switch raw {
        case .answer(let data, let response): return .of(data, response, unseen: current.unseen, now: now())
        case .failed(let error): return .of(error)
        case .cut: return .failed(.unreachable, seen: false)
        }
    }
}
