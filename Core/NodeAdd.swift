import Foundation
import Observation

enum NodeAddAnswer: Equatable, Sendable {
    case pending(Date?)
    case bound

    static func expires(_ data: Data) -> Date? {
        struct Reply: Decodable { var expires: String? }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.expires.flatMap(TailnetStatus.date)
    }
}

@MainActor @Observable final class ConnectionAdder {
    enum Phase: Equatable {
        case idle
        case asking
        case waiting(Date?)
        case added
        case stopped(String)
    }

    static let every: TimeInterval = 3
    static let longest: TimeInterval = 600
    static let waitingSentence = "Waiting for approval on the broker. Run broker-web devices nodes there, then approve this device."
    static let addedSentence = "Connection added."
    static let lateSentence = "Not approved in time. Try again."

    private(set) var phase = Phase.idle
    @ObservationIgnored var onAdded: () -> Void = {}
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let pause: (TimeInterval) async -> Void
    @ObservationIgnored private var turn = 0

    init(now: @escaping () -> Date = { Date() },
         pause: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.now = now
        self.pause = pause
    }

    var running: Bool {
        switch phase {
        case .asking, .waiting: true
        default: false
        }
    }

    static func transient(_ error: BrokerError) -> Bool {
        switch error {
        case .uncertain, .notSent, .brokerDown, .clockOff: true
        case .server(let status): (500...599).contains(status)
        default: false
        }
    }

    func stop() {
        turn += 1
        phase = .idle
    }

    func add(_ ask: @escaping () async throws -> NodeAddAnswer) async {
        guard !running else { return }
        turn += 1
        let mine = turn
        phase = .asking
        let tapped = now()
        var end = tapped.addingTimeInterval(Self.longest)
        while mine == turn {
            do {
                switch try await ask() {
                case .bound:
                    guard mine == turn else { return }
                    phase = .added
                    return onAdded()
                case .pending(let expires):
                    guard mine == turn else { return }
                    if let expires { end = min(end, expires) }
                    phase = .waiting(expires)
                }
            } catch {
                guard mine == turn else { return }
                let failure = error as? BrokerError ?? .uncertain
                guard Self.transient(failure) else {
                    phase = .stopped(failure.sentence)
                    return
                }
            }
            let left = end.timeIntervalSince(now())
            if left > 0 { await pause(min(Self.every, left)) }
            guard mine == turn else { return }
            if now() >= end {
                phase = .stopped(Self.lateSentence)
                return
            }
        }
    }
}
