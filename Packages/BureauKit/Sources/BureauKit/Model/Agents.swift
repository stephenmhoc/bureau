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

/// One thing an agent may be let do, as Settings offers it: a switch each.
public enum AgentMay: String, Sendable, CaseIterable, Identifiable {
    case readTodos, addTodos, suggestTodos, finishTodos, tidyLists, editMyTodos, ask, readNotes, writeNotes, editMyNotes, journal, completeDelete

    public static let todos: [AgentMay] = [.readTodos, .addTodos, .suggestTodos, .finishTodos, .ask]
    public static let notes: [AgentMay] = [.readNotes, .writeNotes, .journal]
    /// What reaches past its own, and what it was given, to mine.
    public static let yours: [AgentMay] = [.editMyTodos, .tidyLists, .editMyNotes, .completeDelete]

    public var id: String { rawValue }

    public var permissions: Set<Permission> {
        switch self {
        case .readTodos: [.readTodos]
        case .addTodos: [.addTodos]
        case .suggestTodos: [.suggestTodos]
        case .finishTodos: [.completeTodos]
        case .tidyLists: [.tidyLists]
        case .editMyTodos: [.editMyTodos]
        case .completeDelete: [.completeDeleteMine]
        case .ask: [.flagNeedsYou]
        case .readNotes: [.readNotes]
        case .writeNotes: [.writeNotes]
        case .editMyNotes: [.editMyNotes]
        case .journal: [.readJournal, .writeJournal]
        }
    }

    /// What it can't do this without.
    public var needs: AgentMay? {
        switch self {
        case .finishTodos, .tidyLists, .editMyTodos, .completeDelete: .readTodos
        // Its own, to edit or delete them, are among those it reads.
        case .writeNotes, .editMyNotes: .readNotes
        default: nil
        }
    }

    public var title: String {
        switch self {
        case .readTodos: "Read to-dos"
        case .addTodos: "Add to-dos and projects"
        case .suggestTodos: "Suggest to-dos"
        case .finishTodos: "Work on to-dos"
        case .tidyLists: "Organize your to-dos"
        case .editMyTodos: "Edit your to-dos"
        case .completeDelete: "Complete and delete yours"
        case .ask: "Ask you things"
        case .readNotes: "Read notes"
        case .writeNotes: "Write notes"
        case .editMyNotes: "Edit your notes"
        case .journal: "Use the journal"
        }
    }

    public var explanation: String {
        switch self {
        case .readTodos: "Your lists, projects and areas."
        case .addTodos: "Straight into your lists, marked as its own."
        case .suggestTodos: "They wait for you to add or dismiss them."
        case .finishTodos: "Does those you give it, and marks them and its own done."
        case .tidyLists: "Dates, tags and files any of them, and sets your Focus. It can’t delete them."
        case .editMyTodos: "Words, dates, tags, checklists and Focus of any of them. It can’t complete or delete them."
        case .completeDelete: "Any to-do or note. What it deletes goes to the Trash."
        case .ask: "Asks a question or flags a to-do, and you’re notified."
        case .readNotes: "Handwritten pages too."
        case .writeNotes: "Adds notes, and edits or deletes its own."
        case .editMyNotes: "You can undo each change. It can’t delete them."
        case .journal: "Reads it, adds entries, and edits or deletes its own."
        }
    }
}

/// What an agent may do, and with which lists.
public struct AgentAccess: Sendable, Hashable, Codable {
    public var permissions: Set<Permission>
    public private(set) var scope: Scope

    public init(_ permissions: some Sequence<Permission>, _ scope: Scope = .all) { (self.permissions, self.scope) = (Set(permissions), scope) }

    /// What a new one starts with: everything but changing what's mine.
    public static let standard = AgentAccess([AgentMay.readTodos, .addTodos, .finishTodos, .ask, .readNotes, .writeNotes, .journal].flatMap(\.permissions))
    /// Enough for a project at once, and still an end to a run gone wrong.
    public static let limits = AgentLimits(suggestions: 100, needsYou: 10, notes: 200)

    /// The journal is a list of its own to a scope with only some, so it takes both.
    public func may(_ what: AgentMay) -> Bool {
        !permissions.isDisjoint(with: what.permissions) && (what != .journal || scope.everything || scope.journal)
    }

    /// Those there's a switch for: suggesting says nothing more of one that may add.
    public func offered(_ all: [AgentMay]) -> [AgentMay] { all.filter { $0 != .suggestTodos || !may(.addTodos) } }

    /// Turns on what it needs too, and off what needs it.
    public mutating func set(_ what: AgentMay, _ on: Bool) {
        let journal = what == .journal ? on : may(.journal)
        if on {
            permissions.formUnion(what.permissions)
            if let needs = what.needs { permissions.formUnion(needs.permissions) }
        } else {
            permissions.subtract(what.permissions)
            for other in AgentMay.allCases where other.needs == what { permissions.subtract(other.permissions) }
        }
        fit(journal)
    }

    /// Whether it may edit, complete and delete any to-do and note of mine: one decision, so one switch. Turned off, it only
    /// changes what it made or was given.
    public var managesYours: Bool {
        get { AgentMay.yours.allSatisfy(may) }
        set { for what in AgentMay.yours { set(what, newValue) } }
    }

    /// What of mine it may change, said outright. nil: only what it made or was given.
    public var reach: String? {
        let all = managesYours ? ["edit, complete and delete all your to-dos and notes"] : [
            may(.editMyTodos) ? (may(.editMyNotes) ? "edit all your to-dos and notes" : "edit all your to-dos") : may(.editMyNotes) ? "edit all your notes" : nil,
            may(.tidyLists) && !may(.editMyTodos) ? "organize your to-dos" : nil,
            may(.completeDelete) ? "complete and delete yours" : nil,
        ].compactMap(\.self)
        return all.isEmpty ? nil : "Can " + all.joined(separator: ", ") + (scope.everything ? "" : ", in its lists")
    }

    /// Other lists, with the journal as it was.
    public mutating func choose(_ new: Scope) {
        let journal = may(.journal)
        scope = new
        fit(journal)
    }

    /// Permission for a journal that's out of its reach goes, so that it doesn't come on by itself later.
    private mutating func fit(_ journal: Bool) {
        if !journal { permissions.subtract(AgentMay.journal.permissions) }
        if !scope.everything { scope.journal = journal }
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
