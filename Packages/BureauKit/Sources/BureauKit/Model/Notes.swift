import BureauCore
import Foundation
import Synchronization

/// A note as the views read it. Its text is changed through a `NoteSession`; the rest through `Library`.
public struct Note: Hashable, Sendable, Identifiable {
    public var id: UUID
    public private(set) var title: String
    public private(set) var body: String
    public var kind: NoteKind
    public var area: UUID?
    public var project: UUID?
    public var pinned: Bool
    /// When I read it, for journal entries.
    public var readAt: Date?
    public var tags: [String]
    public var source: String?
    public var sortKey: String
    /// Where it's published, one entry a site.
    public var published: [Publication]
    /// Marked for its area's blog.
    public var isMarkedPost: Bool
    /// The page it was written on, for a handwritten note.
    public let scan: Scan?
    public var createdBy: Actor
    public var updatedBy: Actor
    public var createdAt: Date
    /// When its title or text last changed. Pinning or moving it isn't an edit.
    public var editedAt: Date

    /// Its title and first words as lists show them, worked out once however often its row is drawn.
    private let words = NoteWords()

    public var ref: RecordRef { RecordRef(.note, id) }
    public var agentName: String? { createdBy.agentName }
    /// How many of agents' changes to its text I haven't kept or undone, and how many texts a merge set aside.
    public var unreviewed: Int
    public var conflicts: Int

    public init?(_ s: RecordState) {
        guard s.ref.type == .note, !s.deleted else { return nil }
        let f = s.fields
        id = s.ref.id
        title = f["title"]?.string ?? ""
        body = f[Schema.body]?.string ?? ""
        kind = f["kind"]?.string.flatMap(NoteKind.init(rawValue:)) ?? .note
        area = f["area"]?.string.flatMap(UUID.init(uuidString:))
        project = f["project"]?.string.flatMap(UUID.init(uuidString:))
        pinned = f["pinned"]?.bool ?? false
        readAt = f["readAt"]?.string.flatMap(ISO.date)
        tags = (f["tags"].flatMap { if case .array(let a) = $0 { a.compactMap(\.string) } else { nil } }) ?? []
        source = f["source"]?.string
        sortKey = f["sortKey"]?.string ?? ""
        published = Publication.list(f[Schema.published])
        isMarkedPost = f[Schema.post]?.bool ?? false
        scan = Scan(f[Schema.scan])
        unreviewed = Int(f[Schema.unreviewed]?.int ?? 0)
        conflicts = Int(f[Schema.conflicts]?.int ?? 0)
        createdBy = s.createdBy
        updatedBy = s.updatedBy
        createdAt = s.ref.id.madeAt ?? .distantPast
        let edited = [s.clocks["title"], s.clocks[Schema.body]].compactMap { $0?.millis }.max() ?? 0
        editedAt = edited > 0 ? Date(timeIntervalSince1970: Double(edited) / 1000) : createdAt
    }

    /// What a list calls it: its title, or else its first words.
    public var displayTitle: String { words.of(self).title }
    /// The first words of its text, without Markdown, for a row in a list.
    public var preview: String { words.of(self).preview }

    /// What its text links to.
    public var links: [UUID] { words.links(of: self) }

    /// Filed in the Inbox, an area or a project, which the journal and what I leave Nightly aren't.
    public var isFiled: Bool { kind == .note || kind == .handwritten }
    /// In no area or project, by the same rule as a to-do.
    public var inInbox: Bool { isFiled && area == nil && project == nil }
    /// For its area's blog: marked so, or published somewhere already.
    public var isPost: Bool { isFiled && (isMarkedPost || !published.isEmpty) }

    func isIn(_ list: ListID, of s: LibrarySnapshot) -> Bool {
        switch list {
        case .inbox: inInbox
        case .notes: isFiled
        case .handwritten: kind == .handwritten
        case .journal: kind == .journal
        case .area(let id): isFiled && area == id && project == nil
        case .areaNotes(let id): isFiled && s.areaID(of: self) == id
        case .areaBlog(let id): isPost && s.areaID(of: self) == id
        case .project(let id): isFiled && project == id
        default: false
        }
    }

