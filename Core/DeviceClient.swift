import Foundation

enum Decision: String, Sendable {
    case approve, deny
}

enum BrokerError: Error, Equatable, Sendable {
    case signing
    case notSent
    case uncertain
    case clockOff
    case deviceRefused
    case notAllowed
    case changed
    case stale
    case gone
    case missing
    case brokerDown
    case locked
    case refused(String)
    case server(Int)
    case unreadable
    case unknownNode
}

enum SendFailure {
    static let neverSent: Set<URLError.Code> = [
        .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet, .dataNotAllowed,
        .internationalRoamingOff, .callIsActive, .secureConnectionFailed, .serverCertificateUntrusted,
        .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
        .appTransportSecurityRequiresSecureConnection,
    ]
    static let neverLeft: Set<URLError.Code> = [
        .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .serverCertificateUntrusted,
        .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
    ]
}

enum KeyKind: Sendable {
    case read, quick, full

    var mayResend: Bool { self != .full }
}

extension BrokerError {
    var sentence: String {
        switch self {
        case .signing: "Face ID did not finish, so nothing was sent. If Face ID was changed on this device, enroll again."
        case .notSent: "Not sent. Check Tailscale."
        case .uncertain: "Not confirmed. Check whether it is still pending before trying again."
        case .clockOff: "This device's clock is off, or the broker just restarted. Nothing was decided. Try again in a moment."
        case .deviceRefused: "The broker refused this device. Try again; if it repeats, the device may be revoked."
        case .notAllowed: "The broker does not allow this from this device."
        case .changed: "Not sent. The broker just reconnected and cannot tell whether this is still waiting."
        case .stale: "This changed. Nothing was decided. Go back and open it again."
        case .gone: "No longer waiting. Nothing was decided here."
        case .refused(let why): why.isEmpty ? "The broker refused." : "The broker refused: \(why)"
        case .missing: "No longer pending."
        case .brokerDown: "The broker is down. Nothing was decided."
        case .locked: "That did not work."
        case .server(let status): "The broker failed (HTTP \(status)). Check whether it is still pending."
        case .unreadable: "The broker's reply could not be read. The app may need an update."
        case .unknownNode: "The broker does not know this connection yet. Open the app to add it."
        }
    }

    var loadSentence: String {
        switch self {
        case .uncertain, .server, .brokerDown: "The broker did not answer."
        default: sentence
        }
    }

    var dismissSentence: String {
        switch self {
        case .changed, .stale, .gone: "That alert is no longer listed."
        default: sentence
        }
    }
}

struct DeviceClient: Sendable {
    let enrollment: Enrollment
    let transport: any Transport
    let baseURL: URL
    var now: @Sendable () -> Date = { Date() }
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    static let clockPause = Duration.seconds(3)
    static let receiptClockPause = Duration.seconds(1)
    static let receiptBudget: TimeInterval = 8
    static let decideBudget: TimeInterval = 20
    static let startTimeout: TimeInterval = 200
    static let showTimeout: TimeInterval = 90

    private var origin: String { "https://\(enrollment.host)" }

    func unlock(with full: any DeviceSigner) async throws -> String {
        let data = try await send("POST", "/api/device/unlock", body: Data(), signer: full)
        guard let token = Self.token(data) else { throw BrokerError.unreadable }
        return token
    }

    func signUnlock(with full: any DeviceSigner) async throws -> SignedUnlock {
        let (request, signedAt) = try await make("POST", "/api/device/unlock", body: Data(), signer: full, timeout: 15)
        return SignedUnlock(request: request, signedAt: signedAt)
    }

    static func token(_ data: Data) -> String? {
        struct Reply: Decodable { var session: String }
        guard let token = try? JSONDecoder().decode(Reply.self, from: data).session,
              token.wholeMatch(of: /[A-Za-z0-9_=-]{16,256}/) != nil else { return nil }
        return token
    }

    func decide(id: Int, fingerprint: String, _ decision: Decision, with signer: any DeviceSigner, key: KeyKind = .full) async throws {
        struct Body: Encodable {
            let id: Int
            let fingerprint: String
            let decision: String
        }
        struct Reply: Decodable { var ok: Bool }
        let body = try JSONEncoder().encode(Body(id: id, fingerprint: fingerprint, decision: decision.rawValue))
        let data = try await send("POST", "/api/device/decide", body: body, signer: signer, resend: key.mayResend ? Self.clockPause : nil,
                                  until: key.mayResend ? ContinuousClock.now + .seconds(Self.decideBudget) : nil)
        guard (try? JSONDecoder().decode(Reply.self, from: data).ok) == true else { throw BrokerError.uncertain }
    }

