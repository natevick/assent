import CryptoKit
import Foundation
import LocalAuthentication
import Security

extension KeychainItem {
    static let quick = KeychainItem(account: "quick", groupField: "AppKeychainGroup", afterFirstUnlock: false)
    static let full = KeychainItem(account: "full", groupField: "AppKeychainGroup", afterFirstUnlock: false)
}

enum Vault {
    static func createKeys() throws -> DeviceSigners {
        try wipe()
        do {
            return DeviceSigners(read: try make(.read, .privateKeyUsage),
                                 quick: try make(.quick, .privateKeyUsage),
                                 full: try make(.full, [.privateKeyUsage, .biometryCurrentSet], prompt: "Enroll this device"))
        } catch {
            try? wipe()
            throw error
        }
    }

    static func save(_ enrollment: Enrollment) throws {
        try KeychainItem.enrollment.add(try JSONEncoder().encode(enrollment))
    }

    static func quickSigner() throws -> any DeviceSigner { try StoredSigner.load(.quick, prompt: nil) }

    static func fullSigner(prompt: String) throws -> any DeviceSigner { try StoredSigner.load(.full, prompt: prompt) }

    static func wipe() throws {
        for item in [KeychainItem.read, .quick, .full, .enrollment] { try item.delete() }
    }

    #if targetEnvironment(simulator)
    private static func make(_ item: KeychainItem, _ flags: SecAccessControlCreateFlags, prompt: String? = nil) throws -> any DeviceSigner {
        let made = P256.Signing.PrivateKey()
        try item.add(made.rawRepresentation)
        return SoftwareSigner(inner: made)
    }
    #else
    private static func make(_ item: KeychainItem, _ flags: SecAccessControlCreateFlags, prompt: String? = nil) throws -> any DeviceSigner {
        if prompt != nil, !LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) {
            throw VaultError.noBiometrics
        }
        guard let access = SecAccessControlCreateWithFlags(nil, item.accessible, flags, nil) else { throw VaultError.accessControl }
        let made = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        try item.add(made.dataRepresentation)
        return EnclaveSigner(publicKey: made.publicKey.x963Representation, blob: made.dataRepresentation, prompt: prompt)
    }
    #endif
}