    fileprivate var firstWords: (title: String, preview: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = Self.plainLines(body, limit: t.isEmpty ? 4 : 3)
        return t.isEmpty ? (lines.first ?? "New Note", lines.dropFirst().joined(separator: " ")) : (t, lines.joined(separator: " "))
    }

    public var isBlank: Bool {
        title.allSatisfy(\.isWhitespace) && body.allSatisfy(\.isWhitespace)
    }

    /// One line's words without its Markdown, or nil when there are none.
    public static func plainText(_ line: String) -> String? { plainLines(line, limit: 1).first }

    private static let marks: [(NSRegularExpression, String)] = [
        (#"^\s*(#{1,6} |> |[-+*] (\[[ xX]\] )?|\d+[.)] )"#, ""), (#"^\s*(```.*|[-*_]{3,}|\|?[-:| ]{3,})$"#, ""),
        (#"!\[([^\]]*)\]\([^)]*\)"#, "$1"), (#"\[([^\]]*)\]\([^)]*\)"#, "$1"), (#"(?<!\\)(?:\*\*|__|~~|`)"#, ""),
        (#"(?<![\w\\])[*_](?=\S)|(?<=[^\s\\])[*_](?!\w)"#, ""), (#"\s*(?<!\\)\|\s*"#, "  "), (#"\\([!-/:-@\[-`{-~])"#, "$1"),
    ].map { (try! NSRegularExpression(pattern: $0), $1) }

    /// The first lines that say something, with Markdown's marks taken out.
    static func plainLines(_ body: String, limit: Int) -> [String] {
        var out: [String] = []
        // Rows ask for this as they're drawn, and only ever need how a note starts.
        for line in body.prefix(4000).split(whereSeparator: \.isNewline) where out.count < limit {
            if let s = plainLine(line.prefix(400)) { out.append(s) }
        }
        return out
    }

    /// One line, however long, or nil when it has no words.
    static func plainLine(_ line: some StringProtocol) -> String? {
        var s = String(line)
        // Most lines are only words, and need none of this.
        if s.utf8.contains(where: { "#>-+*_`~[|0123456789".utf8.contains($0) }) {
            for (mark, with) in marks { s = mark.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: s.utf16.count), withTemplate: with) }
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    /// The text without its Markdown, for a search outside Bureau. Off the main thread, since it reads all it's asked for.
    public func plainBody(limit: Int) -> String {
        var out: [String] = [], count = 0
        for line in body.split(whereSeparator: \.isNewline) where count < limit {
            guard let s = Self.plainLine(line.prefix(limit)) else { continue }
            out.append(s)
            count += s.utf16.count + 1
        }
        return String(out.joined(separator: "\n").prefix(limit))
    }
}

/// What `Note.firstWords` and its links came to, kept with the note and its copies. It follows from the title and text, so it's no part of what
/// makes two notes the same.
private final class NoteWords: Hashable, Sendable {
    private let known = Mutex<(title: String, preview: String)?>(nil)
    private let linked = Mutex<[UUID]?>(nil)

    func of(_ note: Note) -> (title: String, preview: String) {
        if let known = known.withLock({ $0 }) { return known }
        let made = note.firstWords
        known.withLock { $0 = made }
        return made
    }

    func links(of note: Note) -> [UUID] {
        if let linked = linked.withLock({ $0 }) { return linked }
        let made = RecordLink.ids(in: note.body)
        linked.withLock { $0 = made }
        return made
    }

    static func == (a: NoteWords, b: NoteWords) -> Bool { true }
    func hash(into hasher: inout Hasher) {}
}

/// Two records that belong together, such as a to-do and the note about it.
public struct Link: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var from: RecordRef
    public var to: RecordRef
    /// `same` when the two say the same thing.
    public var kind: String?
    public static let same = "same"

    public init?(_ s: RecordState) {
        guard s.ref.type == .link, !s.deleted, let from = s.fields["from"]?.string.flatMap(Schema.parseRef),
              let to = s.fields["to"]?.string.flatMap(Schema.parseRef) else { return nil }
        id = s.ref.id
        (self.from, self.to, kind) = (from, to, s.fields["kind"]?.string)
    }

    func other(than ref: RecordRef) -> RecordRef? { from == ref ? to : to == ref ? from : nil }
}

/// A run of notes under one title: Pinned, Today, Previous 7 Days, a month, a year.
public struct NoteSection: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var notes: [Note]

    /// Which notes are where, for animating rows as they move but not as their words change.
    public struct Rows: Hashable, Sendable { let section: String, notes: [UUID] }
    public init(id: String, title: String, notes: [Note]) { (self.id, self.title, self.notes) = (id, title, notes) }

    public var rows: Rows { Rows(section: id, notes: notes.map(\.id)) }
}

public extension LibrarySnapshot {
    /// Where a to-do made from a note goes: beside it.
    func todoPlace(beside n: Note) -> TodoPlacement { n.project.map { .project($0) } ?? area(n.area).map { .area($0.id) } ?? .inbox }
}

/// Where a new note goes, or an old one moves to: a project, an area, or with neither the Inbox.
public struct NotePlace: Hashable, Sendable {
    public var area: UUID?
    public var project: UUID?
    public init(area: UUID? = nil, project: UUID? = nil) { (self.area, self.project) = (area, project) }

