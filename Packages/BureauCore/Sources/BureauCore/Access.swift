import Foundation

/// One thing an agent may do. Checked on every operation by the server, never only in a client.
///
/// Each is an action on one kind of item, and whose: `update.todos.yours`. Two have no owner: what's created is always the agent's
/// own, and `ask` is about getting my attention.
public enum Permission: Hashable, Sendable {
    public enum Action: String, Sendable, CaseIterable { case create, read, update, complete, delete }
    public enum Kind: String, Sendable, CaseIterable { case todos, notes, journal }
    /// Whose an item is: whoever made it. What I give an agent counts as its own while it has it, and what it made counts as mine
    /// once I've changed it, when it's to be changed or deleted.
    public enum Owner: String, Sendable, CaseIterable {
        /// The agent's.
        case own
        /// Mine, and what the server made for me, such as handwritten pages.
        case yours
        /// Other agents'.
        case others
    }

    case create(Kind)
    case read(Kind, Owner)
    case update(Kind, Owner)
    case complete(Owner)
    case delete(Kind, Owner)
    /// Notify me: a question about a to-do, or a to-do that needs me.
    case ask

    /// nil: nothing of that sort can be allowed. Only to-dos are completed, and an entry in the journal is only its writer's to change.
    public init?(_ action: Action, _ kind: Kind, _ owner: Owner = .own) {
        switch action {
        case .create where owner == .own: self = .create(kind)
        case .create: return nil
        case .read: self = .read(kind, owner)
        case .complete: if kind == .todos { self = .complete(owner) } else { return nil }
        case .update, .delete: if kind == .journal, owner != .own { return nil } else { self = action == .update ? .update(kind, owner) : .delete(kind, owner) }
        }
    }

    /// What it can't do this without: what it changes it has to see.
    public var needs: Permission? {
        switch self {
        case .update(let kind, let owner), .delete(let kind, let owner): .read(kind, owner)
        case .complete(let owner): .read(.todos, owner)
        case .create, .read, .ask: nil
        }
    }

    /// The same for every owner there is.
    public static func all(_ action: Action, _ kind: Kind) -> Set<Permission> { Set(Owner.allCases.compactMap { Permission(action, kind, $0) }) }
}

extension Permission: CaseIterable {
    public static let allCases: [Permission] = Kind.allCases.flatMap { kind in
        Action.allCases.flatMap { action in Owner.allCases.compactMap { Permission(action, kind, $0) } }
    } + [.ask]
}

extension Permission: RawRepresentable, Codable {
    public var rawValue: String {
        switch self {
        case .create(let kind): "create.\(kind)"
        case .read(let kind, let owner): "read.\(kind).\(owner)"
        case .update(let kind, let owner): "update.\(kind).\(owner)"
        case .complete(let owner): "complete.todos.\(owner)"
        case .delete(let kind, let owner): "delete.\(kind).\(owner)"
        case .ask: "ask"
        }
    }

    public init?(rawValue: String) {
        guard let one = Self.named[rawValue] else { return nil }
        self = one
    }
    /// As written by hand on the server: one by name, or `read.todos` for everyone's.
    public static func named(_ text: String) -> Set<Permission>? {
        if let one = Self(rawValue: text) { return [one] }
        let all = allCases.filter { $0.rawValue.hasPrefix(text + ".") && text.contains(".") }
        return all.isEmpty ? nil : Set(all)
    }
    private static let named = Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0) })
}

public extension Permission {
    /// What the permissions from before 0.11 were, for the agents that had them. Where one fell short of changing
    /// everything about an item, it goes, but for two that came close: editing my notes, which was their text, now takes in their
    /// titles and where they're filed, and working on its own to-dos where those are filed.
    static func upgraded(_ old: Set<String>) -> Set<Permission> {
        var out: Set<Permission> = []
        for one in old {
            switch one {
            case "read_todos": out.formUnion(all(.read, .todos))
            case "read_notes": out.formUnion(all(.read, .notes))
            case "read_journal": out.formUnion(all(.read, .journal))
            case "add_todos": out.formUnion([.create(.todos), .update(.todos, .own), .delete(.todos, .own)])
            case "complete_todos": out.formUnion([.update(.todos, .own), .complete(.own)])
            case "flag_needs_you": out.insert(.ask)
            case "write_notes": out.formUnion([.create(.notes), .update(.notes, .own), .delete(.notes, .own)])
            case "write_journal": out.formUnion([.create(.journal), .update(.journal, .own), .delete(.journal, .own)])
            case "edit_my_notes": out.formUnion([.update(.notes, .yours), .update(.notes, .others)])
            // Each allowed what the other didn't.
            case "edit_my_todos" where old.contains("tidy_lists"): out.formUnion([.update(.todos, .yours), .update(.todos, .others)])
            case "complete_delete_mine":
                for owner in [Owner.yours, .others] { out.formUnion([.complete(owner), .delete(.todos, owner), .delete(.notes, owner)]) }
            default: break
            }
        }
        return out.filter { $0.needs.map(out.contains) ?? true }
    }
}

