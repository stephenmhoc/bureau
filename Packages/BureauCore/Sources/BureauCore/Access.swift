import Foundation

/// What an agent may do. Checked on every operation by the server, never only in a client.
public enum Permission: String, Codable, Sendable, CaseIterable {
    case readTodos = "read_todos"
    case readNotes = "read_notes"
    case readJournal = "read_journal"
    case suggestTodos = "suggest_todos"
    case flagNeedsYou = "flag_needs_you"
    case completeTodos = "complete_todos"
    case writeNotes = "write_notes"
    case editMyNotes = "edit_my_notes"
    case writeJournal = "write_journal"
    case publish
    /// Add to-dos, projects and headings straight to my lists, under its own name.
    case addTodos = "add_todos"
    /// Date, tag and file any of my to-dos. Never complete, reword, reorder or delete them.
    case tidyLists = "tidy_lists"
    /// Reword, date and tag any of my to-dos, and change their notes and checklists. Never complete, file, reorder or delete them.
    case editMyTodos = "edit_my_todos"
    /// Complete any of my to-dos, and move any of them, and of my notes, to the Trash. Never delete them for good, and never what's
    /// in the journal.
    case completeDeleteMine = "complete_delete_mine"

    /// Those an app or CLI from before 0.5 knows. It can't read an answer that names another, so the rest go apart.
    static let original: Set<Permission> = [.readTodos, .readNotes, .readJournal, .suggestTodos, .flagNeedsYou, .completeTodos, .writeNotes, .editMyNotes, .writeJournal, .publish]
    /// Any of these lets an agent work on a to-do that's its own, or was given to it.
    public static let workOnTodos: Set<Permission> = [.suggestTodos, .addTodos, .flagNeedsYou, .completeTodos]
}

public extension KeyedDecodingContainer {
    /// Permissions as `encode(permissions:)` writes them. One this version doesn't know is left out.
    func decodePermissions(_ key: Key, more: Key) throws -> [Permission] {
        try (decode([String].self, forKey: key) + (decodeIfPresent([String].self, forKey: more) ?? [])).compactMap(Permission.init(rawValue:))
    }
}

public extension KeyedEncodingContainer {
    mutating func encode(permissions: some Sequence<Permission>, _ key: Key, more: Key) throws {
        let all = Array(permissions), later = all.filter { !Permission.original.contains($0) }
        try encode(all.filter(Permission.original.contains).map(\.rawValue), forKey: key)
        if !later.isEmpty { try encode(later.map(\.rawValue), forKey: more) }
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
    /// Times it dates, tags or files a to-do that's neither its own nor given to it.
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
}

/// The parts of an existing record that permission checks need.
public struct ExistingRecord: Sendable {
    public var fields: Fields
    public var createdBy: Actor
    public var deleted: Bool
    /// It's no longer only its agent's. A to-do: someone other than the agent that made it, or a job of the server's, has
    /// changed it: accepted it, say. A note: I've changed its title or text.
    public var changedByOthers: Bool
    public init(fields: Fields, createdBy: Actor, deleted: Bool, changedByOthers: Bool = false) {
        self.fields = fields
        self.createdBy = createdBy
        self.deleted = deleted
        self.changedByOthers = changedByOthers
    }
}

public enum AccessCheck {
    /// Agent-writable to-do fields on a to-do it made or was assigned.
    /// Completion time and attribution are stamped by the server, never claimed by an agent.
    static let agentTodoFields = agentWorkFields.union(["title", "notes", "when", "deadline", "checklist", "tags", "state", "needsYou", "repeat"])
    /// How an agent says how a to-do is going: one line, what it needs to know, and the note it made. `reply` is mine: it may
    /// only clear it, with the next question.
    static let agentWorkFields: Set<String> = ["progress", "question", "result", "reply"]
    /// What's first in my Today is mine to say, so it takes one of the next two, on an agent's own to-dos as well.
    private static let focus = "focus"
    /// What `tidyLists` allows on any of my to-dos.
    static let tidyFields: Set<String> = ["when", "deadline", "tags", "area", "project", "heading", "repeat", focus]
    /// And what `editMyTodos` does.
    static let editFields: Set<String> = ["title", "notes", "when", "deadline", "checklist", "tags", "repeat", focus]
    public static let maxProgressBytes = 300, maxQuestionBytes = 4000
    static let agentProjectFields: Set<String> = ["title", "notes", "when", "deadline"]
    /// Fields an agent may give a to-do or note it makes: those it may change later, and what makes it what it is.
    static let agentNewTodoFields = agentTodoFields.union(["area", "project", "heading", "assignee"])
    static let agentNewNoteFields = agentNoteFields.union(["kind", Schema.body])
    /// Note fields an agent may set on a note it wrote. Not `kind`: turning a note into a journal entry needs its own
    /// permission. Not `published`, whatever its permissions: agents can't publish, or say that something was.
    static let agentNoteFields: Set<String> = ["title", "area", "project", Schema.folder, "readAt"]

