@_exported import BureauWire
import BureauCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Talks to a Bureau server through the sealed endpoint. The server's key config is pinned by the caller and never
/// fetched here, so a man in the middle can't swap it.
public struct SealedClient: Sendable {
    public enum Failure: Error, Equatable {
        /// The outer HTTP exchange failed (not 200, or wrong content type). The inner response was never seen.
        case transport(status: Int)
        /// The server answered inside the envelope with a non-success status.
        case server(status: Int, error: String?)
        case badResponse
        /// The server is limiting this device or address (429, outside or inside the envelope). Wait at least
        /// `retryAfter` seconds, when given, before trying again.
        case rateLimited(retryAfter: Int?)
    }

    public let baseURL: URL
    public let keyConfig: Envelope.KeyConfig
    /// The device token or agent key. Empty for the two routes that take none (registering a new device).
    public let token: String
    /// An agent's session id, sent as `bureau-session`. Devices leave it nil.
    public var agentSession: String?
    let session: URLSession

    public init(baseURL: URL, keyConfig: Envelope.KeyConfig, token: String = "", agentSession: String? = nil,
                session: URLSession = .shared) {
        self.baseURL = baseURL
        self.keyConfig = keyConfig
        self.token = token
        self.agentSession = agentSession
        self.session = session
    }

    // MARK: Sync

    public func push(_ request: PushRequest) async throws -> PushResponse {
        try await call(Wire.Route.push, request)
    }

    public func pull(_ request: PullRequest) async throws -> PullResponse {
        try await call(Wire.Route.pull, request)
    }

    public func wait(since: Int64) async throws -> WaitResponse {
        try await call(Wire.Route.wait, WaitRequest(since: since), timeout: 120)
    }

    /// One record's history, newest change first. A record the server doesn't have, or that this device can't see,
    /// answers 404 with `HistoryRequest.noRecord`.
    public func history(_ request: HistoryRequest) async throws -> HistoryResponse {
        try await call(Wire.Route.history, request, timeout: 20)
    }

    /// A note's revisions, newest first. 404 as for `history`.
    public func revisions(_ request: RevisionsRequest) async throws -> RevisionsResponse {
        try await call(Wire.Route.revisions, request, timeout: 20)
    }

    public func revision(_ request: RevisionRequest) async throws -> RevisionResponse {
        try await call(Wire.Route.revision, request, timeout: 20)
    }

    /// For an agent's key: its name, permissions and scope.
    public func agentSelf() async throws -> AgentSelf {
        try await call(Wire.Route.agentSelf, [String: String](), timeout: 20)
    }

    // MARK: Sealed exchange

    func call<In: Encodable, Out: Decodable>(_ path: String, _ body: In, timeout: TimeInterval = 60) async throws -> Out {
        let response = try await send(BinaryHTTP.Request(
            method: "POST", authority: Wire.innerAuthority, path: path,
            headers: [("content-type", "application/json")], body: try JSONEncoder().encode(body)), timeout: timeout)
        if response.status == 429 {
            throw Failure.rateLimited(retryAfter: response.header(Wire.Header.retryAfter).flatMap { Int($0) })
        }
        guard (200...299).contains(response.status) else {
            throw Failure.server(status: response.status, error: try? JSONDecoder().decode(WireError.self, from: response.body).error)
        }
        do { return try JSONDecoder().decode(Out.self, from: response.body) } catch { throw Failure.badResponse }
    }

    /// Seals one inner request, adding auth and the replay headers, and opens the reply.
    public func send(_ inner: BinaryHTTP.Request, timeout: TimeInterval = 60) async throws -> BinaryHTTP.Response {
        var inner = inner
        if !token.isEmpty { inner.headers.append((Wire.Header.authorization, "Bearer \(token)")) }
        if let agentSession { inner.headers.append((Wire.Header.session, agentSession)) }
        inner.headers += [
            (Wire.Header.time, String(Int64(Date().timeIntervalSince1970 * 1000))),
            (Wire.Header.requestID, UUID().uuidString),
            (Wire.Header.protocolVersion, String(ProtocolVersion.current)),
        ]
        let sealed = try Envelope.seal(BinaryHTTP.encode(inner), to: keyConfig)
        let data = try await post(sealed.body, timeout: timeout)
        return try BinaryHTTP.decodeResponse(try sealed.openResponse(data))
    }

    /// Sends already-sealed bytes to `/x` and returns the raw sealed reply. Exposed for tests.
    public func post(_ sealedBody: Data, timeout: TimeInterval = 60) async throws -> Data {
        var req = URLRequest(url: baseURL.appending(path: String(Wire.Outer.sealed.dropFirst())))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue(Wire.Outer.requestType, forHTTPHeaderField: "Content-Type")
        req.httpBody = sealedBody
        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        if let http, http.statusCode == 429 {
            throw Failure.rateLimited(retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) })
        }
        guard let http, http.statusCode == 200,
              http.value(forHTTPHeaderField: "Content-Type")?.hasPrefix(Wire.Outer.responseType) == true
        else { throw Failure.transport(status: http?.statusCode ?? 0) }
        return data
    }
}