    func startSession(_ request: SessionRequest, with full: any DeviceSigner,
                      signed: @escaping @Sendable () async -> Void = {}) async -> StartOutcome {
        do {
            let body = try JSONEncoder().encode(request)
            let (data, response) = try await attempt("POST", "/api/device/session/new", body: body, signer: full,
                                                     timeout: Self.startTimeout, signed: signed, neverSent: SendFailure.neverLeft)
            return StartOutcome.of(status: response.statusCode, data)
        } catch {
            return StartOutcome.of(error)
        }
    }

    func showSession(_ session: String, with full: any DeviceSigner,
                     signed: @escaping @Sendable () async -> Void = {}) async -> ShowAnswer {
        do {
            let body = try JSONEncoder().encode(["session": session])
            let (data, response) = try await attempt("POST", "/api/device/session/show", body: body, signer: full,
                                                     timeout: Self.showTimeout, signed: signed, neverSent: SendFailure.neverLeft)
            return ShowAnswer.of(status: response.statusCode, data)
        } catch {
            return ShowAnswer.of(error)
        }
    }

    func sessionOptions(session: String) async throws -> SessionOptions {
        let data = try await call("GET", "/api/sessions", session: session)
        guard let options = try? JSONDecoder().decode(SessionOptions.self, from: data) else { throw BrokerError.unreadable }
        return options
    }

    func addNode(with quick: any DeviceSigner) async throws -> NodeAddAnswer {
        let (data, response) = try await attempt("POST", "/api/device/node", body: Data(), signer: quick, timeout: 15)
        switch response.statusCode {
        case 200: return .bound
        case 202: return .pending(NodeAddAnswer.expires(data))
        case 401: throw refusal(data, response)
        default:
            _ = try Self.accept(data, response)
            throw BrokerError.server(response.statusCode)
        }
    }

    func setPush(token: String, env: String, with signer: any DeviceSigner) async throws {
        struct Body: Encodable {
            let token: String
            let env: String
        }
        _ = try await send("POST", "/api/device/push", body: try JSONEncoder().encode(Body(token: token, env: env)), signer: signer)
    }

    func get(_ target: String, signer: any DeviceSigner, timeout: TimeInterval, resend: Bool = true,
             until: ContinuousClock.Instant? = nil) async throws -> Data {
        try await send("GET", target, body: Data(), signer: signer, timeout: timeout, resend: resend ? Self.clockPause : nil, until: until)
    }

