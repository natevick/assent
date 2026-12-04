import CryptoKit
import Foundation
import LocalAuthentication
import Observation

@MainActor @Observable final class EnrollModel {
    enum State: Equatable {
        case loading
        case unreadable
        case notEnrolled
        case enrolled(Enrollment)
    }

    var host = ""
    var code = ""
    var label = ""
    private(set) var state = State.loading
    private(set) var busy = false
    private(set) var problem: String?

    var needsTailnet: Bool { AppTailnet.keeper.builtIn && !AppTailnet.keeper.state.isRunning }

    var ready: Bool {
        !busy && !needsTailnet && BrokerHost(host) != nil && EnrollCode(code) != nil && !trimmedLabel.isEmpty && trimmedLabel.count <= 64
    }

    private var trimmedLabel: String { label.trimmingCharacters(in: .whitespacesAndNewlines) }

    func load() {
        do {
            state = try SharedVault.enrollment().map(State.enrolled) ?? .notEnrolled
        } catch {
            state = .unreadable
        }
    }

    func enroll() async {
        guard ready, let host = BrokerHost(host), let code = EnrollCode(code), let enroller = Self.enroller(host) else {
            problem = "Enrollment is not available here."
            return
        }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            let signers = try Vault.createKeys()
            let done = try await enroller.enroll(host: host, code: code, label: trimmedLabel, signers: signers)
            try save(done)
            self.code = ""
            state = .enrolled(done)
        } catch {
            try? Vault.wipe()
            problem = Self.explain(error)
        }
    }

    func forget() {
        do {
            try Vault.wipe()
            problem = nil
            state = .notEnrolled
        } catch {
            problem = "Could not remove the keys from this device."
        }
    }

    private struct SaveFailed: Error { let id: String }

    private func save(_ done: Enrollment) throws {
        do { try Vault.save(done) } catch { throw SaveFailed(id: done.deviceID) }
    }

    private static func enroller(_ host: BrokerHost) -> Enroller? {
        guard let url = Endpoint.baseURL(host.name) else { return nil }
        return Enroller(transport: AppTailnet.gate, baseURL: { _ in url })
    }

    private static func explain(_ error: any Error) -> String {
        switch error {
        case EnrollError.codeRefused: "That code is wrong, expired or already used. Get a new one at the box."
        case EnrollError.nodeRefused: "The broker refused this device's Tailscale node."
        case EnrollError.keysRefused: "The broker refused the keys. Check the host. The code was not used."
        case EnrollError.conflict(let why): why.isEmpty ? "The broker refused the enrollment." : why
        case EnrollError.tooManyAttempts: "Too many failed attempts. Wait, then try again."
        case EnrollError.notAvailable: "That host does not offer enrollment. Check the host and that the broker is up to date."
        case EnrollError.notSent: "Not sent. Check Tailscale and the host."
        case EnrollError.uncertain: "The result is unknown. Run broker-web devices list, revoke any stray entry, and use a new code."
        case EnrollError.server(let status): "The broker failed (HTTP \(status)). Get a new code and try again."
        case let failed as SaveFailed: "Enrolled, but this device could not save it. Run broker-web devices revoke \(failed.id) and try again."
        case VaultError.noBiometrics: "Set up Face ID or Touch ID first. Nothing was sent."
        case is VaultError, is LAError, is CryptoKitError: "The keys could not be created or used. Nothing was sent."
        default: "Enrollment stopped before anything was sent."
        }
    }
}
