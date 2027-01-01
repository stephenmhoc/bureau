import BureauAgent
import BureauClient
import BureauCore
import BureauEngine
import BureauWire
import Foundation
import Hummingbird
import HummingbirdCore
import HTTPTypes
import Logging
import NIOCore
import ServiceLifecycle
import Synchronization

/// The address for agents on the web, which can call an MCP server over HTTPS and nothing else: `POST /mcp`, and signing in for it (`AgentOAuth`). It isn't
/// sealed, so it has a port of its own, and only agents I've said may use it
/// (`remote`) are let in. Off unless there's a port, and until I turn it on in Settings (`AuthStore.webIsOn`). See "Plain `/mcp`" in docs/ARCHITECTURE.md.
public struct WebAgentsConfig: Sendable {
    public var port: Int
    /// Where agents reach it, for Settings to show.
    public var url: URL?
    /// Another that leads here too, for agents that were set up with it.
    public var alsoAt: URL?
    /// How long an agent may take to send its request.
    public var bodyTimeout = Duration.seconds(20)
    /// Keys nobody has, looked up in the database: for everyone together, since they may all come through one proxy.
    public var unknownKeys = RateLimiter.Rule(capacity: 20, perSecond: 2)
    /// For signing in, by address: requests, and codes tried. A code has 60 bits and lives ten minutes.
    public var signInRequests = RateLimiter.Rule(capacity: 60, perSecond: 1), signInTries = RateLimiter.Rule(capacity: 10, perSecond: 1.0 / 30)
    /// Once those run out, how many seconds apart the real keys are read again, for one just made.
    var keysReadAgain = 5.0
    /// Requests read or answered at once, for all agents together, and the bytes of theirs held meanwhile: read into values,
    /// they can take thirty times the room.
    public var open = 12, heldBytes = 2 << 20
    public var limits = MCPHTTPAgents.Limits()

    public init(port: Int, url: URL? = nil, alsoAt: URL? = nil) { (self.port, self.url, self.alsoAt) = (port, url, alsoAt) }

    static func fromEnvironment(_ env: [String: String], sealedPort: Int) throws -> WebAgentsConfig? {
        guard let text = env["BUREAU_AGENTS_PORT"], !text.isEmpty else { return nil }
        guard let port = Int(text), (1...65535).contains(port), port != sealedPort else {
            throw ConfigError("BUREAU_AGENTS_PORT must be 1–65535, and not PORT, where everything is sealed")
        }
        guard let url = try address("BUREAU_AGENTS_URL", env) else { return WebAgentsConfig(port: port) }
        return try WebAgentsConfig(port: port, url: url, alsoAt: address("BUREAU_AGENTS_ALSO_URL", env))
    }

    private static func address(_ name: String, _ env: [String: String]) throws -> URL? {
        guard let text = env[name], !text.isEmpty else { return nil }
        guard let url = URL(string: text), url.scheme == "https", url.host?.isEmpty == false, url.user == nil, url.query == nil, url.fragment == nil,
              ["", "/", "/mcp"].contains(url.path),
              // As browsers and apps write it, who compare it letter for letter.
              let plain = URL(string: AgentOAuth.origin(url) + "/mcp") else { throw ConfigError("\(name) must be an address like https://example.com/mcp") }
        return plain
    }
}

/// Answers on that port. Anyone can reach it, so everything a stranger can cause is small: without a key that works
/// nothing of a request's body is read (but for signing in: a little), and all wrong keys get the same answer. It says what to look at, since it may be
/// me setting an agent up. Only a key that is an agent's hears what's wrong with it.
final class WebAgents: HTTPResponder {
    struct Context: RequestContext {
        var coreContext: CoreRequestContextStorage
        let channel: any Channel
        init(source: ApplicationRequestContextSource) {
            coreContext = .init(source: source)
            channel = source.channel
        }
    }

    private let auth: AuthStore, perCaller: RateLimiter, unknown: RateLimiter
    let agents: MCPHTTPAgents
    /// nil without an address to name.
    private let oauth: AgentOAuth?
    private let proxies: TrustedProxies, origins: Set<String>, bodyTimeout: Duration, config: WebAgentsConfig, logger: Logger
    private let state = Known()