public extension KeyedDecodingContainer {
    /// Permissions by name. One this version doesn't know is left out.
    func decodePermissions(_ key: Key) throws -> [Permission] {
        try (decodeIfPresent([String].self, forKey: key) ?? []).compactMap(Permission.init(rawValue:))
    }
}

/// The records a device or an agent can see and touch: some areas and projects, and optionally the journal
/// and records filed nowhere. Anything outside looks the same as something that doesn't exist.
public struct Scope: Codable, Sendable, Hashable {
    public var everything: Bool
    public var areas: Set<UUID>
    public var projects: Set<UUID>
    public var journal: Bool
    public var unfiled: Bool

    public init(everything: Bool = false, areas: Set<UUID> = [], projects: Set<UUID> = [], journal: Bool = false, unfiled: Bool = false) {
        self.everything = everything
        self.areas = areas
        self.projects = projects
        self.journal = journal
        self.unfiled = unfiled
    }

    public static let all = Scope(everything: true)

    /// Where a record is filed, worked out from its fields.
    public struct Placement: Sendable, Hashable {
        public var area: UUID?
        public var project: UUID?
        public var isJournal: Bool
        /// Filed under something that's gone or makes no sense, so there's no telling whose it was: only a scope with
        /// everything has it.
        public var isUnknown = false
        public static let unknown: Placement = { var p = Placement(); p.isUnknown = true; return p }()

        public init(area: UUID? = nil, project: UUID? = nil, isJournal: Bool = false) {
            self.area = area
            self.project = project
            self.isJournal = isJournal
        }
    }

    public func contains(_ p: Placement) -> Bool {
        if everything { return true }
        if p.isUnknown { return false }
        if p.isJournal { return journal }
        if let project = p.project, projects.contains(project) { return true }
        if let area = p.area, areas.contains(area) { return true }
        if p.area == nil && p.project == nil { return unfiled }
        return false
    }
}

/// How many times in one of my days an agent may ask for my attention. The server counts, whatever key or session it used.
public struct AgentLimits: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case suggestions, needsYou = "needs_you", notes, changes }

    public var suggestions: Int
    public var needsYou: Int
    /// New notes and journal entries together. Edits aren't counted: each can be undone.
    public var notes: Int
    /// Times it changes, completes or deletes what's neither its own nor given to it.
    public var changes: Int
    public init(suggestions: Int, needsYou: Int, notes: Int = 20, changes: Int = 200) {
        (self.suggestions, self.needsYou, self.notes, self.changes) = (suggestions, needsYou, notes, changes)
    }

    /// For an agent I set none for. Needs you is lower because it interrupts.
    public static let standard = AgentLimits(suggestions: 20, needsYou: 5)
    public var isValid: Bool { Kind.allCases.allSatisfy { (0...1000).contains(self[$0]) } }
    /// The longest text an agent may write in one field, about 40,000 words. A longer one of mine it may edit, but not
    /// make longer.
    public static let maxTextBytes = 256 << 10

    public subscript(_ kind: Kind) -> Int {
        switch kind {
        case .suggestions: suggestions
        case .needsYou: needsYou
        case .notes: notes
        case .changes: changes
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(suggestions: try c.decode(Int.self, forKey: .suggestions), needsYou: try c.decode(Int.self, forKey: .needsYou),
                  notes: try c.decodeIfPresent(Int.self, forKey: .notes) ?? Self.standard.notes,
                  changes: try c.decodeIfPresent(Int.self, forKey: .changes) ?? Self.standard.changes)
    }

    /// What an op by an agent counts as: a new to-do, project or heading, suggested or not, a to-do that starts to need me, or a
    /// change to one of mine.
    /// - Parameter changesMine: see `AccessCheck.changesMine`.
    public static func kind(of op: Op, existing: Fields?, changesMine: Bool = false) -> Kind? {
        if changesMine { return .changes }
        guard op.actor.isAgent else { return nil }
        if op.record.type == .note { return op.kind.isCreate ? .notes : nil }
        if [.project, .heading].contains(op.record.type) { return op.kind.isCreate ? .suggestions : nil }
        guard op.record.type == .todo else { return nil }
        switch op.kind {
        case .create(let f): return f["needsYou"]?.bool == true ? .needsYou : .suggestions
        case .set(let f): return f["needsYou"]?.bool == true && existing?["needsYou"]?.bool != true ? .needsYou : nil
        default: return nil
        }
    }
}