    private static let ownersNote = "the owner has changed this note, so it's theirs now, and agents can't rename, move or delete it"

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

    /// What goes with completing one of my to-dos: the note it made, and that nobody has to answer what was asked.
    static let completeFields: Set<String> = ["state", "result", "question", "needsYou"]

    /// Whether an op changes what's neither the agent's own nor given to it, as `tidyLists`, `editMyTodos` and `completeDeleteMine`
    /// allow. An edit of a note's text isn't one: each is kept, for me to look over.
    public static func changesMine(_ op: Op, agent: AgentPolicy, existing: ExistingRecord?) -> Bool {
        guard let existing else { return false }
        let p = agent.permissions, isIts = existing.createdBy.agentName == agent.name && !existing.changedByOthers
        switch (op.record.type, op.kind) {
        case (.todo, .set(let f)):
            let allowed = (p.contains(.tidyLists) ? tidyFields : []).union(p.contains(.editMyTodos) ? editFields : [])
            guard f.keys.allSatisfy(allowed.contains) || completes(f) && p.contains(.completeDeleteMine) else { return false }
            guard f.keys.allSatisfy(agentTodoFields.contains) else { return true }
            return !isIts && existing.fields["assignee"]?.string != agent.name
        case (.todo, .delete): return p.contains(.completeDeleteMine) && !isIts
        case (.note, .delete): return p.contains(.completeDeleteMine) && !isIts && !isJournal(existing)
        default: return false
        }
    }

    private static func completes(_ f: Fields) -> Bool {
        f["state"] == "completed" && f.keys.allSatisfy(completeFields.contains) && f["question"]?.isNull ?? true && f["needsYou"]?.bool != true
    }

    private static func isJournal(_ r: ExistingRecord?) -> Bool {
        [NoteKind.journal.rawValue, NoteKind.nightlyNote.rawValue].contains(r?.fields["kind"]?.string ?? "")
    }

