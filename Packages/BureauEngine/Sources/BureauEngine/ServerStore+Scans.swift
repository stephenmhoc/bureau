import BureauCore
import Foundation
import GRDB

/// A handwritten page as it is on the tablet now, for `ServerStore.bring`.
public struct ScanPage: Sendable {
    /// The notebook's and the page's own ids on the tablet. They stay when either is moved, renamed or written on.
    public var document: UUID, page: UUID
    /// Names this version of the page: its picture's hash.
    public var hash: String
    /// What it's shown as; `image` in it means nothing.
    public var from: String, name: String, folder: [String], place: Int, places: Int
    /// The day the notebook was first seen, and the day this version of the page was: `YYYY-MM-DD`.
    public var firstSeen: String, written: String?
    /// What it says, if this version has been read, and who read it.
    public var transcript: String?, reader: String

    public init(document: UUID, page: UUID, hash: String, from: String, name: String, folder: [String] = [], place: Int, places: Int,
                firstSeen: String, written: String?, transcript: String? = nil, reader: String) {
        (self.document, self.page, self.hash, self.from, self.name, self.folder) = (document, page, hash, from, name, folder)
        (self.place, self.places, self.firstSeen, self.written, self.transcript, self.reader) = (place, places, firstSeen, written, transcript, reader)
    }

    var title: String { Self.title(name, place, of: places) }
    static func title(_ name: String, _ place: Int, of places: Int) -> String { places > 1 ? "\(name), page \(place)" : name }
    var key: String { "\(document)/\(page)".lowercased() }

    /// - Parameter dated: when this version was first here with another date, as when the folder's own date for it was reset.
    func scan(image: UUID, isRead: Bool, dated: String?) -> Scan {
        var s = Scan(from: from, document: name, page: place, pages: places, written: dated ?? written, image: image)
        s.version = hash
        s.folder = folder
        s.reader = isRead ? reader : nil
        return s
    }
}

/// The page's picture, encrypted, and in the blob folder already.
public struct ScanImage: Sendable {
    public var blob: Blob.Sealed, size: Int, width: Int, height: Int
    public init(blob: Blob.Sealed, size: Int, width: Int, height: Int) { (self.blob, self.size, self.width, self.height) = (blob, size, width, height) }
}

/// What bringing a page in did. Counts, for the log.
public struct ScanChanges: Sendable, Equatable {
    public var made = 0, images = 0, texts = 0, todos = 0
    public init() {}
    public static func += (a: inout ScanChanges, b: ScanChanges) {
        a.made += b.made; a.images += b.images; a.texts += b.texts; a.todos += b.todos
    }
}

/// Brings handwritten pages in as notes, and keeps those up to date. See "reMarkable" in ARCHITECTURE.md.
///
/// Every id follows from the tablet's own ids for the page, and what the owner may change is first written with a clock from
/// before they could have. So when the database is restored from a backup, bringing the same page in again makes the same
/// records its devices still have, and whatever the owner did to those is newer.
extension ServerStore {
    static let scanJob = "remarkable", scanNode = "server"
    /// To-dos suggested from pages in one of my days, the same as an agent's standard. The rest wait for the next: they're
    /// mine, so none is dropped, but a pile of old notebooks shouldn't fill Today.
    static let scanSuggestionsADay = AgentLimits.standard.suggestions
    /// For how long after a page was written what's to do on it is suggested. Later it's done, or no longer to be done.
    static let scanSuggestedDays = 30
    /// What its suggestions are counted under. No agent can be called that.
    private static let scanUsage = "system/\(scanJob)"
    /// How long after a restore nothing is brought in, so that what devices send back, my corrections in it, comes first.
    /// Nor are any made: one a device still has may be under another id.
    @TaskLocal static var scanRestorePause: TimeInterval = 3600

    public enum ScanNeed: Sendable, Equatable { case nothing, record, image }