    /// Apart, so signing in can add to it.
    private final class Known: Sendable {
        private let state = Mutex(State())
        func withLock<T: Sendable>(_ body: (inout sending State) -> sending T) -> T { state.withLock(body) }
    }

    private struct State {
        /// Hashes of the keys that have worked. They're never held up by strangers trying others.
        var known: Set<String> = []
        var readAt = RateLimiter.now()
        /// Requests of each agent that are being read or answered.
        var open: [String: Int] = [:], held = 0
        /// Refusals since the last one logged: one line each would let anyone fill the log.
        var refused = 0, loggedAt = -Double.infinity
    }

    init(_ parts: ServerParts, _ config: WebAgentsConfig, logger: Logger) throws {
        (auth, perCaller, bodyTimeout, self.config, self.logger) = (parts.auth, parts.limiters.perCaller, config.bodyTimeout, config, logger)
        unknown = RateLimiter(config.unknownKeys)
        proxies = parts.config.trustedProxies
        agents = MCPHTTPAgents(limits: config.limits) { InProcessTransport(parts, policy: $0) }
        // Claude's own pages, should its servers name one. No answer lets a browser read it (CORS), and nothing works without the key.
        var origins: Set = ["https://claude.ai", "https://claude.com"]
        let addresses = [config.url, config.alsoAt].compactMap { $0.map(AgentOAuth.origin) }
        origins.formUnion(addresses)
        oauth = addresses.isEmpty ? nil : { [timeout = min(config.bodyTimeout, AgentOAuth.bodyTimeout), state] in
            AgentOAuth(auth: parts.auth, issuers: addresses, config: config, logger: logger, gave: { hash in state.withLock { _ = $0.known.insert(hash) } }) { try await Self.collect($0, upTo: $1, within: timeout) }
        }()
        self.origins = origins
        let known = try auth.remoteKeyHashes()
        state.withLock { $0.known = known }
    }

    /// Reads the library again for the agents of the last few days, so none waits for it because the server restarted.
    func prepare() async {
        let auth = self.auth
        guard auth.webIsOn, let policies = try? await blocking({ try auth.remotePolicies(usedSince: Date(timeIntervalSinceNow: -3 * 86_400)) }) else { return }
        await agents.prepare(policies)
    }

    func respond(to request: Request, context: Context) async throws -> Response {
        // First of all, so that while it's off nothing of anyone's request is looked at.
        let (reply, agent, more) = auth.webIsOn ? await reply(to: request, from: context.channel.remoteAddress?.ipAddress) : Self.off
        logger.debug("web agent request", metadata: ["route": "\(request.uri.path == "/mcp" ? "/mcp" : "other")", "status": "\(reply.status)", "agent": "\(agent ?? "none")"])
        // A connection to a request: the proxy is next door, and nobody gets to hold one.
        var headers: HTTPFields = [.cacheControl: "no-store", .connection: "close"]
        headers.append(contentsOf: more)
        if reply.body != nil, more[.contentType] == nil { headers[.contentType] = "application/json" }
        // The rest of a body nobody read is waited for otherwise, however slowly it comes.
        if reply.status >= 400 { context.channel.eventLoop.scheduleTask(in: .milliseconds(200)) { context.channel.close(promise: nil) } }
        return Response(status: .init(code: reply.status), headers: headers, body: reply.body.map { .init(byteBuffer: ByteBuffer(string: $0)) } ?? .init())
    }

    private static let off: (MCPHTTP.Reply, agent: String?, HTTPFields) = (reply(503, "off", "This address is turned off."), nil, [:])