    private static func checkWork(_ f: Fields, _ p: Set<Permission>) throws(OpError) {
        if let question = f["question"]?.string {
            guard p.contains(.flagNeedsYou) else { throw .forbidden("can't ask the owner") }
            if question.utf8.count > maxQuestionBytes { throw .invalid("question is too long") }
        }
        if let progress = f["progress"]?.string, progress.utf8.count > maxProgressBytes || progress.contains(where: \.isNewline) {
            throw .invalid("progress must be one short line")
        }
        if f["reply"].map({ !$0.isNull }) ?? false { throw .forbidden("the reply is the owner's to write") }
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
        let isJournal = isJournal(existing)

        switch (op.record.type, op.kind) {
        case (_, .purge):
            // Deleting for good can't be undone or reviewed, so it's only ever mine.
            throw .forbidden("agents can't delete things for good")

        case (.todo, .create(let f)):
            guard !p.isDisjoint(with: [.suggestTodos, .addTodos, .flagNeedsYou]) else { throw .forbidden("can't add to-dos") }
            if f.keys.contains(where: Schema.placementFields.contains) { throw .forbidden("agents can't place items in my lists") }
            if f["assignee"].map({ !$0.isNull }) ?? false { throw .forbidden("agents can't assign to-dos") }
            for key in f.keys.sorted() where !agentNewTodoFields.contains(key) { throw .forbidden("agents can't set \(key)") }
            try checkWork(f, p)
            try checkRepeat(f, nil)
            let needsYou = f["needsYou"]?.bool ?? false
            switch (f["state"]?.string, needsYou) {
            case ("suggested", false):
                guard !p.isDisjoint(with: [.suggestTodos, .addTodos]) else { throw .forbidden("can't suggest to-dos") }
            case ("open", false):
                guard p.contains(.addTodos) else { throw .forbidden("agent to-dos start as suggestions, or as Needs you") }
            case ("open", true):
                guard p.contains(.flagNeedsYou) else { throw .forbidden("can't flag Needs you") }
            default:
                throw .forbidden("agent to-dos start as suggestions, or as Needs you")
            }

        case (.todo, .set(let f)):
            guard let existing, !existing.deleted else { throw .notFound }
            let assigned = existing.fields["assignee"]?.string == agent.name
            if changesMine(op, agent: agent, existing: existing) {
                if f["state"] != nil {
                    guard ["open", "completed"].contains(existing.fields["state"]?.string) else { throw .forbidden("only open to-dos can be completed") }
                    if existing.fields["state"] == "completed", let was = existing.fields["result"], !was.isNull { throw .forbidden("it's done, with a note already") }
                    if !makesNextCopy, !(existing.fields["repeat"] ?? .null).isNull { throw .forbidden("it repeats, so only the owner can complete it") }
                } else if p.contains(.editMyTodos), f.keys.allSatisfy(editFields.contains) {
                    guard !["canceled", "dismissed"].contains(existing.fields["state"]?.string) else { throw .forbidden("the owner has dropped that to-do") }
                    // The next copy is made as it's completed.
                    if existing.fields["state"] == "completed", f["repeat"].map({ !$0.isNull }) ?? false { throw .forbidden("it's done, so it can't repeat") }
                } else {
                    guard existing.fields["state"] == "open" else { throw .forbidden("only open to-dos can be tidied") }
                }
                if f[focus]?.bool == true, existing.fields["state"] != "open" { throw .forbidden("only an open to-do can be in Focus") }
                // A reminder is at a time on that day, which an agent can't move along with it.
                if let day = f["when"], day != existing.fields["when"] ?? .null, !(existing.fields["reminder"] ?? .null).isNull { throw .forbidden("it has a reminder, so only the owner can change its day") }
                try checkRepeat(f, existing)
                return
            }
            guard madeIt || assigned else { throw .forbidden("only to-dos it made or was assigned") }
            // Its key may have been replaced by one that only reads.
            guard !p.isDisjoint(with: Permission.workOnTodos) || p.contains(.editMyTodos) && f.keys.allSatisfy(editFields.contains)
                || p.contains(.completeDeleteMine) && completes(f) else { throw .forbidden("can't change to-dos") }
            // One that leaves Today leaves Focus, whatever else is said with it.
            let clearsFocus = f[focus] == false && !p.isDisjoint(with: [.tidyLists, .editMyTodos])
            for key in f.keys where !agentTodoFields.contains(key) && !(key == focus && clearsFocus) { throw .forbidden("agents can't change \(key)") }
            try checkWork(f, p)
            try checkRepeat(f, existing)
            guard !["canceled", "dismissed"].contains(existing.fields["state"]?.string) else { throw .forbidden("the owner has dropped that to-do") }
            if !assigned, let other = existing.fields["assignee"]?.string, !other.isEmpty { throw .forbidden("that to-do is another agent's now") }
            if f["state"] != nil, !makesNextCopy, !(existing.fields["repeat"] ?? .null).isNull { throw .forbidden("it repeats, so only the owner can complete it") }
            // What it suggested is mine once I've accepted or changed it. It may still say it's done, or flag it.
            if existing.changedByOthers, !assigned {
                guard f.keys.allSatisfy(agentWorkFields.union(["state", "needsYou"]).contains) else { throw .forbidden("that to-do is the owner's now") }
                if f["needsYou"] != nil, !p.contains(.flagNeedsYou) { throw .forbidden("can't flag Needs you") }
            }
            if let state = f["state"]?.string {
                guard state == "completed", !p.isDisjoint(with: [.completeTodos, .completeDeleteMine]) else { throw .forbidden("agents can only complete to-dos") }
            }
            if f["needsYou"]?.bool == true, !p.contains(.flagNeedsYou) { throw .forbidden("can't flag Needs you") }

        case (.todo, .delete) where existing?.deleted ?? true, (.note, .set) where existing?.deleted ?? true, (.note, .delete) where existing?.deleted ?? true:
            throw .notFound

        case (.todo, .delete) where p.contains(.completeDeleteMine), (.note, .delete) where p.contains(.completeDeleteMine) && !isJournal:
            break

        case (.todo, .delete):
            guard madeIt, !p.isDisjoint(with: [.suggestTodos, .addTodos, .flagNeedsYou]) else { throw .forbidden("only to-dos it made") }
            guard existing?.changedByOthers != true else { throw .forbidden("that to-do is the owner's now") }

        case (.project, .create(let f)), (.heading, .create(let f)):
            guard p.contains(.addTodos) else { throw .forbidden("can't add projects") }
            if f.keys.contains(where: Schema.placementFields.contains) { throw .forbidden("agents can't place items in my lists") }
            let allowed = op.record.type == .project ? agentProjectFields.union(["area", "status"]) : ["title", "project"]
            for key in f.keys.sorted() where !allowed.contains(key) { throw .forbidden("agents can't set \(key)") }
            if let status = f["status"], status != "open" { throw .forbidden("agents can't finish projects") }

        case (.project, .set(let f)), (.heading, .set(let f)):
            guard let existing, !existing.deleted else { throw .notFound }
            guard madeIt, p.contains(.addTodos) else { throw .forbidden("only projects it made") }
            guard !existing.changedByOthers else { throw .forbidden("that project is the owner's now") }
            let allowed = op.record.type == .project ? agentProjectFields : ["title"]
            for key in f.keys.sorted() where !allowed.contains(key) { throw .forbidden("agents can't change \(key)") }

        case (.note, .create(let f)):
            if f.keys.contains(where: Schema.placementFields.contains) { throw .forbidden("agents can't place items in my lists") }
            for key in f.keys.sorted() where !agentNewNoteFields.contains(key) { throw .forbidden("agents can't set \(key)") }
            let kind = f["kind"]?.string
            if kind == NoteKind.journal.rawValue {
                guard p.contains(.writeJournal) else { throw .forbidden("can't write the journal") }
            } else if kind == NoteKind.note.rawValue {
                guard p.contains(.writeNotes) else { throw .forbidden("can't write notes") }
            } else {
                throw .forbidden("agents can't write \(kind ?? "that") notes")
            }

        case (.note, .noteEdit):
            guard let existing else { throw .notFound }
            // Editing a deleted note would bring it back, and agents can't restore things.
            guard !existing.deleted else { throw .notFound }
            if isJournal {
                guard madeIt, p.contains(.writeJournal) else { throw .forbidden("agents can only edit their own journal entries") }
            } else if madeIt, existing.changedByOthers {
                guard p.contains(.editMyNotes) else { throw .forbidden("the owner has changed this note, so it's theirs now, and this agent may not edit the owner's notes") }
            } else {
                guard p.contains(madeIt ? .writeNotes : .editMyNotes) else { throw .forbidden("can't edit this note") }
            }

        case (.note, .set(let f)):
            guard madeIt, p.contains(isJournal ? .writeJournal : .writeNotes) else { throw .forbidden("only notes it wrote") }
            for key in f.keys where !agentNoteFields.contains(key) { throw .forbidden("agents can't change \(key)") }
            if !isJournal, existing?.changedByOthers == true { throw .forbidden(ownersNote) }

        case (.note, .delete):
            guard madeIt, p.contains(isJournal ? .writeJournal : .writeNotes) else { throw .forbidden("only notes it wrote") }
            // Its journal entries too: what I wrote in one would go with it.
            if existing?.changedByOthers == true { throw .forbidden(ownersNote) }

        default:
            throw .forbidden("agents can't do that")
        }
    }
}

/// Two to-dos called the same in the same list.
public enum SameTodo {
    /// What a new one says that the one that's there doesn't. Nothing: it's the same to-do again.
    public static func adds(_ new: Fields, to there: Fields) -> [String] {
        func titles(_ v: Value?) -> [String] {
            if case .array(let items)? = v { items.compactMap { if case .object(let o) = $0 { o["title"]?.string } else { $0.string } } } else { [] }
        }
        return ["notes", "when", "deadline", "checklist", "tags", "repeat"].filter { key in
            guard let v = new[key], !v.isNull, v != "", !(key == "when" && v == "anytime") else { return false }
            if key == "checklist" || key == "tags" { return !Set(titles(v)).isSubset(of: titles(there[key])) }
            return v != there[key]
        }
    }
}