    /// Whether there's anything to do for a page, and whether that takes its picture.
    public func need(of page: ScanPage, now: Date = Date()) throws -> ScanNeed {
        try db.read { db in
            let row = try scanRow(page, db)
            guard let row else {
                if try wasJustRestored(now, db) || isUnsure(page, db) { return .nothing }
                guard let note = try scanFound(page, db).flatMap({ try load($0, db) }) else { return .image }
                if note.deleted { return try isWrittenOnSince(note, page, db) ? .image : .record }
                return try scanImage(page, of: note.ref, db).stored != nil ? .record : .image
            }
            guard let note = try load(row.note, db) else { return .image }
            if try wasJustRestored(now, db) { return .nothing }
            if note.deleted { return row.hash == page.hash ? .nothing : .image }
            guard row.hash == page.hash, let scan = Scan(note.fields[Schema.scan]), try !isBlobGone(scan.image, db) else { return .image }
            if let t = page.transcript, t != row.transcript { return .record }
            if page.scan(image: scan.image, isRead: row.transcript != nil, dated: scan.written) != scan { return .record }
            if row.title != page.title, row.title == note.fields["title"]?.string { return .record }
            guard row.waiting else { return .nothing }
            return try usage(of: Self.scanUsage, now: now, db).suggestions < Self.scanSuggestionsADay ? .record : .nothing
        }
    }

    /// Makes a page's note, or brings it up to date, whole or not at all. Doing it again changes nothing.
    /// - Parameter image: needed when `need` said so. Without it nothing is done that takes one.
    public func bring(_ page: ScanPage, image: ScanImage? = nil, now: Date = Date()) throws -> ScanChanges {
        try db.write { db in
            var done = ScanChanges()
            let known = try scanRow(page, db)
            var row = try known ?? ScanRow(note: scanFound(page, db) ?? scanRef(page, scanNotes(page, db).count), hash: page.hash)
            var note = try load(row.note, db)
            if try wasJustRestored(now, db) || (known == nil && isUnsure(page, db)) { return done }
            if let n = note, n.deleted {
                // I threw it away. It stays away, until I write on the page again: that's new, so it comes back with it.
                guard try known != nil || isWrittenOnSince(n, page, db) else { return try save(row, page, db, done) }
                guard known?.hash != page.hash, image != nil else { return done }
                if let known, n.purged {
                    row = ScanRow(note: scanRef(page, try scanNotes(page, db).count), hash: page.hash, todos: known.todos)
                    note = nil
                } else {
                    // Just after I deleted it, so that if I have again since, somewhere the server hasn't heard from, that holds.
                    let was = n.clocks[Schema.deleted] ?? .zero
                    note = try perform(.restore, on: n.ref, n, job: Self.scanJob, clock: after(was), now: now, db)
                }
            }

            // The picture.
            let isRewritten = known.map { $0.hash != page.hash } ?? false
            var shown = note.flatMap { Scan($0.fields[Schema.scan])?.image }
            if let s = shown, try known == nil || isRewritten || isBlobGone(s, db) { shown = nil }
            var made: (UUID, Fields)?
            if shown == nil {
                let (stored, next) = try scanImage(page, of: row.note, db)
                if let stored { shown = stored } else {
                    guard let image else { return done }
                    shown = next
                    made = (next, ["owner": .string(row.note.description), "blob": .string(image.blob.id), "key": .string(image.blob.key), "mime": "image/png",
                                   "size": .int(Int64(image.size)), "width": .int(Int64(image.width)), "height": .int(Int64(image.height))])
                }
            }
            row.hash = page.hash
            row.image = shown
            let begun = scanBegun(page, now), written = try written(page, now, db), said = page.transcript ?? row.transcript

            // The note, and its text.
            let before = row.transcript
            if note == nil {
                var fields: Fields = ["kind": .string(NoteKind.handwritten.rawValue), "title": .string(page.title), Schema.body: .string(said ?? ""),
                                      Schema.scan: page.scan(image: shown!, isRead: said != nil, dated: nil).value]
                fields["area"] = try handwrittenArea(db)
                note = try perform(.create(fields), on: row.note, nil, job: Self.scanJob, clock: begun, now: now, db)
                row.title = page.title
                done.made += 1
                if said != nil { done.texts += 1 }
                note = try touch(note!, to: written, now: now, db)
            } else {
                var fields: Fields = [:]
                let old = Scan(note!.fields[Schema.scan]), isSame = known != nil ? !isRewritten : old?.version == page.hash
                let scan = page.scan(image: shown!, isRead: said != nil, dated: isSame ? old?.written : nil).value
                if note!.fields[Schema.scan] != scan { fields[Schema.scan] = scan }
                if !fields.isEmpty { note = try perform(.set(fields), on: row.note, note, job: Self.scanJob, clock: later(note!, now), now: now, db) }
                // Until I call it something else. With a clock just after the last name's, so a name of mine from any time since is newer.
                if known != nil, row.title != page.title, note!.fields["title"]?.string == row.title {
                    note = try perform(.set(["title": .string(page.title)]), on: row.note, note, job: Self.scanJob, clock: after(note!.clocks["title"] ?? begun), now: now, db)
                    row.title = page.title
                } else if known == nil { row.title = page.title }
                if let said = page.transcript, said != row.transcript {
                    note = try merge(said, over: known == nil ? nil : row.transcript ?? "", in: note!, at: written, now: now, db)
                    done.texts += 1
                } else if isRewritten { note = try touch(note!, to: written, now: now, db) }
            }
            row.transcript = said
            if let (id, fields) = made {
                try perform(.create(fields), on: RecordRef(.attachment, id), nil, job: Self.scanJob, clock: begun, now: now, db)
                done.images += 1
            }
            // One that hasn't been read since it was written on may have some of it crossed out.
            if isRewritten, page.transcript == nil { row.waiting = false } else if let said { done.todos = try suggest(from: said, before: before, &row, page, note!, now: now, db) }
            return try save(row, page, db, done)
        }
    }