/// What an agent has used of its limits on one day of mine, and how often it was refused for being over.
public struct AgentUsage: Codable, Sendable, Hashable {
    /// `2026-12-22`, in the time zone in Settings.
    public var day: String
    public var suggestions: Int
    public var needsYou: Int
    public var blockedSuggestions: Int
    public var blockedNeedsYou: Int
    public var notes: Int
    public var blockedNotes: Int
    public var changes: Int
    public var blockedChanges: Int
    public init(day: String, suggestions: Int = 0, needsYou: Int = 0, blockedSuggestions: Int = 0, blockedNeedsYou: Int = 0, notes: Int = 0, blockedNotes: Int = 0,
                changes: Int = 0, blockedChanges: Int = 0) {
        (self.changes, self.blockedChanges) = (changes, blockedChanges)
        self.day = day
        (self.suggestions, self.needsYou, self.notes) = (suggestions, needsYou, notes)
        (self.blockedSuggestions, self.blockedNeedsYou, self.blockedNotes) = (blockedSuggestions, blockedNeedsYou, blockedNotes)
    }

    public subscript(_ kind: AgentLimits.Kind) -> Int {
        switch kind {
        case .suggestions: suggestions
        case .needsYou: needsYou
        case .notes: notes
        case .changes: changes
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func count(_ key: CodingKeys) throws -> Int { try c.decodeIfPresent(Int.self, forKey: key) ?? 0 }
        self.init(day: try c.decode(String.self, forKey: .day), suggestions: try count(.suggestions), needsYou: try count(.needsYou),
                  blockedSuggestions: try count(.blockedSuggestions), blockedNeedsYou: try count(.blockedNeedsYou),
                  notes: try count(.notes), blockedNotes: try count(.blockedNotes), changes: try count(.changes), blockedChanges: try count(.blockedChanges))
    }
}

/// An agent's standing: its permissions, scope and whether it's paused.
public struct AgentPolicy: Sendable, Hashable {
    public var name: String
    public var permissions: Set<Permission>
    public var scope: Scope
    public var limits: AgentLimits
    public var paused: Bool
    public var revoked: Bool

    public init(name: String, permissions: Set<Permission>, scope: Scope, limits: AgentLimits = .standard, paused: Bool = false, revoked: Bool = false) {
        self.name = name
        self.permissions = permissions
        self.scope = scope
        self.limits = limits
        self.paused = paused
        self.revoked = revoked
    }

    public func may(_ action: Permission.Action, _ kind: Permission.Kind, _ owner: Permission.Owner = .own) -> Bool {
        Permission(action, kind, owner).map(permissions.contains) ?? false
    }
    /// Whether it may for anyone's.
    public func mayAny(_ action: Permission.Action, _ kind: Permission.Kind) -> Bool { !permissions.isDisjoint(with: Permission.all(action, kind)) }

    /// Whether it may change, complete or delete anything that isn't its own.
    public var changesOthers: Bool {
        permissions.contains { permission in
            switch permission {
            case .update(_, let owner), .complete(let owner), .delete(_, let owner): owner != .own
            case .create, .read, .ask: false
            }
        }
    }

    /// Whose a record is to this agent, by who made it. One given to it counts as its own.
    public func owner(of fields: Fields, createdBy: Actor) -> Permission.Owner {
        if fields["assignee"]?.string == name { return .own }
        guard let maker = createdBy.agentName else { return .yours }
        return maker == name ? .own : .others
    }

