import CryptoKit
import Foundation
import LocalAuthentication
import Security

enum VaultError: Error {
    case keychain(OSStatus)
    case accessControl
    case noBiometrics
}

struct KeychainItem: Sendable {
    let account: String
    let groupField: String
    let afterFirstUnlock: Bool

    var accessible: CFString {
        afterFirstUnlock ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    }

    static let read = KeychainItem(account: "read", groupField: "SharedKeychainGroup", afterFirstUnlock: true)
    static let enrollment = KeychainItem(account: "enrollment", groupField: "SharedKeychainGroup", afterFirstUnlock: true)

    private func query() throws -> [String: Any] {
        guard let group = Bundle.main.object(forInfoDictionaryKey: groupField) as? String else { throw VaultError.accessControl }
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "codes.vick.broker.device",
                kSecAttrAccount as String: account,
                kSecAttrAccessGroup as String: group,
                kSecAttrSynchronizable as String: false,
                kSecUseDataProtectionKeychain as String: true]
    }

    func add(_ data: Data) throws {
        var item = try query()
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = accessible
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    func get() throws -> Data? {
        var q = try query()
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw VaultError.keychain(status) }
        return data
    }

    func require() throws -> Data {
        guard let data = try get() else { throw VaultError.keychain(errSecItemNotFound) }
        return data
    }

    func delete() throws {
        let status = SecItemDelete(try query() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.keychain(status) }
    }
}

enum SharedVault {
    static func enrollment() throws -> Enrollment? {
        guard let data = try KeychainItem.enrollment.get() else { return nil }
        return try JSONDecoder().decode(Enrollment.self, from: data)
    }

    static func readSigner() throws -> any DeviceSigner { try StoredSigner.load(.read, prompt: nil) }
}

enum StoredSigner {
    #if targetEnvironment(simulator)
    static func load(_ item: KeychainItem, prompt: String?) throws -> any DeviceSigner {
        SoftwareSigner(inner: try P256.Signing.PrivateKey(rawRepresentation: try item.require()))
    }
    #else
    static func load(_ item: KeychainItem, prompt: String?) throws -> any DeviceSigner {
        let blob = try item.require()
        let stored = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob)
        return EnclaveSigner(publicKey: stored.publicKey.x963Representation, blob: blob, prompt: prompt)
    }
    #endif
}

#if targetEnvironment(simulator)
struct SoftwareSigner: DeviceSigner {
    let inner: P256.Signing.PrivateKey
    var publicKey: Data { inner.publicKey.x963Representation }
    func sign(_ message: Data) async throws -> Data { try inner.signature(for: message).derRepresentation }
}
#else
struct EnclaveSigner: DeviceSigner {
    let publicKey: Data
    let blob: Data
    let prompt: String?

    func sign(_ message: Data) async throws -> Data {
        try await Task.detached {
            let context = LAContext()
            if let prompt { context.localizedReason = prompt } else { context.interactionNotAllowed = true }
            let stored = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
            return try stored.signature(for: message).derRepresentation
        }.value
    }
}
#endif

enum Endpoint {
    static func baseURL(_ host: String) -> URL? {
        #if targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["BROKER_PREVIEW_URL"].flatMap(URL.init(string:))
        #else
        URL(string: "https://\(host)")
        #endif
    }

    static func client(transport: any Transport) throws -> DeviceClient? {
        guard let enrollment = try SharedVault.enrollment(), let url = baseURL(enrollment.host) else { return nil }
        return DeviceClient(enrollment: enrollment, transport: transport, baseURL: url)
    }
}