    /// The area Settings has new pages go to, or nil for the Inbox.
    private func handwrittenArea(_ db: Database) throws -> Value? {
        guard let id = try load(Schema.settings, db)?.fields[Schema.handwrittenArea]?.string.flatMap(UUID.init(uuidString:)),
              let area = try load(RecordRef(.area, id), db), !area.deleted else { return nil }
        return .ref(id)
    }

    /// Whether a deleted note that nothing is known of any more, after a restore, was of an earlier version of the page. Only if
    /// it still has a picture of one: without any there's no telling, and it stays away.
    private func isWrittenOnSince(_ note: RecordState, _ page: ScanPage, _ db: Database) throws -> Bool {
        try !note.purged && strayImage(note, db) != nil && !hasPicture(note.ref, page.hash, db)
    }

    /// Purges pictures of pages that nothing shows any more: the page was written on since, or a device sent one back after a
    /// restore. One that I've put in some text stays, with its note. Also drops what's kept of notes that were deleted for good
    /// while an older server ran. In short steps, as the daily tidy.
    public func dropOldScans(now: Date = Date()) throws {
        // Only this job makes attachments whose ids are derived, which is version 5. Everyone else's are random.
        let old = try db.read { db in
            try String.fetchAll(db, sql: """
                SELECT a.id FROM record a JOIN record n ON n.type = 'note' AND n.id = upper(substr(json_extract(a.fields, '$.owner'), 6))
                WHERE a.type = 'attachment' AND substr(a.id, 15, 1) = '5' AND json_extract(a.clocks, '$._purged') IS NULL AND json_extract(a.fields, '$.owner') LIKE 'note/%'
                    AND json_extract(n.fields, '$.scan.image') IS NOT NULL AND upper(json_extract(n.fields, '$.scan.image')) != a.id
                    AND NOT EXISTS (SELECT 1 FROM mention WHERE attachment = a.id)
                """)
        }
        if !old.isEmpty {
            let start = try currentSeq(), shown = try mentionedOutsideNotes()
            try inSteps(old.filter { !shown.contains($0) }) { id, db in
                guard let uuid = UUID(uuidString: id), let a = try load(RecordRef(.attachment, uuid), db), !a.purged,
                      let note = try a.fields["owner"]?.string.flatMap(Schema.parseRef).flatMap({ try load($0, db) }), Scan(note.fields[Schema.scan])?.image != uuid,
                      try !(Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM mention WHERE attachment = ?)", arguments: [id]) ?? true),
                      try !Self.isMentionedOutsideNotes(uuid, since: start, db) else { return }
                try purgeAttachment(a, clock: HLC(millis: UInt64(max(0, Self.millis(now))), counter: 0, node: "server"), now: now, db)
            }
        }
        try db.write { try $0.execute(sql: """
            UPDATE scan_page SET title = NULL, transcript = NULL, waiting = 0 WHERE (title IS NOT NULL OR transcript IS NOT NULL)
                AND EXISTS (SELECT 1 FROM record WHERE type = 'note' AND id = scan_page.note AND json_extract(clocks, '$._purged') IS NOT NULL)
            """) }
    }