    /// Whether it may see a to-do, project or note, before its lists come into it.
    public func mayRead(_ type: RecordType, _ fields: Fields, createdBy: Actor) -> Bool {
        let owner = owner(of: fields, createdBy: createdBy)
        return switch type {
        case .area, .heading: mayAny(.read, .todos)
        // Giving it one of mine doesn't take it out of its sight.
        case .todo: may(.read, .todos, owner) || may(.read, .todos, self.owner(of: [:], createdBy: createdBy))
        case .project: may(.read, .todos, owner)
        case .note: may(.read, NoteKind.isJournal(fields["kind"]?.string) ? .journal : .notes, owner)
        default: false
        }
    }
}

/// The parts of an existing record that permission checks need.
public struct ExistingRecord: Sendable {
    public var fields: Fields
    public var createdBy: Actor
    public var deleted: Bool
    /// It's no longer only its agent's: I've changed it, or a note's title or text.
    public var changedByOwner: Bool
    public init(fields: Fields, createdBy: Actor, deleted: Bool, changedByOwner: Bool = false) {
        self.fields = fields
        self.createdBy = createdBy
        self.deleted = deleted
        self.changedByOwner = changedByOwner
    }
}

public enum AccessCheck {
    /// What an agent may set on a to-do it may update. When it was completed and by whom is stamped by the server, never claimed.
    static let todoFields: Set<String> = ["title", "notes", "when", "deadline", "checklist", "tags", "repeat", "priority", "area", "project", "heading", focus]
    /// How an agent says how a to-do is going: one line, what it needs to know, and the note it made. `reply` is mine: it may
    /// only clear it, with the next question. Only on one it made or was given.
    static let workFields: Set<String> = ["progress", "question", "result", "reply", "needsYou"]
    private static let askFields: Set<String> = ["question", "reply", "needsYou"]
    /// What's first in my Today is mine to say, so it takes being allowed to change mine, on an agent's own to-dos as well.
    private static let focus = "focus"
    public static let maxProgressBytes = 300, maxQuestionBytes = 4000
    static let projectFields: Set<String> = ["title", "notes", "when", "deadline"]
    /// Fields an agent may give a to-do or note it makes: those it may change later, and what makes it what it is.
    static let newTodoFields = todoFields.union(workFields).union(["state", "assignee"]).subtracting([focus])
    static let newNoteFields = noteFields.union(["kind", Schema.body])
    /// Note fields an agent may set on a note it may update. Not `kind`: turning a note into a journal entry needs another
    /// permission. Not `published`, whatever its permissions: agents can't publish, or say that something was.
    static let noteFields: Set<String> = ["title", "area", "project", Schema.folder, "readAt"]

    /// The field an agent has written too much in, unless it had as much already.
    private static func longText(in op: Op, existing: ExistingRecord?) -> String? {
        let written: Fields = switch op.kind {
        case .create(let f), .set(let f): f
        case .noteEdit(_, let body, _): [Schema.body: .string(body)]
        default: [:]
        }
        return written.keys.sorted().first { key in
            let size = bytes(written[key])
            return size > AgentLimits.maxTextBytes && size > bytes(existing?.fields[key])
        }
    }

    /// About what a value takes as JSON.
    private static func bytes(_ value: Value?) -> Int {
        switch value {
        case .string(let s)?: s.utf8.count
        case .array(let a)?: a.reduce(0) { $0 + 3 + bytes($1) }
        case .object(let o)?: o.reduce(0) { $0 + 6 + $1.key.utf8.count + bytes($1.value) }
        case nil: 0
        default: 5
        }
    }

    static func tooLong(_ field: String) -> OpError { .invalid("\(field) is too long: agents can write at most \(AgentLimits.maxTextBytes >> 10) KB") }

    /// Checks what an agent's edit made of a note's text: merged, many short ones could make a long one.
    public static func checkMerged(_ body: String, was: String) throws(OpError) {
        if body.utf8.count > max(AgentLimits.maxTextBytes, was.utf8.count) { throw tooLong(Schema.body) }
    }

    /// What goes with completing a to-do: the note it made, and that nobody has to answer what was asked.
    static let completeFields: Set<String> = ["state", "result", "question", "needsYou"]