    /// The place a list stands for: an area or project, or else the Inbox.
    public init(_ list: ListID) {
        if case .project(let id) = list { self.init(project: id) } else { self.init(area: list.area) }
    }

    public var isInbox: Bool { self == NotePlace() }
}

public extension LibrarySnapshot {
    /// The notes a list holds, most recently edited first. All Notes leaves out the journal, which is its own place.
    func notes(in list: ListID) -> [Note] {
        let found = notes.filter { $0.isIn(list, of: self) }
        return list == .journal ? found.sorted { $0.createdAt > $1.createdAt } : found
    }

    /// For a sidebar, which only says how many or whether there are any.
    func noteCount(in list: ListID) -> Int { notes.count { $0.isIn(list, of: self) } }
    func hasNotes(in list: ListID) -> Bool { notes.contains { $0.isIn(list, of: self) } }

    /// A list's notes as its page shows them under its to-dos: in the Inbox, what agents wrote is apart from my own.
    func notesUnderTodos(in list: ListID) -> [NoteSection] {
        let all = notes(in: list), agents = list == .inbox ? all.filter { $0.agentName != nil } : []
        let mine = agents.isEmpty ? all : all.filter { $0.agentName == nil }
        return [NoteSection(id: "notes", title: "Notes", notes: mine), NoteSection(id: "agents", title: "Notes From Agents", notes: agents)].filter { !$0.notes.isEmpty }
    }
    var hasUnreadJournal: Bool { notes.contains { $0.kind == .journal && $0.readAt == nil } }

    /// Pinned notes, which Today shows too.
    var pinnedNotes: [Note] { notes(in: .notes).filter(\.pinned).sorted { ($0.sortKey, $0.id.uuidString) < ($1.sortKey, $1.id.uuidString) } }

    /// Notes grouped by when they were edited, as Apple Notes does: Pinned first, then Today, Yesterday, and so on back.
    /// - Parameter order: how I've chosen to see the list. The journal is always by day.
    func noteSections(in list: ListID, today: Day, calendar: Calendar = .current, order: NoteOrder = NoteOrder()) -> [NoteSection] {
        noteSections(of: notes(in: list), in: list, today: today, calendar: calendar, order: order)
    }