    // MARK: Text

    /// Merges a new transcript into the note, from the last one it was given, so what I corrected or added stays. Where both
    /// changed the same lines mine stay, and the transcript is kept beside the note only if it says something the note doesn't.
    /// - Parameter base: nil when nobody knows what the note's text came from.
    private func merge(_ said: String, over base: String?, in note: RecordState, at written: HLC, now: Date, _ db: Database) throws -> RecordState {
        var note = note
        let current = note.fields[Schema.body]?.string ?? "", base = base ?? (current.isEmpty ? "" : nil)
        func edit(_ body: String, from base: String?, _ revision: Int64) throws -> RecordState {
            try perform(.noteEdit(baseRevision: revision, body: body, baseBody: base), on: note.ref, note, job: Self.scanJob, clock: written, now: now, db)
        }
        func words(_ text: String) -> Set<String> { Set(TextMerge.lines(text).map { ScanTodo.words($0) }) }
        // Lines the note has already, which I wrote there first or a device sent back after a restore, aren't put in again.
        let known = words(base ?? ""), here = words(current).subtracting(known).subtracting([""])
        let rest = TextMerge.lines(said).filter { !here.contains(ScanTodo.words($0)) }.joined()
        // Where they are in the page's order when that fits, written as I wrote them.
        if let base {
            let mine = Dictionary(TextMerge.lines(current).map { (ScanTodo.words($0), $0.filter { !$0.isNewline }) }, uniquingKeysWith: { a, _ in a })
            let aligned = TextMerge.lines(said).map { line in
                let w = ScanTodo.words(line)
                return here.contains(w) ? mine[w]! + line.filter(\.isNewline) : String(line)
            }.joined()
            func count(_ text: String) -> Int { TextMerge.lines(text).count { here.contains(ScanTodo.words($0)) } }
            let agreed = Self.adopting(current, into: base, where: Set(TextMerge.lines(aligned).map(String.init)))
            let merged = TextMerge.merge(base: agreed, current: current, incoming: aligned)
            if merged.isClean, count(merged.text) <= count(current) { return try edit(aligned, from: agreed, note.revision) }
        }
        let merged = base.map { TextMerge.merge(base: $0, current: current, incoming: rest) }
        if let merged, merged.isClean { return try edit(rest, from: base, note.revision) }
        if let merged { note = try edit(merged.text, from: current, note.revision) }
        guard !words(rest).subtracting(known).subtracting(words(merged?.text ?? current)).subtracting([""]).isEmpty else { return note }

        // Only the last one it set aside matters.
        for id in try Int64.fetchAll(db, sql: "SELECT id FROM revision WHERE note_id = ? AND kind = 'conflict' AND review = 'unreviewed' AND actor = ?",
                                     arguments: [note.ref.id.uuidString, Actor.system(job: Self.scanJob).description]) {
            let op = Op(actor: .system(job: Self.scanJob), record: note.ref, kind: .review(revision: -id, decision: .keep), clock: later(note, now))
            _ = try review(op, note, now: now, db)
            note = try load(note.ref, db) ?? note
        }
        // From a revision that never was, so the reducer leaves the text and keeps this whole.
        return try edit(said, from: nil, .max)
    }

