import BureauCore
import Foundation

/// How `MCPHTTPAgents` reaches the server it runs in, for one agent.
public protocol MCPHTTPTransport: AgentTransport {
    /// The key the next calls are made with. An agent may have several, and share what it has read between them.
    func use(key: String)
    /// Whether the agent's access changed while it was being used: what was read then can't be trusted to be what it may see.
    var isStale: Bool { get }
}

/// The agents that connect over HTTP, where each request stands alone. Reading the whole library again for each would
/// be slow, so what an agent may read is kept in memory for a day after it was last here, which most agents that look in
/// every few hours never reach, and is read again after a restart before they ask:
/// - for that agent only, and only while its access stays exactly as it was;
/// - for a few agents at a time, since each is a whole library.
///
/// An agent's requests are answered one at a time, in order.
@MainActor
public final class MCPHTTPAgents {
    public struct Limits: Sendable {
        /// Agents answered at the same time, and kept in memory. More are kept than run, so one can always be let go.
        public var running = 2, kept = 3
        /// Requests of one agent that may wait behind another of its own.
        public var waiting = 8
        public var idle = Duration.seconds(86_400)
        public init() {}
    }

    /// Too many of the agent's own requests are waiting already.
    public struct Busy: Error {}

    @MainActor private final class Agent {
        let policy: AgentPolicy, transport: any MCPHTTPTransport, tools: AgentTools
        var lastUsed = ContinuousClock.now
        init(_ policy: AgentPolicy, _ transport: any MCPHTTPTransport) throws {
            (self.policy, self.transport) = (policy, transport)
            // No session of its own: the server gives it one, which ends after half an hour of changing nothing.
            tools = AgentTools(try AgentLink(transport: transport, session: "default"))
        }
    }

    private let limits: Limits
    private let makeTransport: @Sendable (AgentPolicy) -> any MCPHTTPTransport
    private var agents: [String: Agent] = [:]
    /// Agents with a request that runs or waits, and those with one that runs: only the others can be let go.
    private var busy: Set<String> = [], active: Set<String> = [], lines: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var running = 0, line: [CheckedContinuation<Void, Never>] = []
    private var tidying: Task<Void, Never>?

    public nonisolated init(limits: Limits = Limits(), transport: @escaping @Sendable (AgentPolicy) -> any MCPHTTPTransport) {
        (self.limits, makeTransport) = (limits, transport)
    }

    /// Whose libraries are in memory now.
    public var kept: Set<String> { Set(agents.keys) }

    /// Answers one request, once it's the agent's turn.
    /// - Parameter access: what the key allows, asked when the turn comes, since it may have changed while waiting. nil: nothing any more.
    /// - Returns: nil when the key no longer works.
    public func answer(_ request: MCPHTTP.Request, for name: String, key: String, access: @Sendable () async throws -> AgentPolicy?) async throws -> MCPHTTP.Reply? {
        try await enter(name)
        defer { leave(name) }
        // Whoever asked may have given up while it waited, and wouldn't know it was done.
        try Task.checkCancellation()
        guard let policy = try await access(), policy.name == name else {
            agents[name] = nil
            return nil
        }
        let agent = try agent(policy)
        agent.transport.use(key: key)
        let answer = await MCPServer(host: agent.tools, isLegacy: request.isLegacy).answer(id: request.id, method: request.method, params: request.params)
        agent.lastUsed = .now
        if agent.transport.isStale { agents[name] = nil }
        return MCPHTTP.Reply(status: MCPHTTP.status(of: answer, isLegacy: request.isLegacy), body: answer)
    }

    /// Reads what these agents may read, before they ask, one after another and for as many as there's room for. An
    /// agent that asks meanwhile waits for it, which is no longer than reading it itself.
    public func prepare(_ policies: [AgentPolicy]) async {
        for policy in policies where agents[policy.name] == nil && agents.count < limits.kept {
            guard (try? await enter(policy.name)) != nil else { continue }
            defer { leave(policy.name) }
            guard agents[policy.name] == nil, agents.count < limits.kept, let agent = try? agent(policy) else { continue }
            do { try await agent.tools.link.refresh() } catch { agents[policy.name] = nil }
        }
    }

    private func agent(_ policy: AgentPolicy) throws -> Agent {
        if let known = agents[policy.name], known.policy == policy { return known }
        agents[policy.name] = nil
        // It only gets to hear that it's paused, which is no reason to let go of another.
        if policy.paused { return try Agent(policy, makeTransport(policy)) }
        // Before another is read, so there are never more than `kept`.
        while agents.count >= limits.kept, let oldest = agents.filter({ !active.contains($0.key) }).min(by: { $0.value.lastUsed < $1.value.lastUsed }) {
            agents[oldest.key] = nil
        }
        let new = try Agent(policy, makeTransport(policy))
        agents[policy.name] = new
        tidy()
        return new
    }

    /// Lets go of what hasn't been used for a while, for as long as there's anything.
    private func tidy() {
        guard tidying == nil else { return }
        let idle = limits.idle
        tidying = Task { [weak self] in
            while true {
                try? await Task.sleep(for: min(idle / 4, .seconds(60)))
                guard let self, !Task.isCancelled else { return }
                agents = agents.filter { active.contains($0.key) || $0.value.lastUsed.duration(to: .now) < idle }
                if agents.isEmpty { return tidying = nil }
            }
        }
    }

    // MARK: Turns

    private func enter(_ name: String) async throws {
        if busy.contains(name) {
            guard lines[name, default: []].count < limits.waiting else { throw Busy() }
            await withCheckedContinuation { lines[name, default: []].append($0) }
        } else { busy.insert(name) }
        if running < limits.running { running += 1 } else { await withCheckedContinuation { line.append($0) } }
        active.insert(name)
    }

    /// Hands both turns on rather than giving them up, so nobody gets in between.
    private func leave(_ name: String) {
        active.remove(name)
        if line.isEmpty { running -= 1 } else { line.removeFirst().resume() }
        if lines[name]?.isEmpty ?? true { (lines[name], _) = (nil, busy.remove(name)) } else { lines[name]?.removeFirst().resume() }
    }
}