    private func reply(to request: Request, from peer: String?) async -> (MCPHTTP.Reply, agent: String?, HTTPFields) {
        let oauth = self.oauth?.at(request.head.authority)
        guard request.uri.path == "/mcp" else { return await oauth?.answer(request, from: visitor(request, peer)) ?? (.init(status: 404), nil, [:]) }
        guard request.method == .post else { return (.init(status: 405), nil, [.allow: "POST"]) }
        let h = MCPHTTP.Headers(origin: request.headers[.origin], contentType: request.headers[.contentType], accept: request.headers[.accept],
                                version: request.headers[mcpVersion], method: request.headers[mcpMethod], name: request.headers[mcpName])
        if let origin = h.origin, !origins.contains(origin.lowercased()) { return (.init(status: 403), nil, [:]) }
        let sentKey = request.headers[.authorization] != nil
        guard let key = Self.key(request.headers[.authorization]) else { return unauthorized(at: oauth, sentKey: sentKey) }

        let hash = AuthStore.hash(key)
        let auth = self.auth
        if !state.withLock({ $0.known.contains(hash) }), case .limited(let after) = unknown.take("all") {
            // It may be one I've just made: they're read again, but not for every stranger.
            let again = state.withLock { s in
                let t = RateLimiter.now(), due = t - s.readAt >= config.keysReadAgain
                if due { s.readAt = t }
                return due
            }
            guard again, let now = try? await blocking({ try auth.remoteKeyHashes() }) else { return slowDown(after, nil) }
            state.withLock { $0.known = now }
            guard now.contains(hash) else { return slowDown(after, nil) }
        }
        let access: @Sendable () async throws -> AgentPolicy? = {
            try await blocking {
                guard auth.webIsOn, let caller = try auth.caller(forToken: key, web: true), case .agent(let policy, _) = caller.principal else { return nil }
                return policy
            }
        }
        let name: String
        do {
            guard let policy = try await access() else {
                guard auth.webIsOn else { return Self.off }
                state.withLock { _ = $0.known.remove(hash) }
                return unauthorized(at: oauth, try await blocking { try auth.trouble(withKey: key) })
            }
            name = policy.name
            state.withLock { _ = $0.known.insert(hash) }
        } catch { return unavailable(error, nil) }

        if case .limited(let after) = perCaller.take("agent/\(name)") { return slowDown(after, name) }
        if let refusal = MCPHTTP.refusal(h, origins: origins) { return (refusal, name, [:]) }
        if let length = request.headers[.contentLength].flatMap({ Int($0) }), length > MCPHTTP.maxBodyBytes { return (.init(status: 413), name, [:]) }
        // No more than can wait for their turn, before any body is read: it's all held in memory.
        guard state.withLock({ s in
            guard s.open[name, default: 0] <= config.limits.waiting, s.open.values.reduce(0, +) < config.open else { return false }
            s.open[name, default: 0] += 1
            return true
        }) else { return slowDown(5, name) }
        defer { state.withLock { s in s.open[name] = s.open[name].flatMap { $0 > 1 ? $0 - 1 : nil } } }
        let body: Data
        do { body = try await Self.collect(request.body, upTo: MCPHTTP.maxBodyBytes, within: bodyTimeout) } catch is TimedOut { return (.init(status: 408), name, [:]) } catch is NIOTooManyBytesError {
            return (.init(status: 413), name, [:])
        } catch { return (.init(status: 400), name, [:]) }

        let size = body.count
        guard state.withLock({ s in
            guard s.held + size <= config.heldBytes else { return false }
            s.held += size
            return true
        }) else { return slowDown(5, name) }
        defer { state.withLock { $0.held -= size } }
        switch MCPHTTP.read(body, h) {
        case .answer(let reply): return (reply, name, [:])
        case .request(let message):
            do {
                guard let reply = try await agents.answer(message, for: name, key: key, access: access) else { return auth.webIsOn ? unauthorized(at: oauth) : Self.off }
                guard auth.webIsOn else { return Self.off }
                return (reply, name, [:])
            } catch is MCPHTTPAgents.Busy {
                return slowDown(5, name)
            } catch is CancellationError {
                return (.init(status: 503), name, [:])
            } catch { return unavailable(error, name) }
        }
    }

    /// Who's asking, only for counting. Through the tunnel, Cloudflare says; otherwise it's the last one in the header of the
    /// proxy next door, which overwrites whatever it said before.
    private func visitor(_ request: Request, _ peer: String?) async -> String {
        if let cloudflare = request.headers[cfConnectingIP].flatMap(TrustedProxies.parseIP), let peer = peer.flatMap(TrustedProxies.parseIP), await proxies.isTrusted(peer) {
            return TrustedProxies.bucket(cloudflare)
        }
        let last = request.headers[HTTPField.Name("X-Forwarded-For")!]?.split(separator: ",").last
        return last.flatMap { TrustedProxies.parseIP($0.trimmingCharacters(in: .whitespaces)) }.map(TrustedProxies.bucket) ?? "unknown"
    }