    private static func completes(_ f: Fields) -> Bool {
        f["state"] == "completed" && f.keys.allSatisfy(completeFields.contains) && f["question"]?.isNull ?? true && f["needsYou"]?.bool != true
    }

    /// Whose a record is when it's to be changed or deleted. What an agent made is mine once I've changed it, and another
    /// agent's while that one has it. Something given to it stays whoever's it was: working on it is another matter.
    private static func changes(_ r: ExistingRecord, _ agent: AgentPolicy) -> Permission.Owner {
        guard let maker = r.createdBy.agentName else { return .yours }
        if let other = r.fields["assignee"]?.string, !other.isEmpty, other != agent.name { return .others }
        if r.changedByOwner { return .yours }
        return maker == agent.name ? .own : .others
    }

    /// The permissions an op takes, beyond those its fields rule out.
    private static func needed(_ op: Op, _ agent: AgentPolicy, _ existing: ExistingRecord) -> Set<Permission> {
        let owner = changes(existing, agent), isGiven = existing.fields["assignee"]?.string == agent.name
        switch (op.record.type, op.kind) {
        case (.todo, .set(let f)):
            var out: Set<Permission> = []
            // It may say that it's done with what it made, though I've changed that since.
            let finishes = isGiven || owner == .yours && existing.createdBy.agentName == agent.name
            if f["state"] != nil { out.insert(.complete(finishes ? .own : owner)) }
            if f.keys.contains(where: { todoFields.contains($0) && $0 != focus }) { out.insert(.update(.todos, isGiven ? .own : owner)) }
            if f[focus] != nil { out.insert(.update(.todos, .yours)) }
            return out
        case (.todo, .delete): return [.delete(.todos, owner)]
        case (.note, .set), (.note, .noteEdit), (.note, .delete):
            let isJournal = NoteKind.isJournal(existing.fields["kind"]?.string), edits = op.kind != .delete
            // What I've written in an entry of its doesn't make that mine, but would go with it.
            if isJournal, edits, existing.createdBy.agentName == agent.name { return [.update(.journal, .own)] }
            return Permission(edits ? .update : .delete, isJournal ? .journal : .notes, owner).map { [$0] } ?? []
        default: return []
        }
    }

    /// Whether an op changes what's neither the agent's own nor given to it. An edit of a note's text isn't counted: each is kept,
    /// for me to look over.
    public static func changesMine(_ op: Op, agent: AgentPolicy, existing: ExistingRecord?) -> Bool {
        guard let existing else { return false }
        if case .noteEdit = op.kind { return false }
        return needed(op, agent, existing).contains { permission in
            switch permission {
            case .update(_, let owner), .complete(let owner), .delete(_, let owner): owner != .own
            case .create, .read, .ask: false
            }
        }
    }

    private static func checkWork(_ f: Fields, _ p: Set<Permission>) throws(OpError) {
        if let question = f["question"]?.string {
            guard p.contains(.ask) else { throw .forbidden("can't ask the owner") }
            if question.utf8.count > maxQuestionBytes { throw .invalid("question is too long") }
        }
        if let progress = f["progress"]?.string, progress.utf8.count > maxProgressBytes || progress.contains(where: \.isNewline) {
            throw .invalid("progress must be one short line")
        }
        if f["reply"].map({ !$0.isNull }) ?? false { throw .forbidden("the reply is the owner's to write") }
        if f["needsYou"]?.bool == true, !p.contains(.ask) { throw .forbidden("can't flag Needs you") }
    }

    /// How often a to-do comes round is an agent's to set where its dates are. The time it reminds me at isn't: that stays
    /// what it was, or none.
    private static func checkRepeat(_ f: Fields, _ existing: ExistingRecord?) throws(OpError) {
        guard let rule = f["repeat"], case .object(let new) = rule else {
            if let value = f["repeat"], !value.isNull { throw .invalid("repeat must be a rule") }
            return
        }
        if let problem = Schema.checkRepeat(rule) { throw .invalid(problem) }
        let had: Value = if case .object(let old)? = existing?.fields["repeat"] { old["reminder"] ?? .null } else { .null }
        guard new["reminder"] ?? .null == had else { throw .forbidden("only the owner can set the time a to-do reminds them") }
    }