    internal func noteSections(of all: [Note], in list: ListID, today: Day, calendar: Calendar, order: NoteOrder) -> [NoteSection] {
        let isJournal = list == .journal
        if !isJournal, order.by == .notebook { return notebooks(all, calendar) }
        let all = isJournal || order.by != .created ? all : all.map { ($0, $0.written(calendar)) }.sorted { a, b in
            // Pages of one day, the last written first, as notes are.
            if a.1 != b.1 { return a.1 > b.1 }
            let x = a.0.scan?.page ?? 0, y = b.0.scan?.page ?? 0
            return x != y ? x > y : a.0.id.uuidString > b.0.id.uuidString
        }.map(\.0)
        let pinned = isJournal ? [] : all.filter(\.pinned)
        var out = pinned.isEmpty ? [] : [NoteSection(id: "pinned", title: "Pinned", notes: pinned)]
        if !isJournal, !order.isGrouped {
            let rest = all.filter { !$0.pinned }
            return rest.isEmpty ? out : out + [NoteSection(id: "notes", title: pinned.isEmpty ? "" : "Notes", notes: rest)]
        }
        let month = DateFormatter()
        month.calendar = calendar
        month.timeZone = calendar.timeZone
        month.dateFormat = "LLLL"
        // Newest first, so most notes are in the group of the one before, which a date tells without the calendar.
        var start = Date.distantFuture
        for note in all where list == .journal || !note.pinned {
            let date = note.date(in: list, by: order, calendar: calendar)
            if date >= start, !out.isEmpty { out[out.count - 1].notes.append(note); continue }
            let day = Day(date, calendar: calendar), ago = day.days(until: today, calendar: calendar)
            let (id, title) = switch ago {
            case ...0: ("today", "Today")
            case 1: ("yesterday", "Yesterday")
            case 2...7: ("week", "Previous 7 Days")
            case 8...30: ("month", "Previous 30 Days")
            case _ where day.year == today.year: ("\(day.year)-\(day.month)", month.string(from: date))
            default: ("\(day.year)", "\(day.year)")
            }
            start = switch id {
            case "today": today.date(calendar: calendar)
            case "yesterday": today.adding(days: -1, calendar: calendar).date(calendar: calendar)
            case "week": today.adding(days: -7, calendar: calendar).date(calendar: calendar)
            case "month": today.adding(days: -30, calendar: calendar).date(calendar: calendar)
            default: calendar.dateInterval(of: day.year == today.year ? .month : .year, for: date)?.start ?? .distantFuture
            }
            if let i = out.firstIndex(where: { $0.id == id }) { out[i].notes.append(note) } else {
                out.append(NoteSection(id: id, title: title, notes: [note]))
            }
        }
        return out
    }

    /// Pinned pages, then each notebook with its pages in order, the one written in last first.
    private func notebooks(_ all: [Note], _ calendar: Calendar) -> [NoteSection] {
        let pinned = all.filter(\.pinned), rest = all.filter { !$0.pinned }
        let books: [[String]: [Note]] = Dictionary(grouping: rest) { $0.scan?.notebook ?? [] }
        let names: [String: [[String]]] = Dictionary(grouping: books.keys) { $0.last ?? "" }
        var sections: [(latest: Date, section: NoteSection)] = []
        for (key, notes) in books {
            let name = key.last ?? "", folder = key.dropLast().joined(separator: " › ")
            // Only two of one name need telling apart.
            let isShared = names[name, default: []].count > 1 && !folder.isEmpty
            let title = name.isEmpty ? "Other" : isShared ? "\(name) (\(folder))" : name
            let pages = notes.sorted { a, b in
                let x = a.scan?.page ?? 0, y = b.scan?.page ?? 0
                return x != y ? x < y : a.id.uuidString < b.id.uuidString
            }
            let latest = notes.map { $0.written(calendar) }.max() ?? .distantPast
            sections.append((latest, NoteSection(id: "notebook/" + key.joined(separator: "\u{1F}"), title: title, notes: pages)))
        }
        sections.sort { a, b in a.latest != b.latest ? a.latest > b.latest : a.section.id < b.section.id }
        let first = pinned.isEmpty ? [] : [NoteSection(id: "pinned", title: "Pinned", notes: pinned)]
        return first + sections.map(\.section)
    }