    /// An agent's key, or the token of an app signed in as one, if it looks like either. A device's never does, so it isn't even looked up.
    static func key(_ authorization: String?) -> String? {
        guard let authorization, authorization.utf8.count == 54, authorization.prefix(7).lowercased() == "bearer ", ["bur_", "bua_"].contains(authorization.dropFirst(7).prefix(4)),
              authorization.dropFirst(11).utf8.allSatisfy({ UInt8(ascii: "a")...UInt8(ascii: "z") ~= $0 || UInt8(ascii: "A")...UInt8(ascii: "Z") ~= $0
                      || UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0 || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }) else { return nil }
        return String(authorization.dropFirst(7))
    }

    /// It says where an app can sign in, for those that do that instead of having a key.
    private func unauthorized(at oauth: AgentOAuth?, _ found: (agent: String, trouble: AuthStore.KeyTrouble)? = nil, sentKey: Bool = true) -> (MCPHTTP.Reply, agent: String?, HTTPFields) {
        let count = state.withLock { s -> Int? in
            s.refused += 1
            let now = RateLimiter.now()
            guard now - s.loggedAt >= 60 else { return nil }
            defer { (s.refused, s.loggedAt) = (0, now) }
            return s.refused
        }
        if let count {
            logger.notice("web agents: refused without a key that works here", metadata: ["count": "\(count)", "last": "\(found.map { "\($0.agent) \($0.trouble.rawValue)" } ?? "unknown")"])
        }
        let help = switch found?.trouble {
        case .notForTheWeb: "This key is for an agent on a computer. This address needs the key of an agent set up for the web: in Bureau's Settings, add one, and use its key."
        case .expired: "This key has expired. In Bureau's Settings, make a new key for this agent."
        case nil: "This address needs an agent's key, sent as Authorization: Bearer and the whole key. In Bureau's Settings, make a new key for the agent and copy it again." + (oauth == nil ? " There's nowhere to sign in." : " An app that can sign in needs no key.")
        }
        return (Self.reply(401, "unauthorized", help), found?.agent, [.wwwAuthenticate: oauth?.challenge(tokenRefused: sentKey) ?? "Bearer"])
    }

    private func slowDown(_ after: Int, _ agent: String?) -> (MCPHTTP.Reply, agent: String?, HTTPFields) {
        (Self.reply(429, "slow_down", "Too many requests. Try again in \(after) seconds."), agent, [.retryAfter: String(after)])
    }

    private static func reply(_ status: Int, _ error: String, _ help: String) -> MCPHTTP.Reply {
        let body = (try? JSONEncoder().encode(["error": error, "error_description": help])).map { String(decoding: $0, as: UTF8.self) }
        return .init(status: status, body: body)
    }

    private func unavailable(_ error: any Error, _ agent: String?) -> (MCPHTTP.Reply, agent: String?, HTTPFields) {
        logger.error("web agent request failed", metadata: ["agent": "\(agent ?? "none")", "error": "\(type(of: error))"])
        return (.init(status: 503), agent, [.retryAfter: "30"])
    }

    struct TimedOut: Error {}

    private static func collect(_ body: RequestBody, upTo limit: Int, within timeout: Duration) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { Data(try await body.collect(upTo: limit).readableBytesView) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw TimedOut()
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}

/// Everything an agent on the web does goes through the same routes as a sealed request, with its own key, so it's
/// allowed, counted, recorded and undone the same way.
final class InProcessTransport: MCPHTTPTransport {
    private let inner: InnerRouter, auth: AuthStore, store: ServerStore, blobs: BlobService?, policy: AgentPolicy
    /// No key until the agent itself has asked for something.
    private let state = Mutex((key: "", isStale: false))

    init(_ parts: ServerParts, policy: AgentPolicy) { (inner, auth, store, blobs, self.policy) = (parts.inner, parts.auth, parts.store, parts.blobs, policy) }

    func use(key: String) { state.withLock { $0.key = key } }
    var isStale: Bool { state.withLock { $0.isStale } }

