import BureauCore
import Foundation

/// The agents Settings has a setup page for.
public enum AgentKind: String, Sendable, CaseIterable, Identifiable {
    case claudeCode = "claude-code", claudeDuet = "claude-duet", muse, other

    public var id: String { rawValue }
    /// What an agent is called where I see it. The server knows it by lowercase letters, digits and dashes: "claude-code" is Claude Code.
    public static func title(of name: String) -> String {
        if let kind = Self(rawValue: name), kind != .other { return kind.title }
        // Already a title, as in sample data, or in letters that have no capitals.
        return name.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
    /// The kind of an agent the server lists. One made on the server is known by its name.
    public init(kind: String?, name: String) { self = kind.flatMap(Self.init) ?? Self(rawValue: name) ?? .other }

    public var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeDuet: "Claude Duet"
        case .muse: "Muse"
        case .other: "Another agent"
        }
    }
    /// Runs in its maker's cloud, so it needs the server's address for agents on the web.
    public var isRemote: Bool { self == .claudeDuet || self == .muse }
}

/// How much an agent may do, in the three steps Settings offers.
public enum AgentAccess: String, Sendable, CaseIterable, Identifiable {
    case look, help, work

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .look: "Look"
        case .help: "Help"
        case .work: "Work"
        }
    }
    public var explanation: String {
        switch self {
        case .look: "Reads your to-dos and notes, and changes none of them."
        case .help: "Also adds to-dos, projects and notes, does the to-dos you give it, and can ask you things."
        case .work: "Also edits your notes, and dates, tags and files your to-dos. It can never delete them."
        }
    }

    /// What it may do with the journal, which has switches of its own whatever the step.
    public static let journal: Set<Permission> = [.readJournal, .writeJournal]

    /// - Parameter journal: whether it may read the journal too.
    public func permissions(journal: Bool) -> Set<Permission> {
        var p: Set<Permission> = [.readTodos, .readNotes]
        if self != .look { p.formUnion([.addTodos, .flagNeedsYou, .completeTodos, .writeNotes]) }
        if self == .work { p.formUnion([.editMyNotes, .tidyLists]) }
        return journal ? p.union([.readJournal]) : p
    }

    /// The step's own, with what it may do in the journal left as it is.
    public func permissions(keepingJournalOf old: Set<Permission>) -> Set<Permission> {
        permissions(journal: false).union(old.intersection(Self.journal))
    }

    /// The step these permissions are, or nil for an agent with its own mix, such as Nightly.
    public init?(_ permissions: some Sequence<Permission>) {
        let p = Set(permissions).subtracting(Self.journal)
        guard let match = Self.allCases.first(where: { $0.permissions(journal: false) == p }) else { return nil }
        self = match
    }

    /// Enough for a project at once, and still an end to a run gone wrong.
    public static let limits = AgentLimits(suggestions: 100, needsYou: 10, notes: 40)
}

/// Where a to-do given to an agent has got to.
public enum AgentWork: Sendable, Hashable {
    /// Given, and it hasn't said anything yet.
    case given
    case working(String)
    case asking(String)
    /// I've answered and it hasn't gone on yet.
    case answered(String)
    /// Done, with the note it made if it made one.
    case done(result: UUID?)
}

public extension Todo {
    /// Who works on it: whoever I gave it to, or the agent that made it, once it has said how it's going.
    var worker: String? { assignee ?? (progress != nil || question != nil || result != nil ? agentName : nil) }

    /// An agent waits for me: it asked something I haven't answered, or says the to-do needs me. A done one keeps it, so
    /// it doesn't leave Today before its tick shows.
    var needsMe: Bool { needsYou || question != nil && reply == nil }

    var work: AgentWork? {
        guard worker != nil else { return nil }
        if state == .completed { return completedBy?.isAgent == true || result != nil ? .done(result: result) : nil }
        guard isOpen else { return nil }
        if let reply, !hasGoneOn { return .answered(reply) }
        if let question, reply == nil { return .asking(question) }
        if let progress { return .working(progress) }
        return assignee == nil ? nil : .given
    }
}

/// What one session of an agent's made and changed that's still there, newest first.
public struct AgentSessionWork: Sendable, Identifiable {
    public var session: AgentSession
    public var made: [RecordRef]
    /// Those it was the last to change, of what it didn't make.
    public var changed: [RecordRef]
    public var id: UUID { session.id }
}

public extension Library {
    /// Gives a to-do to an agent, or takes it back with nil. What an earlier one said about it goes.
    func give(_ id: UUID, to agent: String?, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id), t.assignee != agent else { return }
        var f: Fields = ["assignee": agent.map(Value.string) ?? .null]
        for (key, had) in [("progress", t.progress), ("question", t.question), ("reply", t.reply), ("result", t.result?.uuidString)] where had != nil { f[key] = .null }
        if t.question != nil || t.needsYou { f["needsYou"] = false }
        set(t.ref, f, undo: undo, action: agent == nil ? "Take Back" : "Give to Agent")
    }

    /// Answers what an agent asked on a to-do.
    func answer(_ id: UUID, _ text: String, undo: UndoManager? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let t = snapshot.todo(id), !text.isEmpty else { return }
        set(t.ref, ["reply": .string(text), "needsYou": false], undo: undo, action: "Answer")
    }

    /// Opens a to-do an agent finished again, saying what's still to do.
    func sendBack(_ id: UUID, _ text: String, undo: UndoManager? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let t = snapshot.todo(id), let worker = t.worker else { return }
        set(t.ref, ["state": "open", "completedAt": .null, "completedBy": .null, "assignee": .string(worker), "question": .null, "progress": .null,
                    "reply": .string(text.isEmpty ? "Please take another look at this." : text)], undo: undo, action: "Send Back")
    }

    /// What I want every agent to know, given to each when it starts.
    var agentRules: String {
        _ = loadedVersion
        return (try? store.record(Schema.settings))?.fields[Schema.agentRules]?.string ?? ""
    }

    /// Only a device with the whole library may.
    @discardableResult
    func setAgentRules(_ text: String) -> Bool {
        guard text != agentRules else { return true }
        return run {
            // As in `setHomeTimeZone`: another device may have made the record already.
            if try store.record(Schema.settings) == nil { try store.perform(.create(["timeZone": .string(homeTimeZone.identifier)]), on: Schema.settings) }
            try store.perform(.set([Schema.agentRules: .string(text)]), on: Schema.settings)
        }
    }

    /// What an agent did, a session at a time, newest first. Only a device with the whole library knows.
    func agentWork(of agent: String) -> [AgentSessionWork] {
        let sessions = agentSessions().filter { $0.agent == agent }
        guard !sessions.isEmpty else { return [] }
        var made: [String: [RecordRef]] = [:], changed: [String: [RecordRef]] = [:]
        for type in [RecordType.todo, .note, .project] {
            for s in ((try? store.records(type)) ?? []) where !s.deleted && !s.purged {
                if s.createdBy.agentName == agent, let id = s.createdBy.sessionID { made[id, default: []].append(s.ref) }
                else if s.updatedBy.agentName == agent, let id = s.updatedBy.sessionID { changed[id, default: []].append(s.ref) }
            }
        }
        return sessions.map { AgentSessionWork(session: $0, made: (made[$0.session] ?? []).reversed(), changed: changed[$0.session] ?? []) }
    }
}
