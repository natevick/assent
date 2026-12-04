import CryptoKit
import Foundation

struct PublicKeys: Codable, Equatable, Sendable {
    var read: String
    var quick: String
    var full: String
}

enum Message {
    static func enroll(origin: String, code: EnrollCode, keys: PublicKeys) -> Data {
        joined(["broker-device enroll v1", origin, code.value, keys.read, keys.quick, keys.full])
    }

    static func request(origin: String, device: String, method: String, target: String,
                        timeMs: Int64, nonce: String, body: Data) -> Data {
        joined(["broker-device v1", origin, device, method, target, String(timeMs), nonce, sha256Hex(body)])
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func joined(_ parts: [String]) -> Data { Data(parts.joined(separator: "\n").utf8) }
}

extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
