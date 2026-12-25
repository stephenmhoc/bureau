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
    /// An attachment's encrypted bytes, checked against its id.
    func download(attachment: UUID) async throws -> Data
}

public extension AgentTransport {
    func download(attachment: UUID) async throws -> Data { throw ToolFailure("Images can't be fetched over this connection.") }
}

extension SealedClient: AgentTransport {}

/// An agent's view of the library for as long as its process runs: a replica in memory of what its key may read, and
/// changes sent straight to the server, so each one's result is known when the tool answers.
@MainActor
public final class AgentLink {
    public private(set) var transport: any AgentTransport
    public let session: String
    public private(set) var me: AgentSelf?
    public private(set) var library: Library
    private var clock = HybridClock(node: Connection.newNodeID())
    /// Until when `me` is good enough. What the key allows can change at any time, but the server checks every request
    /// itself: this only decides what's offered.
    private var knownUntil: ContinuousClock.Instant?
    var identityLife = Duration.seconds(10)
    /// Asked when the key is refused: a connection with another one, if the owner has given this agent a new key since it
    /// started. nil: there's none.
    public var renew: (@MainActor () -> (any AgentTransport)?)?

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

    /// For one command of many: `BUREAU_SESSION`, or the conversation Claude Code or Codex runs it in, so that what a run did can
    /// be undone together. Otherwise a session of its own.
    public static func commandSession(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        for name in ["BUREAU_SESSION", "CLAUDE_CODE_SESSION_ID", "CODEX_THREAD_ID"] {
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
        // What it may now see was never sent, and what it may no longer see is still here.
        if let me, me.name != now.name || me.permissions != now.permissions || me.scope != now.scope { try startOver() }
        (me, knownUntil) = (now, .now + identityLife)
        // Its owner's day, wherever this runs, or UTC's if nobody has said, which is what the server goes by then.
        library.calendar.timeZone = now.timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
        return now
    }

    /// An empty replica, which the next `refresh` fills with what the key may read now.
    private func startOver() throws {
        let old = library
        library = Library(store: try ReplicaStore(actor: old.store.actor, node: clock.node), observes: false)
        (library.calendar, library.now) = (old.calendar, old.now)
    }

    /// The same, asked at most every few seconds. A refusal, or the owner's midnight, makes it ask again.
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
        case .changes: me?.today?.changes += 1
        }
    }

    public func refresh() async throws {
        let store = store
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

    /// Sends one change and returns what became of it.
    public func send(_ kind: Op.Kind, on ref: RecordRef) async throws -> OpResult { try await send([(kind, ref)])[0] }

    /// Sends changes together, in order, and returns what became of each. Safe to repeat when the answer got lost: the
    /// server knows an op it has had by its id.
    public func send(_ changes: [(kind: Op.Kind, ref: RecordRef)]) async throws -> [OpResult] {
        let who: AgentSelf
        if let me { who = me } else { who = try await identify() }
        let ops = try changes.map { change in
            for c in try store.record(change.ref)?.clocks.values.map(\.self) ?? [] { clock.observe(c) }
            return Op(actor: .agent(agent: who.name, session: session), record: change.ref, kind: change.kind, clock: clock.now())
        }
        // The server takes no more than 8 MB at once. Each part is sent once the one before it is in, so the order holds.
        var results: [OpResult] = [], part: [Op] = [], size = 0
        for op in ops {
            let bytes = (try? JSONEncoder().encode(op).count) ?? 0
            if !part.isEmpty, size + bytes > Self.maxPushBytes {
                results += try await push(part)
                (part, size) = ([], 0)
            }
            part.append(op)
            size += bytes
        }
        return try await results + push(part)
    }

    private static let maxPushBytes = 4 << 20

    private func push(_ ops: [Op]) async throws -> [OpResult] {
        let request = PushRequest(ops: ops)
        let response: PushResponse
        do { response = try await transport.push(request) } catch is URLError {
            response = try await reaching { try await self.transport.push(request) }
        } catch {
            guard Self.isUnknownKey(error), let new = renew?() else { throw refusal(error) }
            (transport, knownUntil) = (new, nil)
            response = try await reaching { try await self.transport.push(request) }
        }
        return try ops.map { op in
            guard let result = response.results[op.id] else { throw ToolFailure("The server didn't say what became of the change. Read it again before retrying.") }
            if case .rejected(let code, _) = result, ["agent_paused", "forbidden", "limit_reached"].contains(code) { knownUntil = nil }
            return result
        }
    }

    private static func isUnknownKey(_ error: any Error) -> Bool { if case SealedClient.Failure.server(401, _) = error { true } else { false } }

    /// A key that was refused may have been paused, replaced or revoked: whatever was known of it is asked again.
    private func refusal(_ error: any Error) -> any Error {
        if case SealedClient.Failure.server(let status, _) = error, [401, 403, 423].contains(status) { knownUntil = nil }
        return Self.failure(error)
    }

    public func reaching<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch {
            guard Self.isUnknownKey(error), let new = renew?() else { throw refusal(error) }
            (transport, knownUntil) = (new, nil)
            do { return try await body() } catch { throw refusal(error) }
        }
    }

    /// In fixed words: never content, and nothing about the server beyond what helps.
    static func failure(_ error: any Error) -> any Error {
        switch error {
        case is ToolFailure, is CancellationError: error
        case SealedClient.Failure.server(401, _): ToolFailure("Bureau has no key for this agent, or no longer takes the one it has. The owner has to set it up again in Bureau's Settings › Agents. Tell them, and don't retry until they have.")
        case SealedClient.Failure.server(403, _): ToolFailure("This agent may not do that, or the owner has revoked it.")
        case SealedClient.Failure.server(423, _): ToolFailure("The owner has paused this agent. Stop, and don't retry.")
        case SealedClient.Failure.server(412, _): ToolFailure("The owner has just changed what this agent may do. Try again.")
        case SealedClient.Failure.server(404, _): ToolFailure("Not found.")
        case SealedClient.Failure.rateLimited(let after): ToolFailure("Bureau is limiting requests. Try again in \(after ?? 60) seconds.")
        default: ToolFailure("Can't reach Bureau's server right now.")
        }
    }
}
