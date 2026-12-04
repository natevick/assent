import Foundation
import Network

protocol DeviceSigner: Sendable {
    var publicKey: Data { get }
    func sign(_ message: Data) async throws -> Data
}

protocol Transport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct DeviceSigners: Sendable {
    let read: any DeviceSigner
    let quick: any DeviceSigner
    let full: any DeviceSigner

    var publicKeys: PublicKeys {
        PublicKeys(read: read.publicKey.base64URL, quick: quick.publicKey.base64URL, full: full.publicKey.base64URL)
    }
}

enum EnrollError: Error, Equatable, Sendable {
    case codeRefused
    case nodeRefused
    case keysRefused
    case conflict(String)
    case tooManyAttempts
    case notAvailable
    case notSent
    case uncertain
    case server(Int)
}

struct Enrollment: Codable, Equatable, Sendable {
    let host: String
    let deviceID: String
    let label: String
}

private struct EnrollBody: Encodable {
    let code: String
    let label: String
    let keys: PublicKeys
    let proofs: PublicKeys
}

struct Enroller: Sendable {
    let transport: any Transport
    var baseURL: @Sendable (BrokerHost) -> URL = { URL(string: $0.origin)! }

    func enroll(host: BrokerHost, code: EnrollCode, label: String, signers: DeviceSigners) async throws -> Enrollment {
        let keys = signers.publicKeys
        let message = Message.enroll(origin: host.origin, code: code, keys: keys)
        let proofs = PublicKeys(read: try await signers.read.sign(message).base64URL,
                                quick: try await signers.quick.sign(message).base64URL,
                                full: try await signers.full.sign(message).base64URL)
        var request = URLRequest(url: baseURL(host).appending(path: "api/device/enroll"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(EnrollBody(code: code.value, label: label, keys: keys, proofs: proofs))

        let data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as URLError where SendFailure.neverSent.contains(error.code) {
            throw EnrollError.notSent
        } catch {
            throw EnrollError.uncertain
        }
        return Enrollment(host: host.name, deviceID: try Self.deviceID(data, response.statusCode), label: label)
    }

    private struct Reply: Decodable {
        var id: String?
        var error: String?
    }

    private static func deviceID(_ data: Data, _ status: Int) throws -> String {
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        switch status {
        case 200:
            guard let id = reply?.id, id.wholeMatch(of: /[A-Za-z0-9_-]{1,64}/) != nil else { throw EnrollError.uncertain }
            return id
        case 400: throw EnrollError.keysRefused
        case 403: throw reply?.error == nil ? EnrollError.nodeRefused : EnrollError.codeRefused
        case 404, 405: throw EnrollError.notAvailable
        case 409: throw EnrollError.conflict(reply?.error ?? "")
        case 429: throw EnrollError.tooManyAttempts
        default: throw EnrollError.server(status)
        }
    }
}

protocol StreamTransport: Transport {
    func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>)
}

final class HTTPTransport: NSObject, StreamTransport, URLSessionTaskDelegate {
    private let session: URLSession

    override convenience init() {
        self.init(proxies: [])
    }

    init(proxies: [ProxyConfiguration]) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        if !proxies.isEmpty { config.proxyConfigurations = proxies }
        session = URLSession(configuration: config)
        super.init()
    }

    var configuration: URLSessionConfiguration { session.configuration }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let stream = AsyncThrowingStream<String, any Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (http, stream)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