    /// Decides whether an agent may apply an operation. `placement` is where the record is (or would be) filed.
    /// - Parameter makesNextCopy: whether what checks this also makes a repeating to-do's next copy. Completed where nothing
    ///   does, there'd be none.
    public static func check(_ op: Op, agent: AgentPolicy, existing: ExistingRecord?, placement: Scope.Placement, makesNextCopy: Bool = false) throws(OpError) {
        guard !agent.revoked else { throw .forbidden("key revoked") }
        guard !agent.paused else { throw .agentPaused }
        guard agent.scope.contains(placement) else { throw .outOfScope }
        let p = agent.permissions
        let madeIt = existing.map { $0.createdBy.agentName == agent.name } ?? false
        if case .create = op.kind, existing != nil { throw .forbidden("that record already exists") }
        if let tooLong = longText(in: op, existing: existing) { throw Self.tooLong(tooLong) }

        switch (op.record.type, op.kind) {
        case (_, .purge):
            // Deleting for good can't be undone or reviewed, so it's only ever mine.
            throw .forbidden("agents can't delete things for good")

        case (.todo, .create(let f)):
            // One that needs me is a way of notifying me.
            guard p.contains(.create(.todos)) || p.contains(.ask) && f["needsYou"]?.bool == true else { throw .forbidden("can't create to-dos") }
            if f.keys.contains(where: Schema.placementFields.contains) { throw .forbidden("agents can't place items in my lists") }
            if f["assignee"].map({ !$0.isNull }) ?? false { throw .forbidden("agents can't assign to-dos") }
            for key in f.keys.sorted() where !newTodoFields.contains(key) { throw .forbidden("agents can't set \(key)") }
            try checkWork(f, p)
            try checkRepeat(f, nil)
            switch (f["state"]?.string, f["needsYou"]?.bool ?? false) {
            case ("suggested", false), ("open", _): break
            default: throw .forbidden("agent to-dos start open, or as suggestions")
            }

        case (.todo, .set(let f)):
            guard let existing, !existing.deleted else { throw .notFound }
            try checkChange(f, op, agent, existing, makesNextCopy: makesNextCopy)

        case (.todo, .delete):
            guard let existing, !existing.deleted else { throw .notFound }
            guard needed(op, agent, existing).isSubset(of: p) else { throw .forbidden("can't delete \(whose(changes(existing, agent))) to-dos") }

        case (.project, .create(let f)), (.heading, .create(let f)):
            guard p.contains(.create(.todos)) else { throw .forbidden("can't create projects") }
            if f.keys.contains(where: Schema.placementFields.contains) { throw .forbidden("agents can't place items in my lists") }
            let allowed = op.record.type == .project ? projectFields.union(["area", "status"]) : ["title", "project"]
            for key in f.keys.sorted() where !allowed.contains(key) { throw .forbidden("agents can't set \(key)") }
            if let status = f["status"], status != "open" { throw .forbidden("agents can't finish projects") }

        case (.project, .set(let f)), (.heading, .set(let f)):
            guard let existing, !existing.deleted else { throw .notFound }
            guard madeIt, p.contains(.update(.todos, .own)) else { throw .forbidden("only projects it made") }
            guard !existing.changedByOwner else { throw .forbidden("that project is the owner's now") }
            let allowed = op.record.type == .project ? projectFields : ["title"]
            for key in f.keys.sorted() where !allowed.contains(key) { throw .forbidden("agents can't change \(key)") }

        case (.note, .create(let f)):
            if f.keys.contains(where: Schema.placementFields.contains) { throw .forbidden("agents can't place items in my lists") }
            for key in f.keys.sorted() where !newNoteFields.contains(key) { throw .forbidden("agents can't set \(key)") }
            switch f["kind"]?.string {
            case NoteKind.journal.rawValue: guard p.contains(.create(.journal)) else { throw .forbidden("can't write the journal") }
            case NoteKind.note.rawValue: guard p.contains(.create(.notes)) else { throw .forbidden("can't create notes") }
            case let kind: throw .forbidden("agents can't write \(kind ?? "that") notes")
            }

        case (.note, .noteEdit), (.note, .set), (.note, .delete):
            // Editing a deleted note would bring it back, and agents can't restore things.
            guard let existing, !existing.deleted else { throw .notFound }
            let needed = needed(op, agent, existing)
            guard !needed.isEmpty else { throw .forbidden("agents can only change their own journal entries, and can't delete one the owner has written in") }
            guard needed.isSubset(of: p) else { throw .forbidden("can't \(op.kind == .delete ? "delete" : "change") \(whose(changes(existing, agent))) notes") }
            if case .set(let f) = op.kind { for key in f.keys.sorted() where !noteFields.contains(key) { throw .forbidden("agents can't change \(key)") } }

        default:
            throw .forbidden("agents can't do that")
        }
    }