    /// What's linked to a record, either way round, leaving out what's gone.
    func linkedNotes(of ref: RecordRef) -> [Note] { linked(to: ref).compactMap { $0.type == .note ? note($0.id) : nil } }
    func linkedTodos(of ref: RecordRef) -> [Todo] { linked(to: ref).compactMap { $0.type == .todo ? todo($0.id) : nil } }

    private func linked(to ref: RecordRef) -> [RecordRef] {
        var seen: Set<RecordRef> = []
        return links.compactMap { $0.other(than: ref) }.filter { seen.insert($0).inserted }
    }
}

public extension Library {
    @discardableResult
    func addNote(_ title: String = "", body: String = "", tags: [String] = [], in place: NotePlace = NotePlace(), isPost: Bool = false, undo: UndoManager? = nil) -> UUID? {
        var f: Fields = ["title": .string(title), Schema.body: .string(body), "kind": .string(NoteKind.note.rawValue)]
        if let p = place.project { f["project"] = .ref(p) } else if let a = place.area { f["area"] = .ref(a) }
        if !tags.isEmpty { f["tags"] = .array(tags.map { .string($0) }) }
        f.merge(homeFields(for: .note, f)) { _, new in new }
        // A blank one can wait to be sent until something is, so one left blank can go without anyone having seen it.
        let sends = !(title + body).allSatisfy(\.isWhitespace)
        guard let id = create(.note, f, undo: undo, action: "New Note", sends: sends) else { return nil }
        // On its own, so that a server too old to know the mark refuses only that, and not the note.
        if isPost { _ = run(sends: sends) { _ = try store.perform(.set([Schema.post: true]), on: RecordRef(.note, id)) } }
        return id
    }

    /// The note's text, shared by every window showing it. Hold on to it while the note is on screen.
    func noteSession(_ id: UUID) -> NoteSession? {
        if let open = noteSessions.allObjects.first(where: { $0.id == id }) { return open }
        guard let note = snapshot.note(id) else { return nil }
        let session = NoteSession(note, in: self)
        noteSessions.add(session)
        return session
    }

    /// Writes what's been typed in every open note. Call before the app quits, goes to the background or disconnects.
    func saveNotes() { for session in noteSessions.allObjects { session.save() } }

    /// Once the choice between my version of a note and another is made, marks the server's conflict copies of mine as
    /// dealt with, so no other device asks again.
    internal func settleCopies(of texts: Set<String>, in note: RecordRef) {
        guard revisions != nil else { return }
        chosen[note, default: []].formUnion(texts)
        settleCopies()
    }

    /// Goes on with that when anything has synced: there's no copy before the server has had my version.
    internal func settleCopies(except tried: Set<RecordRef> = []) {
        guard settling == nil, let revisions else { return }
        chosen = chosen.filter { snapshot.note($0.key.id) != nil }
        let ready = chosen.filter { !tried.contains($0.key) && (try? store.isAwaitingDelivery($0.key)) == false }
        guard !ready.isEmpty else { return }
        settling = Task { [weak self] in
            for (note, texts) in ready {
                // Unreachable, it's asked again after the next sync.
                guard let copies = try? await Self.copies(of: texts, in: note, by: self?.store.actor, revisions) else { continue }
                guard let self else { return }
                self.chosen[note]?.subtract(texts)
                if self.chosen[note]?.isEmpty == true { self.chosen[note] = nil }
                if !copies.isEmpty { _ = self.run { for id in copies { try self.store.perform(.review(revision: id, decision: .keep), on: note) } } }
            }
            self?.settling = nil
            // One chosen meanwhile.
            self?.settleCopies(except: tried.union(ready.keys))
        }
    }