    /// `base` with those of my changes in it that the page now says too, so that they aren't a difference any more.
    private static func adopting(_ current: String, into base: String, where said: Set<String>) -> String {
        let old = TextMerge.lines(base).map(String.init), new = TextMerge.lines(current).map(String.init)
        var removed = Set<Int>(), inserted = Set<Int>(), out: [String] = [], i = 0, j = 0
        guard let changes = TextMerge.changes(from: TextMerge.lines(base), to: TextMerge.lines(current)) else { return base }
        for c in changes { removed.formUnion(c.old); inserted.formUnion(c.new) }
        while i < old.count || j < new.count {
            var was: [String] = [], mine: [String] = []
            while removed.contains(i) || inserted.contains(j) {
                if removed.contains(i) { was.append(old[i]); i += 1 } else { mine.append(new[j]); j += 1 }
            }
            out += !mine.isEmpty && mine.allSatisfy(said.contains) ? mine : was
            if i < old.count { out.append(old[i]); i += 1; j += 1 }
        }
        return out.joined()
    }

    /// Dates a note by when its page was written on, though its text hasn't changed.
    private func touch(_ note: RecordState, to clock: HLC, now: Date, _ db: Database) throws -> RecordState {
        let body = note.fields[Schema.body]?.string ?? ""
        guard clock > note.clocks[Schema.body] ?? .zero else { return note }
        return try perform(.noteEdit(baseRevision: note.revision, body: body, baseBody: body), on: note.ref, note, job: Self.scanJob, clock: clock, now: now, db)
    }

    // MARK: To-dos

    /// Suggests what's to do on the page, each line once: not again when it's been added, turned down or deleted, nor when it's
    /// read slightly differently later. One that I have already is linked to the page instead. Returns how many it suggested.
    private func suggest(from said: String, before: String?, _ row: inout ScanRow, _ page: ScanPage, _ note: RecordState, now: Date, _ db: Database) throws -> Int {
        let items = ScanTodo.open(in: said), news = items.filter { !row.todos.contains($0.hash) }
        row.waiting = false
        guard !news.isEmpty else { return 0 }
        // Lines that aren't there any more may be there in other words.
        var gone = before.map { was in ScanTodo.open(in: was).filter { i in row.todos.contains(i.hash) && !items.contains { $0.hash == i.hash } } } ?? []
        var left = Self.scanSuggestionsADay - (try usage(of: Self.scanUsage, now: now, db).suggestions), made = 0
        let clock = scanBegun(page, now), zone = try timeZone(db), isRecent = (Scan(note.fields[Schema.scan])?.written ?? page.firstSeen) >= LocalDay.of(now - Double(Self.scanSuggestedDays) * 86_400, in: zone)
        var mine: [String: RecordRef]?
        func link(_ todo: RecordRef, kind: String?) throws { try linkScan(todo, to: note.ref, kind: kind, clock: clock, now: now, db) }
        for item in news {
            if let i = gone.firstIndex(where: item.isLike) {
                gone.remove(at: i)
                row.todos.insert(item.hash)
                continue
            }
            let ref = scanTodo(item.hash, of: note.ref)
            if let made = try load(ref, db) {
                if !made.deleted { try link(ref, kind: nil) }
            } else {
                if mine == nil { mine = try todosThatMayBeSame(since: page.written.flatMap { try day($0, in: timeZone(db)) }.map { $0 - 12 * 3600 } ?? now - 86_400, db) }
                if let same = mine![item.words] { try link(same, kind: "same") } else {
                    guard isRecent else { row.todos.insert(item.hash); continue }
                    guard left > 0 else { row.waiting = true; continue }
                    var f: Fields = ["title": .string(item.title), "state": .string(TodoState.suggested.rawValue),
                                     "source": .string("scan:\(note.ref.id.uuidString.lowercased())#\(item.hash)")]
                    // Filed with its page, so whoever sees one sees the other.
                    f.merge(Placing.home(of: note.fields) { self.current($0, db)?.fields }) { $1 }
                    try perform(.create(f), on: ref, nil, job: Self.scanJob, clock: clock, now: now, db)
                    try link(ref, kind: nil)
                    try count(Self.scanUsage, .suggestions, blocked: false, now: now, db)
                    mine![item.words] = ref
                    left -= 1
                    made += 1
                }
            }
            row.todos.insert(item.hash)
        }
        return made
    }