    func receipt(_ event: PushEvent, with read: any DeviceSigner) async throws {
        struct Body: Encodable {
            let t: String
            let id: String
        }
        guard event.kind != .approval, event.opens != nil else { return }
        let body = try JSONEncoder().encode(Body(t: event.kind.rawValue, id: event.id))
        let until = ContinuousClock.now + .seconds(Self.receiptBudget)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = try await send("POST", "/api/device/receipt", body: body, signer: read, timeout: Self.receiptBudget,
                                   resend: Self.receiptClockPause, until: until)
            }
            group.addTask {
                try await Task.sleep(until: until, clock: .continuous)
                throw BrokerError.uncertain
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    func bearer(_ method: String, _ path: String, session: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: String(path.dropFirst())))
        request.httpMethod = method
        request.setValue("Bearer \(session)", forHTTPHeaderField: "Authorization")
        return request
    }

    func alerts(session: String) async throws -> [BrokerAlert] {
        struct Reply: Decodable { var alerts: [BrokerAlert] }
        let data = try await call("GET", "/api/alerts", session: session)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw BrokerError.unreadable }
        return reply.alerts
    }

    func state(session: String) async throws -> BrokerState {
        let data = try await call("GET", "/api/state", session: session)
        guard let state = try? JSONDecoder().decode(BrokerState.self, from: data) else { throw BrokerError.unreadable }
        return state
    }

    func dismissAlert(_ id: String, session: String) async throws {
        _ = try await call("POST", "/api/alerts/dismiss", json: try JSONEncoder().encode(["id": id]), session: session)
    }

    func setMode(_ mode: String, duration: BypassDuration? = nil, confirm: Bool, session: String) async throws {
        struct Body: Encodable {
            let mode: String
            let duration: String?
            let confirm: Bool
        }
        let body = try JSONEncoder().encode(Body(mode: mode, duration: duration?.rawValue, confirm: confirm))
        _ = try await call("POST", "/api/mode", json: body, session: session)
    }

    func about(session: String) async throws -> About {
        let data = try await call("GET", "/api/about", session: session)
        guard let about = try? JSONDecoder().decode(About.self, from: data) else { throw BrokerError.unreadable }
        return about
    }

    private func call(_ method: String, _ path: String, json: Data? = nil, session: String) async throws -> Data {
        var request = bearer(method, path, session: session)
        request.timeoutInterval = 15
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = json
        }
        let (data, response) = try await exchange(request)
        switch response.statusCode {
        case 401: throw BrokerError.locked
        case 422:
            struct Reply: Decodable { var error: String }
            throw BrokerError.refused((try? JSONDecoder().decode(Reply.self, from: data))?.error ?? "")
        default: return try Self.accept(data, response)
        }
    }

    private func exchange(_ request: URLRequest, neverSent: Set<URLError.Code> = SendFailure.neverSent) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request)
        } catch let error as URLError where neverSent.contains(error.code) {
            throw BrokerError.notSent
        } catch {
            throw BrokerError.uncertain
        }
    }

    static func code(_ data: Data) -> String? {
        struct Reply: Decodable { var code: String? }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.code
    }

    private static func accept(_ data: Data, _ response: HTTPURLResponse) throws -> Data {
        switch response.statusCode {
        case 200: return data
        case 403: throw BrokerError.notAllowed
        case 404: throw BrokerError.missing
        case 409:
            switch code(data) {
            case "stale": throw BrokerError.stale
            case "gone": throw BrokerError.gone
            default: throw BrokerError.changed
            }
        case 503: throw BrokerError.brokerDown
        default: throw BrokerError.server(response.statusCode)
        }
    }

    private func send(_ method: String, _ target: String, body: Data, signer: any DeviceSigner, timeout: TimeInterval = 15,
                      resend: Duration? = nil, until: ContinuousClock.Instant? = nil) async throws -> Data {
        let (data, response) = try await attempt(method, target, body: body, signer: signer, timeout: timeout)
        guard response.statusCode == 401 else { return try Self.accept(data, response) }
        guard Self.code(data) == "clock" else { throw refusal(data, response) }
        guard let resend else { throw BrokerError.clockOff }
        var left = timeout
        if let until {
            let after = (ContinuousClock.now + resend).duration(to: until).components
            left = min(left, Double(after.seconds) + Double(after.attoseconds) / 1e18)
            guard left > 1 else { throw BrokerError.clockOff }
        }
        do { try await pause(resend) } catch { throw BrokerError.clockOff }
        let (again, second) = try await attempt(method, target, body: body, signer: signer, timeout: left)
        if second.statusCode == 401 { throw refusal(again, second) }
        return try Self.accept(again, second)
    }

    private func refusal(_ data: Data, _ response: HTTPURLResponse) -> BrokerError {
        switch Self.code(data) {
        case "clock": .clockOff
        case "unknown_node": .unknownNode
        case nil: Self.clockOff(response, now()) ? .clockOff : .deviceRefused
        default: .deviceRefused
        }
    }

    private func attempt(_ method: String, _ target: String, body: Data, signer: any DeviceSigner,
                         timeout: TimeInterval, signed: (@Sendable () async -> Void)? = nil,
                         neverSent: Set<URLError.Code> = SendFailure.neverSent) async throws -> (Data, HTTPURLResponse) {
        let (request, _) = try await make(method, target, body: body, signer: signer, timeout: timeout, signed: signed)
        return try await exchange(request, neverSent: neverSent)
    }

    private func make(_ method: String, _ target: String, body: Data, signer: any DeviceSigner,
                      timeout: TimeInterval, signed: (@Sendable () async -> Void)? = nil) async throws -> (URLRequest, Date) {
        var nonceBytes = SystemRandomNumberGenerator()
        let nonce = withUnsafeBytes(of: (nonceBytes.next(), nonceBytes.next(), nonceBytes.next())) { Data($0).base64URL }
        let signedAt = now()
        let time = Int64(signedAt.timeIntervalSince1970 * 1000)
        let message = Message.request(origin: origin, device: enrollment.deviceID, method: method, target: target,
                                      timeMs: time, nonce: nonce, body: body)
        let signature: Data
        do { signature = try await signer.sign(message) } catch { throw BrokerError.signing }
        await signed?()

        guard let url = URL(string: target, relativeTo: baseURL)?.absoluteURL else { throw BrokerError.notSent }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(enrollment.deviceID, forHTTPHeaderField: "X-Broker-Device")
        request.setValue(String(time), forHTTPHeaderField: "X-Broker-Time")
        request.setValue(nonce, forHTTPHeaderField: "X-Broker-Nonce")
        request.setValue(signature.base64URL, forHTTPHeaderField: "X-Broker-Signature")
        if method == "POST" { request.httpBody = body }
        return (request, signedAt)
    }

    static func clockOff(_ response: HTTPURLResponse, _ now: Date) -> Bool {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let header = response.value(forHTTPHeaderField: "Date"), let server = format.date(from: header) else { return false }
        return abs(server.timeIntervalSince(now)) > 115
    }
}