    private static func copies(of texts: Set<String>, in note: RecordRef, by me: Actor?, _ source: any RevisionSource) async throws -> [Int64] {
        var found: [Int64] = []
        for r in try await source.revisions(RevisionsRequest(note: note.id, limit: 200)).revisions
        where r.kind == .conflict && r.review == .unreviewed && r.actor == me {
            if texts.contains(try await source.revision(RevisionRequest(note: note.id, id: r.id)).body) { found.append(r.id) }
        }
        return found
    }

    func setPinned(_ ids: [UUID], _ pinned: Bool, undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName(pinned ? "Pin Note" : "Unpin Note") }
        for id in ids { set(RecordRef(.note, id), ["pinned": pinned ? true : .null], undo: undo) }
    }

    func moveNotes(_ ids: [UUID], to place: NotePlace, undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Move Note") }
        for id in ids {
            set(RecordRef(.note, id), ["project": place.project.map { .ref($0) } ?? .null,
                                       "area": place.project == nil ? place.area.map { .ref($0) } ?? .null : .null], undo: undo)
        }
    }

    /// Marks notes for their area's blog, or takes the mark off. One that's published stays in it.
    func setPost(_ ids: [UUID], _ isPost: Bool, undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName(isPost ? "Add to Blog" : "Remove From Blog") }
        for id in ids { set(RecordRef(.note, id), [Schema.post: isPost ? true : .null], undo: undo) }
    }

    /// Which site an area's posts go to, as a publishing site's id, which has no key in it. nil asks each time.
    func setBlog(_ site: String?, of area: UUID, undo: UndoManager? = nil) {
        set(RecordRef(.area, area), [Schema.blog: site.map { .string($0) } ?? .null], undo: undo, action: "Change Blog")
    }

    /// What to call a site this device hasn't got: `blog.example.com` for `ghost:https://blog.example.com`.
    nonisolated static func blogAddress(_ site: String) -> String {
        let address = site.split(separator: ":", maxSplits: 1).last.map(String.init) ?? site
        return URL(string: address)?.host() ?? address
    }

    /// Deletes notes to the Trash, with what was last typed in them.
    func deleteNotes(_ ids: [UUID], undo: UndoManager? = nil) {
        for session in noteSessions.allObjects where ids.contains(session.id) { session.save() }
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName(ids.count == 1 ? "Delete Note" : "Delete Notes") }
        for id in ids { delete(RecordRef(.note, id), undo: undo) }
    }

    /// Marks a journal entry read.
    func markRead(_ id: UUID) {
        guard let n = snapshot.note(id), n.kind == .journal, n.readAt == nil else { return }
        set(n.ref, ["readAt": .string(ISO.string(now()))])
    }

    @discardableResult
    func link(_ from: RecordRef, to: RecordRef, undo: UndoManager? = nil) -> UUID? {
        if let old = snapshot.links.first(where: { $0.other(than: from) == to }) { return old.id }
        let ref = RecordRef(.link, .v7())
        guard run({ try store.perform(.create(["from": .string(from.description), "to": .string(to.description)]), on: ref) }) else { return nil }
        undo?.registerUndo(withTarget: self) { $0.delete(ref, undo: undo) }
        undo?.setActionName("Link")
        return ref.id
    }

    func unlink(_ a: RecordRef, _ b: RecordRef, undo: UndoManager? = nil) {
        for l in snapshot.links where l.other(than: a) == b { delete(RecordRef(.link, l.id), undo: undo) }
        undo?.setActionName("Remove Link")
    }

    /// Notes matching every word as a prefix, best first, or by their tags. Works offline.
    func searchNotes(_ query: String, limit: Int = 100) -> [Note] {
        Array(Self.matches(query, store, snapshot, limit: limit).prefix(limit))
    }
}

extension UUID {
    /// When a version 7 id was made, which is in its first 48 bits.
    var madeAt: Date? {
        let b = uuid
        guard b.6 >> 4 == 7 else { return nil }
        let ms = [b.0, b.1, b.2, b.3, b.4, b.5].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }
}
