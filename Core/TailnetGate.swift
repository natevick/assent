import Foundation
import Network

struct TailnetRoute: Sendable {
    let state: TailnetState
    let proxied: (any StreamTransport)?
}

final class TailnetGate: StreamTransport, @unchecked Sendable {
    private let settings: TailnetSettings
    private let system: any StreamTransport
    private let route: @Sendable () async -> TailnetRoute
    private let proxyFailed: @Sendable (URLError.Code) async -> Void

    static let restartCodes: Set<Int> = [-1000, -1004]

    init(settings: TailnetSettings, system: any StreamTransport = HTTPTransport(),
         route: @escaping @Sendable () async -> TailnetRoute,
         proxyFailed: @escaping @Sendable (URLError.Code) async -> Void = { _ in }) {
        self.settings = settings
        self.system = system
        self.route = route
        self.proxyFailed = proxyFailed
    }

    var builtIn: Bool { settings.builtIn }

    private func pick() async throws -> (any StreamTransport, Bool) {
        guard settings.builtIn else { return (system, false) }
        let now = await route()
        guard now.state.isRunning, let proxied = now.proxied else { throw URLError(.cannotConnectToHost) }
        return (proxied, true)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (transport, proxied) = try await pick()
        do {
            return try await transport.send(request)
        } catch let error as URLError {
            if proxied { await proxyFailed(error.code) }
            throw error
        }
    }

    func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, any Error>) {
        let (transport, proxied) = try await pick()
        do {
            return try await transport.lines(request)
        } catch let error as URLError {
            if proxied { await proxyFailed(error.code) }
            throw error
        }
    }
}