    /// To-dos I have, by their words: open or suggested, or done since the page was written.
    private func todosThatMayBeSame(since: Date, _ db: Database) throws -> [String: RecordRef] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, json_extract(fields, '$.title') AS title, json_extract(fields, '$.state') AS state, json_extract(fields, '$.completedAt') AS done
            FROM record WHERE type = 'todo' AND deleted = 0 AND json_extract(fields, '$.state') IN ('open', 'suggested', 'completed') ORDER BY seq
            """)
        var out: [String: RecordRef] = [:]
        for row in rows {
            guard let id = UUID(uuidString: row["id"]), let title = row["title"] as String? else { continue }
            if row["state"] == TodoState.completed.rawValue {
                guard let done = (row["done"] as String?).flatMap(Schema.date), done >= since else { continue }
            }
            out[ScanTodo.words(title)] = RecordRef(.todo, id)
        }
        return out
    }

    // MARK: Rows and ids

    struct ScanRow {
        var note: RecordRef, hash: String
        var image: UUID?, title: String?, transcript: String?
        var todos: Set<String> = [], waiting = false
    }

    private func scanRow(_ page: ScanPage, _ db: Database) throws -> ScanRow? { try scanRow(page.document.uuidString, page.page.uuidString, db) }

    func scanRow(_ document: String, _ page: String, _ db: Database) throws -> ScanRow? {
        guard let r = try Row.fetchOne(db, sql: "SELECT * FROM scan_page WHERE document = ? AND page = ?", arguments: [document, page]),
              let note = UUID(uuidString: r["note"]) else { return nil }
        return ScanRow(note: RecordRef(.note, note), hash: r["hash"], image: (r["image"] as String?).flatMap(UUID.init(uuidString:)), title: r["title"],
                       transcript: r["transcript"], todos: try JSON.decode(Set<String>.self, r["todos"]), waiting: r["waiting"])
    }

    private func save(_ row: ScanRow, _ page: ScanPage, _ db: Database, _ done: ScanChanges) throws -> ScanChanges {
        try save(row, page.document.uuidString, page.page.uuidString, db)
        return done
    }

    func save(_ row: ScanRow, _ document: String, _ page: String, _ db: Database) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO scan_page (document, page, note, hash, image, title, transcript, todos, waiting) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                       arguments: [document, page, row.note.id.uuidString, row.hash, row.image?.uuidString, row.title, row.transcript,
                                   JSON.encode(row.todos.sorted()), row.waiting])
    }

    /// The page's note. When I've deleted one for good and written on the page again, the next has another id.
    private func scanRef(_ page: ScanPage, _ n: Int) -> RecordRef {
        RecordRef(.note, .derived(from: page.page, "scan/note/\(page.key)/\(n)", at: scanDay(page)))
    }

    func scanTodo(_ hash: String, of note: RecordRef) -> RecordRef { RecordRef(.todo, .derived(from: note.id, "scan/todo/\(hash)", at: Self.day(in: note.id))) }

    /// The note of a page that isn't in the table, as after a restore: its own, or one made under a stand-in's id.
    private func scanFound(_ page: ScanPage, _ db: Database) throws -> RecordRef? {
        let own = try scanOwn(page, db).last { try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM scan_page WHERE note = ?)", arguments: [$0.id.uuidString]) == false }
        return try own ?? strays(db).first { try hasPicture($0.ref, page.hash, db) }?.ref
    }

    /// Those that may be the page's note. An agent can't have sent one back, only made one with that id.
    private func scanOwn(_ page: ScanPage, _ db: Database) throws -> [RecordRef] {
        try scanNotes(page, db).filter { ref in
            try load(ref, db).map { $0.purged || (!$0.createdBy.isAgent && $0.fields["kind"]?.string == NoteKind.handwritten.rawValue) } ?? false
        }
    }

    /// Whether the page's note was sent back only by a device that hasn't the whole library, and maybe not all that became of
    /// it: it may have been moved out of that one's sight. One that has says so when it's back, and until then the page waits.
    private func isUnsure(_ page: ScanPage, _ db: Database) throws -> Bool {
        guard let start = try Int64.fetchOne(db, sql: "SELECT MAX(start) FROM restored"), let ref = try scanFound(page, db), let note = try load(ref, db), !note.purged,
              case .user = note.createdBy, try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM scan_sent WHERE note = ?)", arguments: [ref.id.uuidString]) == false else { return false }
        return try !String.fetchAll(db, sql: "SELECT scope FROM device_pull WHERE start = ?", arguments: [start]).contains { try JSON.decode(Scope.self, $0).everything }
    }

    /// The notes the page has had, the last of them last. Not by the whole id: the day in it may have been another.
    private func scanNotes(_ page: ScanPage, _ db: Database) throws -> [RecordRef] {
        var out: [RecordRef] = []
        while let id = try String.fetchOne(db, sql: "SELECT id FROM record WHERE type = 'note' AND substr(id, 15) = ? LIMIT 1",
                                           arguments: [String(scanRef(page, out.count).id.uuidString.dropFirst(14))]).flatMap(UUID.init(uuidString:)) {
            out.append(RecordRef(.note, id))
        }
        return out
    }

    /// The attachment that shows this version of the page, if there's one whose bytes are here, and the id the next would have.
    private func scanImage(_ page: ScanPage, of note: RecordRef, _ db: Database) throws -> (stored: UUID?, next: UUID) {
        for n in 0... {
            let id = UUID.derived(from: note.id, "scan/image/\(page.hash)/\(n)")
            guard let a = try load(RecordRef(.attachment, id), db) else { return (nil, id) }
            if !a.deleted, try !isBlobGone(id, db) { return (id, id) }
        }
        fatalError("ran out of numbers")
    }

    private func isBlobGone(_ attachment: UUID, _ db: Database) throws -> Bool {
        guard let a = try load(RecordRef(.attachment, attachment), db), let blob = a.fields["blob"]?.string else { return true }
        return try !(Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM blob WHERE id = ? AND removed_at IS NULL)", arguments: [blob]) ?? false)
    }

    public func wasJustRestored(now: Date = Date()) throws -> Bool { try db.read { try wasJustRestored(now, $0) } }

    func wasJustRestored(_ now: Date, _ db: Database) throws -> Bool {
        let last = try Int64.fetchOne(db, sql: "SELECT MAX(start) FROM restored") ?? 0
        return last / 1000 > Self.millis(now - Self.scanRestorePause)
    }

    // MARK: Clocks

    /// Noon on the day the notebook was first seen, the same whenever it's asked.
    private func scanDay(_ page: ScanPage) -> Date { day(page.firstSeen, in: .gmt) ?? page.written.flatMap { day($0, in: .gmt) } ?? Date(timeIntervalSince1970: 1_767_225_600) }

    /// The day in a note's id, which stays, whatever the folder says later.
    private static func day(in id: UUID) -> Date {
        let u = id.uuid
        return Date(timeIntervalSince1970: Double([u.0, u.1, u.2, u.3, u.4, u.5].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }) / 1000)
    }

    /// Before I could have changed anything of the page's, in any time zone, and before it was written: an old notebook may
    /// have been first seen long after.
    private func scanBegun(_ page: ScanPage, _ now: Date) -> HLC {
        clock(min(scanDay(page), page.written.flatMap { day($0, in: .gmt) } ?? now, now) - 36 * 3600)
    }

    /// When the page was last written on: now, if that was today.
    private func written(_ page: ScanPage, _ now: Date, _ db: Database) throws -> HLC {
        let zone = try timeZone(db)
        guard let written = page.written else { return clock(min(scanDay(page), now)) }
        guard written < LocalDay.of(now, in: zone), let noon = day(written, in: zone) else { return clock(now) }
        return clock(min(noon, now))
    }

    private func day(_ text: String, in zone: TimeZone) -> Date? {
        guard Schema.isDay(text) else { return nil }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    private func clock(_ date: Date) -> HLC { HLC(millis: UInt64(max(0, Self.millis(date))), counter: 0, node: Self.scanNode) }
    private func after(_ clock: HLC) -> HLC { HybridClock.next(millis: clock.millis, after: clock.counter, node: Self.scanNode) }
    func later(_ note: RecordState, _ now: Date) -> HLC { max(clock(now), after(note.clocks.values.max() ?? .zero)) }
}
