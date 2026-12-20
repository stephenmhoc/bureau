import BureauWire
import BureauCore
import BureauEngine
import Foundation
import Logging

/// Handles requests once they're out of the envelope. Everything here is sealed on the way back, errors included.
public struct InnerRouter: Sendable {
    let store: ServerStore
    let devices: DeviceRegistry
    let notifier: SeqNotifier
    let replay: ReplayGuard
    let waitTimeout: Duration
    let logger: Logger

    public init(store: ServerStore, devices: DeviceRegistry, notifier: SeqNotifier, replay: ReplayGuard,
                waitTimeout: Duration, logger: Logger) {
        self.store = store
        self.devices = devices
        self.notifier = notifier
        self.replay = replay
        self.waitTimeout = waitTimeout
        self.logger = logger
    }

    public func handle(_ request: BinaryHTTP.Request) async -> BinaryHTTP.Response {
        let started = ContinuousClock.now
        let response = await route(request)
        // Route and status only: never bodies, tokens or record contents.
        logger.debug("sealed request", metadata: [
            "route": "\(request.path)", "status": "\(response.status)", "elapsed": "\(ContinuousClock.now - started)",
        ])
        return response
    }

    func route(_ request: BinaryHTTP.Request) async -> BinaryHTTP.Response {
        // Auth first, so nobody without a token can fill the replay cache.
        guard let auth = request.header(Wire.Header.authorization), auth.hasPrefix("Bearer "),
              let principal = devices.principal(forToken: String(auth.dropFirst("Bearer ".count)))
        else { return Self.error(401, "unauthorized") }

        guard let timeText = request.header(Wire.Header.time), let ms = Int64(timeText),
              let requestID = request.header(Wire.Header.requestID), UUID(uuidString: requestID) != nil
        else { return Self.error(400, "missing replay headers") }
        switch await replay.check(id: requestID, time: Date(timeIntervalSince1970: Double(ms) / 1000)) {
        case .ok: break
        case .stale: return Self.error(400, "clock skew")
        case .replayed: return Self.error(409, "replayed")
        }
        if let v = request.header(Wire.Header.protocolVersion), let n = Int(v), n < ProtocolVersion.minimumSupported {
            return Self.error(426, "update Bureau")
        }

        guard request.method == "POST" else { return Self.error(405, "method not allowed") }
        do {
            switch request.path {
            case Wire.Route.push:
                let body = try JSONDecoder().decode(PushRequest.self, from: request.body)
                let store = self.store
                let (results, seq) = try await blocking {
                    let results = try store.push(body.ops, as: principal)
                    return (results, try store.currentSeq())
                }
                await notifier.advance(to: seq)
                return try Self.json(PushResponse(results: results))
            case Wire.Route.pull:
                let body = try JSONDecoder().decode(PullRequest.self, from: request.body)
                let store = self.store
                return try Self.json(try await blocking { try store.pull(body, as: principal) })
            case Wire.Route.wait:
                let body = try JSONDecoder().decode(WaitRequest.self, from: request.body)
                if let seq = await notifier.wait(after: body.since, timeout: waitTimeout) {
                    return try Self.json(WaitResponse(changed: true, seq: seq))
                }
                return try Self.json(WaitResponse(changed: false, seq: await notifier.seq))
            default:
                return Self.error(404, "not found")
            }
        } catch PullError.revoked {
            return Self.error(403, "revoked")
        } catch PullError.agentPaused {
            return Self.error(423, "paused")
        } catch is DecodingError {
            return Self.error(400, "bad request body")
        } catch {
            logger.error("sealed request failed", metadata: ["route": "\(request.path)", "error": "\(type(of: error))"])
            return Self.error(500, "internal error")
        }
    }

    static func json(_ value: some Encodable) throws -> BinaryHTTP.Response {
        BinaryHTTP.Response(status: 200, headers: [("content-type", "application/json")], body: try JSONEncoder().encode(value))
    }

    static func error(_ status: Int, _ message: String) -> BinaryHTTP.Response {
        BinaryHTTP.Response(status: status, headers: [("content-type", "application/json")],
                            body: (try? JSONEncoder().encode(WireError(error: message))) ?? Data())
    }
}

/// Runs blocking SQLite work off Swift's cooperative pool.
func blocking<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(with: Result { try body() }) }
    }
}
