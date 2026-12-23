import BureauClient
import BureauCore
import BureauEngine
import BureauKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What an agent needs of the server. `SealedClient` is the real one.
public protocol AgentTransport: SyncTransport, RevisionSource {
    func agentSelf() async throws -> AgentSelf
}

extension SealedClient: AgentTransport {}

/// An agent's key and where to use it: from the environment, or from the Keychain.
public enum AgentKey {
    /// - `BUREAU_KEY`: the agent's key, `bur_…`. With `BUREAU_SERVER` (its address) and `BUREAU_SERVER_KEY` (its key
    ///   config, base64), nothing else is needed; without them, the server this Mac's CLI is connected to.
    /// - Otherwise the key `bureau mcp key` saved.
    public static func load(_ env: CLIEnvironment, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Connection {
        guard let key = environment["BUREAU_KEY"] else {
            #if canImport(Security)
            do {
                if let saved = try env.agentKeychain.load() { return saved }
            } catch { throw CLIError.failure("Couldn't read the agent's key from the Keychain (\(error)).") }
            throw CLIError(.notConnected, "No agent key. Save one with `bureau mcp key`, or set BUREAU_KEY.")
            #else
            throw CLIError(.notConnected, "No agent key. Set BUREAU_KEY, with BUREAU_SERVER and BUREAU_SERVER_KEY.")
            #endif
        }
        return try connection(key: key, env, environment: environment)
    }

    public static func connection(key: String, _ env: CLIEnvironment, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Connection {
        guard key.range(of: #"\Abur_[A-Za-z0-9_-]{16,}\z"#, options: .regularExpression) != nil else {
            throw CLIError.usage("That isn't an agent key. One starts with bur_.")
        }
        let name = "agent"   // the server says who the key is
        if let server = environment["BUREAU_SERVER"], !server.isEmpty {
            guard let config = environment["BUREAU_SERVER_KEY"], !config.isEmpty else { throw CLIError.usage("BUREAU_SERVER needs BUREAU_SERVER_KEY, the server's key config.") }
            var link = URLComponents()
            (link.scheme, link.host) = ("bureau", "connect")
            let web = config.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            // Checked as a setup link is, with a stand-in for the device token.
            link.queryItems = [.init(name: "u", value: server), .init(name: "k", value: web), .init(name: "t", value: "bud_x"), .init(name: "d", value: name)]
            do {
                var c = try Connection.parse(setupLink: link.string ?? "")
                c.token = key
                return c
            } catch { throw CLIError.usage("BUREAU_SERVER or BUREAU_SERVER_KEY isn't valid.") }
        }
        #if canImport(Security)
        let device: Connection?
        do { device = try env.keychain.load() } catch { throw CLIError.failure("Couldn't read this Mac's connection from the Keychain (\(error)).") }
        guard let device else { throw CLIError(.notConnected, "Which server? Run `bureau connect` first, or set BUREAU_SERVER and BUREAU_SERVER_KEY.") }
        return Connection(serverURL: device.serverURL, keyConfig: device.keyConfig, token: key, deviceName: name)
        #else
        throw CLIError(.notConnected, "Which server? Set BUREAU_SERVER and BUREAU_SERVER_KEY.")
        #endif
    }
}

/// An agent's view of the library for as long as its process runs: a replica in memory of what its key may read, and
/// changes sent straight to the server, so each one's result is known when the tool answers.
@MainActor
public final class AgentLink {
    public let transport: any AgentTransport
    public let session: String
    public private(set) var me: AgentSelf?
    public private(set) var library: Library
    private var clock = HybridClock(node: Connection.newNodeID())
    /// Until when `me` is good enough. What the key allows can change at any time, but the server checks every request
    /// itself: this only decides what's offered.
    private var knownUntil: ContinuousClock.Instant?
    var identityLife = Duration.seconds(60)

    public init(transport: any AgentTransport, session: String) throws {
        #if os(Linux)
        // Foundation stops the process at the first date without it, and today is the owner's, not this machine's.
        guard FileManager.default.fileExists(atPath: (ProcessInfo.processInfo.environment["TZDIR"] ?? "/usr/share/zoneinfo") + "/Etc/UTC") else {
            throw CLIError.failure("There's no time zone data here. Install tzdata.")
        }
        #endif
        (self.transport, self.session) = (transport, session)
        library = Library(store: try ReplicaStore(actor: .agent(agent: "agent", session: session), node: clock.node), observes: false)
    }

    /// One session to a process, which is one conversation in Claude Code.
    public static func newSession() -> String { "mcp-" + Connection.newNodeID() }

    /// For one command of many: `BUREAU_SESSION`, or the conversation Claude Code runs it in, so that what a run did can
    /// be undone together. Otherwise a session of its own.
    public static func commandSession(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        for name in ["BUREAU_SESSION", "CLAUDE_CODE_SESSION_ID"] {
            guard let id = environment[name], (1...64).contains(id.utf8.count),
                  id.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0)) }) else { continue }
            return id
        }
        return "cli-" + Connection.newNodeID()
    }

    public var store: ReplicaStore { library.store }

    /// Who the key is and what it allows now.
    @discardableResult
    public func identify() async throws -> AgentSelf {
        let now = try await reaching { try await self.transport.agentSelf() }
        (me, knownUntil) = (now, .now + identityLife)
        // Its owner's day, wherever this runs, or UTC's if nobody has said, which is what the server goes by then.
        library.calendar.timeZone = now.timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
        return now
    }

    /// The same, asked at most once a minute. A refusal, or the owner's midnight, makes it ask again.
    public func identity() async throws -> AgentSelf {
        guard let me, let knownUntil, .now < knownUntil,
              me.today.map({ $0.day == LocalDay.of(library.now(), in: library.calendar.timeZone) }) ?? true else { return try await identify() }
        return me
    }

    /// Something this agent did today, for telling it how many it has left without asking.
    func count(_ kind: AgentLimits.Kind) {
        switch kind {
        case .suggestions: me?.today?.suggestions += 1
        case .needsYou: me?.today?.needsYou += 1
        case .notes: me?.today?.notes += 1
        }
    }

    public func refresh() async throws {
        var restarted = false, applied = false
        while true {
            let request = try store.nextPull(limit: 500)
            let page = try await reaching { try await self.transport.pull(request) }
            if page.resyncRequired || page.lost != nil {
                guard request.since > 0, !restarted else { throw ToolFailure("The server's copy couldn't be read. Try again later.") }
                if let lost = page.lost { try store.rejoin(lost) } else { try store.resetForResync() }
                restarted = true
                continue
            }
            // Nothing new, as most times: the library needn't be read again.
            if !applied, !page.more, page.records.isEmpty, page.hidden.isEmpty, (page.purged ?? []).isEmpty, page.cursor == request.since, request.since > 0 { return library.refreshDay() }
            try store.apply(page)
            applied = true
            if !page.more { break }
        }
        library.reload()
        library.refreshDay()
    }

    /// Sends one change and returns what became of it. Safe to repeat when the answer got lost: the server knows an op
    /// it has had by its id.
    public func send(_ kind: Op.Kind, on ref: RecordRef) async throws -> OpResult {
        let who: AgentSelf
        if let me { who = me } else { who = try await identify() }
        for s in try store.record(ref).map({ [$0] }) ?? [] { for c in s.clocks.values { clock.observe(c) } }
        let op = Op(actor: .agent(agent: who.name, session: session), record: ref, kind: kind, clock: clock.now())
        let request = PushRequest(ops: [op])
        let response: PushResponse
        do { response = try await transport.push(request) } catch is URLError {
            response = try await reaching { try await self.transport.push(request) }
        } catch { throw refusal(error) }
        guard let result = response.results[op.id] else { throw ToolFailure("The server didn't say what became of the change. Read it again before retrying.") }
        if case .rejected(let code, _) = result, ["agent_paused", "forbidden", "limit_reached"].contains(code) { knownUntil = nil }
        return result
    }

    /// A key that was refused may have been paused, replaced or revoked: whatever was known of it is asked again.
    private func refusal(_ error: any Error) -> any Error {
        if case SealedClient.Failure.server(let status, _) = error, [401, 403, 423].contains(status) { knownUntil = nil }
        return Self.failure(error)
    }

    public func reaching<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch { throw refusal(error) }
    }

    /// In fixed words: never content, and nothing about the server beyond what helps.
    static func failure(_ error: any Error) -> any Error {
        switch error {
        case is ToolFailure, is CancellationError: error
        case SealedClient.Failure.server(401, _): ToolFailure("Bureau refused this agent's key: it may have expired or been revoked. The owner has to give it a new one.")
        case SealedClient.Failure.server(403, _): ToolFailure("This agent may not do that, or the owner has revoked it.")
        case SealedClient.Failure.server(423, _): ToolFailure("The owner has paused this agent. Stop, and don't retry.")
        case SealedClient.Failure.server(404, _): ToolFailure("Not found.")
        case SealedClient.Failure.rateLimited(let after): ToolFailure("Bureau is limiting requests. Try again in \(after ?? 60) seconds.")
        default: ToolFailure("Can't reach Bureau's server right now.")
        }
    }
}

#if canImport(Security)
public extension CLIEnvironment {
    /// The agent's key, kept apart from the device's own connection.
    var agentKeychain: ConnectionKeychain { ConnectionKeychain(service: keychainService + ".agent") }
}
#endif