    func push(_ request: PushRequest) async throws -> PushResponse { try await call(Wire.Route.push, request) }
    func pull(_ request: PullRequest) async throws -> PullResponse {
        guard state.withLock({ $0.key.isEmpty }) else { return try await call(Wire.Route.pull, request) }
        try stillOn()
        // Before the agent asks (`prepare`): under the same rules, which are looked at again before it gets any of it.
        return try await blocking { [store, policy] in try store.pull(request, as: .agent(policy, session: ServerStore.noSession)) }
    }
    func wait(since: Int64) async throws -> WaitResponse { try await call(Wire.Route.wait, WaitRequest(since: since)) }
    func revisions(_ request: RevisionsRequest) async throws -> RevisionsResponse { try await call(Wire.Route.revisions, request) }
    func revision(_ request: RevisionRequest) async throws -> RevisionResponse { try await call(Wire.Route.revision, request) }
    func agentSelf() async throws -> AgentSelf { try await call(Wire.Route.agentSelf, [String: String]()) }

    /// With a ticket like any other's, which is where it's decided whether the agent may have it.
    func download(attachment: UUID) async throws -> Data {
        let answer: BlobTicketResponse = try await call(Wire.Route.downloadTicket, BlobTicketRequest(attachment: attachment))
        guard let blobs, let ticket = answer.ticket, let held = await blobs.redeem(ticket, uploading: false), let file = blobs.files.path(held.blob),
              let data = try await blocking({ try? Data(contentsOf: file) }), Blob.id(of: data) == answer.blob else { throw SealedClient.Failure.badResponse }
        return data
    }

    /// Turned off in the middle of an agent's request, it stops there, and what was read for it is let go.
    private func stillOn() throws {
        guard !auth.webIsOn else { return }
        state.withLock { $0.isStale = true }
        throw SealedClient.Failure.server(status: 503, error: nil)
    }

    private func call<Out: Decodable>(_ path: String, _ body: some Encodable) async throws -> Out {
        try stillOn()
        let response = await inner.handle(BinaryHTTP.Request(method: "POST", authority: Wire.innerAuthority, path: path, headers: [
            (Wire.Header.authorization, "Bearer \(state.withLock { $0.key })"),
            (Wire.Header.time, String(Int64(Date().timeIntervalSince1970 * 1000))),
            (Wire.Header.requestID, UUID().uuidString),
            (Wire.Header.protocolVersion, String(ProtocolVersion.current)),
        ], body: try JSONEncoder().encode(body)), clientIP: "web-agents", expecting: policy)
        switch response.status {
        case 200...299: return try JSONDecoder().decode(Out.self, from: response.body)
        case InnerRouter.accessChanged, 401: state.withLock { $0.isStale = true }
        case 429: throw SealedClient.Failure.rateLimited(retryAfter: response.header(Wire.Header.retryAfter).flatMap { Int($0) })
        default: break
        }
        throw SealedClient.Failure.server(status: response.status, error: nil)
    }
}

/// The second listener. If it can't start or stops, sync goes on without it.
struct WebAgentsService: Service {
    let app: any ApplicationProtocol
    let logger: Logger

    func run() async throws {
        // The port may still be held by the server this one replaces.
        await cancelWhenGracefulShutdown {
            while !Task.isCancelled {
                do { return try await app.run() } catch is CancellationError { return } catch {
                    logger.error("agents on the web can't connect: that port isn't being served. Trying again soon", metadata: ["error": "\(type(of: error))"])
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
        try? await gracefulShutdown()
    }
}

public func buildWebAgents(_ parts: ServerParts, _ config: WebAgentsConfig, logger: Logger = Logger(label: "bureau")) throws -> some ApplicationProtocol {
    let responder = try WebAgents(parts, config, logger: logger)
    var app = Application(
        responder: responder,
        // Someone who opens a connection and sends nothing, or a header a letter at a time, is let go.
        server: .http1(configuration: .init(idleTimeout: .seconds(15))),
        configuration: .init(address: .hostname(parts.config.host, port: config.port), serverName: nil, availableConnectionsDelegate: MaximumAvailableConnections(256)),
        logger: logger
    )
    app.beforeServerStarts { Task { await responder.prepare() } }
    return app
}

private let mcpVersion = HTTPField.Name("MCP-Protocol-Version")!
private let mcpMethod = HTTPField.Name("Mcp-Method")!
private let mcpName = HTTPField.Name("Mcp-Name")!