    private static func whose(_ owner: Permission.Owner) -> String {
        switch owner {
        case .own: "its own"
        case .yours: "the owner's"
        case .others: "other agents'"
        }
    }

    private static func checkChange(_ f: Fields, _ op: Op, _ agent: AgentPolicy, _ existing: ExistingRecord, makesNextCopy: Bool) throws(OpError) {
        let p = agent.permissions, was = existing.fields["state"]?.string
        let isGiven = existing.fields["assignee"]?.string == agent.name, owner = changes(existing, agent)
        for key in f.keys.sorted() where !todoFields.contains(key) && !workFields.contains(key) && key != "state" { throw .forbidden("agents can't change \(key)") }
        for permission in needed(op, agent, existing).sorted(by: { $0.rawValue < $1.rawValue }) where !p.contains(permission) {
            throw .forbidden(f["state"] != nil && permission.rawValue.hasPrefix("complete") ? "can't complete \(whose(owner)) to-dos" : "can't change \(f[focus] != nil && owner == .own ? "the owner's" : whose(owner)) to-dos")
        }
        // How it's going is said by whoever has it, and goes with completing any.
        if !isGiven, owner == .others || existing.createdBy.agentName != agent.name {
            guard f.keys.allSatisfy({ !workFields.contains($0) }) || completes(f) else { throw .forbidden("only to-dos it made or was given") }
        } else if f.keys.contains(where: workFields.contains), !completes(f) {
            let asks = p.contains(.ask) && f.keys.allSatisfy(askFields.contains)
            guard asks || !p.isDisjoint(with: [.update(.todos, .own), .complete(.own)]) else { throw .forbidden("can't change to-dos") }
        }
        try checkWork(f, p)
        guard !["canceled", "dismissed"].contains(was) else { throw .forbidden("the owner has dropped that to-do") }
        if let state = f["state"] {
            guard state == "completed" else { throw .forbidden("agents can only complete to-dos") }
            // One that isn't accepted yet is only whoever's suggested it to finish.
            guard was != "suggested" || owner == .own || isGiven else { throw .forbidden("only open to-dos can be completed") }
            if !makesNextCopy, !(existing.fields["repeat"] ?? .null).isNull { throw .forbidden("it repeats, so only the owner can complete it") }
        }
        if was == "completed" {
            if owner != .own, !isGiven, f["state"] != nil, let result = existing.fields["result"], !result.isNull { throw .forbidden("it's done, with a note already") }
            // The next copy is made as it's completed.
            if f["repeat"].map({ !$0.isNull }) ?? false { throw .forbidden("it's done, so it can't repeat") }
        }
        if f[focus]?.bool == true, was != "open" { throw .forbidden("only an open to-do can be in Focus") }
        // A reminder is at a time on that day, which an agent can't move along with it.
        if let day = f["when"], day != existing.fields["when"] ?? .null, !(existing.fields["reminder"] ?? .null).isNull { throw .forbidden("it has a reminder, so only the owner can change its day") }
        try checkRepeat(f, existing)
    }
}

/// Two to-dos called the same in the same list.
public enum SameTodo {
    /// What a new one says that the one that's there doesn't. Nothing: it's the same to-do again.
    public static func adds(_ new: Fields, to there: Fields) -> [String] {
        func titles(_ v: Value?) -> [String] {
            if case .array(let items)? = v { items.compactMap { if case .object(let o) = $0 { o["title"]?.string } else { $0.string } } } else { [] }
        }
        return ["notes", "when", "deadline", "checklist", "tags", "repeat", "priority"].filter { key in
            guard let v = new[key], !v.isNull, v != "", !(key == "when" && v == "anytime") else { return false }
            if key == "checklist" || key == "tags" { return !Set(titles(v)).isSubset(of: titles(there[key])) }
            return v != there[key]
        }
    }
}
