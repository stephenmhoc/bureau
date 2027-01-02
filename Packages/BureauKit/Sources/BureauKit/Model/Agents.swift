import BureauCore
import Foundation

/// Where an agent runs, which is what connecting it depends on.
public enum AgentPlace: String, Codable, Sendable, CaseIterable, Identifiable {
    case mac
    /// Its maker's, so it needs the server's address for agents on the web.
    case cloud
    public var id: String { rawValue }
}

public enum AgentName {
    /// What the server takes for a name, from what was typed: "My Codex" → "my-codex".
    public static func make(_ typed: String) -> String {
        let plain = typed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return String(words.joined(separator: "-").prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// What it's called where I see it: "claude-code" is Claude Code.
    public static func title(of name: String) -> String {
        // Already a title, as in sample data.
        guard !name.contains(where: \.isUppercase) else { return name }
        return name.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

public extension Permission.Kind {
    var title: String {
        switch self {
        case .todos: "To-dos"
        case .notes: "Notes"
        case .journal: "Journal"
        }
    }
}

public extension Permission.Action {
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public extension Permission.Owner {
    var title: String {
        switch self {
        case .own: "Its own"
        case .yours: "Yours"
        case .others: "Others’"
        }
    }
}

public extension Permission {
    /// In full, for where no row and column say it: "Update your to-dos".
    var title: String {
        func say(_ action: Action, _ kind: Kind, _ owner: Owner?) -> String {
            let whose = switch owner {
            case nil: ""
            case .own: "its own "
            case .yours: "your "
            case .others: "other agents’ "
            }
            return action.title + " " + whose + (kind == .journal ? "journal entries" : kind.title.lowercased())
        }
        return switch self {
        case .create(let kind): say(.create, kind, nil)
        case .read(let kind, let owner): say(.read, kind, owner)
        case .update(let kind, let owner): say(.update, kind, owner)
        case .complete(let owner): say(.complete, .todos, owner)
        case .delete(let kind, let owner): say(.delete, kind, owner)
        case .ask: "Notify you"
        }
    }
}

/// What an agent may do, and with which lists.
public struct AgentAccess: Sendable, Hashable, Codable {
    public private(set) var permissions: Set<Permission>
    public private(set) var scope: Scope

    public init(_ permissions: some Sequence<Permission>, _ scope: Scope = .all) { (self.permissions, self.scope) = (Set(permissions), scope) }

    /// What a new one starts with: it reads everything, and changes only what's its own.
    public static let standard = AgentAccess(Permission.allCases.filter { permission in
        switch permission {
        case .create, .read, .ask: true
        case .update(_, let owner), .complete(let owner), .delete(_, let owner): owner == .own
        }
    })
    /// Enough for a project at once, and still an end to a run gone wrong.
    public static let limits = AgentLimits(suggestions: 100, needsYou: 10, notes: 200)

    /// The journal is a list of its own to a scope with only some, so it takes both.
    public func may(_ what: Permission) -> Bool { permissions.contains(what) && (!what.isJournal || scope.everything || scope.journal) }

    public var usesJournal: Bool { permissions.contains { $0.isJournal && may($0) } }

    /// Turns on what it needs too, and off what needs it.
    public mutating func set(_ what: Permission, _ on: Bool) {
        // Out of its reach, or what was given for it once would come on with this.
        if !scope.everything, !scope.journal { permissions = permissions.filter { !$0.isJournal } }
        if on {
            permissions.insert(what)
            if let needs = what.needs { permissions.insert(needs) }
        } else {
            permissions = permissions.filter { $0 != what && $0.needs != what }
        }
        fit()
    }

    /// Other lists, with the journal as it was.
    public mutating func choose(_ new: Scope) {
        if !scope.everything, !scope.journal { permissions = permissions.filter { !$0.isJournal } }
        scope = new
        fit()
    }

    /// The journal is among its lists while it may do anything there.
    private mutating func fit() { if !scope.everything { scope.journal = permissions.contains(where: \.isJournal) } }
}

private extension Permission {
    var isJournal: Bool {
        switch self {
        case .create(let kind), .read(let kind, _), .update(let kind, _), .delete(let kind, _): kind == .journal
        case .complete, .ask: false
        }
    }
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
    /// Who works on it: the agent that finished it, or whoever I gave it to, or the agent that made it, once it has said how it's going.
    var worker: String? { (state == .completed ? completedBy?.agentName : nil) ?? assignee ?? (progress != nil || question != nil || result != nil ? agentName : nil) }

    /// An agent waits for me: it asked something I haven't answered, or says the to-do needs me. A done one keeps it, so
    /// it doesn't leave Today before its tick shows.
    var needsMe: Bool { needsYou || question != nil && reply == nil }

    /// An agent closed it, whoever's it is: it goes straight to the Logbook, to a section of its own.
    var isFinishedByAgent: Bool { state == .completed && completedBy?.isAgent == true }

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
    /// What it put in the Trash and is still there, but for what it had only just made.
    public var deleted: [Deleted] = []

    public struct Deleted: Sendable, Hashable {
        public var ref: RecordRef
        public var title: String
    }

    public var isEmpty: Bool { made.isEmpty && changed.isEmpty && deleted.isEmpty }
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
        return setSetting(Schema.agentRules, .string(text))
    }

    /// What an agent did, a session at a time, newest first. Only a device with the whole library knows.
    func agentWork(of agent: String) -> [AgentSessionWork] {
        let sessions = agentSessions().filter { $0.agent == agent }
        guard !sessions.isEmpty else { return [] }
        var made: [String: [RecordRef]] = [:], changed: [String: [RecordRef]] = [:], deleted: [String: [AgentSessionWork.Deleted]] = [:]
        for type in [RecordType.todo, .note, .project] {
            for s in ((try? store.records(type)) ?? []) where !s.purged {
                if s.deleted {
                    guard s.updatedBy.agentName == agent, s.createdBy != s.updatedBy, let id = s.updatedBy.sessionID else { continue }
                    let title = (type == .note ? Note(s)?.displayTitle : s.fields["title"]?.string) ?? ""
                    deleted[id, default: []].append(.init(ref: s.ref, title: title.isEmpty ? "Untitled" : title))
                } else if s.createdBy.agentName == agent, let id = s.createdBy.sessionID { made[id, default: []].append(s.ref) }
                else if s.updatedBy.agentName == agent, let id = s.updatedBy.sessionID { changed[id, default: []].append(s.ref) }
            }
        }
        return sessions.map { AgentSessionWork(session: $0, made: (made[$0.session] ?? []).reversed(), changed: changed[$0.session] ?? [], deleted: deleted[$0.session] ?? []) }
    }
}
