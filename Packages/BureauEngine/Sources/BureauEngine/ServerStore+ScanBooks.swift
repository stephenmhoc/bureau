import BureauCore
import Foundation
import GRDB

/// A notebook as the tablet's folder has it.
public struct ScanBook: Sendable {
    /// What the notebook's own file says, when the folder has it.
    public struct Own: Sendable {
        /// `pages` in the order of the pictures; `places` only of those still in the notebook, from 1; `missing` have no picture
        /// that can be read now.
        public var document: UUID, pages: [UUID], places: [UUID: Int], count: Int, missing: Set<UUID>
        public init(document: UUID, pages: [UUID], places: [UUID: Int], count: Int, missing: Set<UUID> = []) {
            (self.document, self.pages, self.places, self.count, self.missing) = (document, pages, places, count, missing)
        }
    }
    public struct Page: Sendable {
        /// Of its picture.
        public var hash: String, ink: ScanInk?
        /// All blank pages have the same picture, so it says nothing about which one it is.
        public var isBlank: Bool
        public init(hash: String, ink: ScanInk?, isBlank: Bool = false) { (self.hash, self.ink, self.isBlank) = (hash, ink, isBlank) }
    }

    /// What the job calls it, where it is on the tablet, and what names this version of the whole notebook.
    public var job: String, path: String, digest: String
    public var name: String, folder: [String]
    public var pages: [Page], own: Own?

    public init(job: String, path: String, digest: String, name: String, folder: [String], pages: [Page], own: Own?) {
        (self.job, self.path, self.digest, self.name, self.folder, self.pages, self.own) = (job, path, digest, name, folder, pages, own)
    }
}

/// Which page a picture is, and where it belongs.
public struct ScanPlace: Sendable, Equatable {
    public var document: UUID, page: UUID, place: Int, places: Int, name: String, folder: [String]
}

/// Tells which page each picture is.
///
/// The folder keeps a notebook's own file under its bare name, so of two notebooks called the same only one has it there, and
/// the other's pictures come without ids. Such a notebook goes by what's remembered of it from before; one never seen with its
/// file gets ids of its own, and hands its notes over when the true ones turn up. Pages are only ever matched by their
/// pictures, never by their numbers, which say nothing once a page has been added.
extension ServerStore {
    struct KnownBook: Codable {
        struct Page: Codable { var id: UUID, isTrue: Bool, hash: String, ink: ScanInk?, isBlank: Bool, place: Int }
        var id: UUID, isTrue: Bool, job: String, path: String, digest: String, name: String, folder: [String], pages: [Page], count: Int
    }

    /// The place of each page of each notebook, or nil for one that's been torn out. None at all for a notebook whose pictures
    /// can't be the ones the job says they are. Remembers them, and moves notes that were
    /// made under a stand-in for a page to the page.
    /// - Parameter isCutOff: whether the job's last run failed. Then its list may be from before it replaced some pictures, and a
    ///   notebook without its own file is only believed if all of it is as remembered.
    public func settle(_ books: [ScanBook], isCutOff: Bool = false, now: Date = Date()) throws -> [[ScanPlace?]] {
        try db.write { db in
            var known = try Dictionary(uniqueKeysWithValues: String.fetchAll(db, sql: "SELECT state FROM scan_book").map { try JSON.decode(KnownBook.self, $0) }.map { ($0.id, $0) })
            let before = try known.mapValues { try JSON.encode($0) }
            let claims = Self.claims(books, known), taken = Set(claims.flatMap { $0 })
            var out: [[ScanPlace?]] = []
            for (book, claimed) in zip(books, claims) {
                let k: KnownBook, places: [ScanPlace?]
                func placed(_ k: KnownBook) -> [ScanPlace?] {
                    k.pages.map { $0.place == 0 ? nil : ScanPlace(document: k.id, page: $0.id, place: $0.place, places: k.count, name: k.name, folder: k.folder) }
                }
                if let own = book.own {
                    var olds: [(book: UUID, page: KnownBook.Page)] = []
                    for id in claimed { olds += known[id]!.pages.filter { !$0.isTrue && !$0.isBlank }.map { (id, $0) } }
                    let was = Dictionary(uniqueKeysWithValues: known[own.document]?.pages.filter(\.isTrue).map { ($0.id, $0.hash) } ?? [])
                    let match = Self.match(book.pages, olds.map(\.page)) { was[own.pages[$0]] != book.pages[$0].hash }
                    for (i, old) in match { try hand(over: (olds[old].book, olds[old].page.id), to: (own.document, own.pages[i]), hash: book.pages[i].hash, now: now, db) }
                    var kept: [KnownBook.Page] = []
                    if !own.missing.isEmpty {
                        // Remembered as they were. Any stand-in may be for a page whose picture isn't there: its turn comes with that.
                        kept = known[own.document]?.pages.filter { $0.isTrue && own.missing.contains($0.id) } ?? []
                        let handed = Set(match.values)
                        for (i, old) in olds.enumerated() where !handed.contains(i) {
                            try hand(over: (old.book, old.page.id), to: (own.document, old.page.id), hash: old.page.hash, now: now, db)
                            kept.append(old.page)
                        }
                    }
                    for id in claimed { known[id] = nil }
                    var it = KnownBook(id: own.document, isTrue: true, job: book.job, path: book.path, digest: book.digest, name: book.name, folder: book.folder,
                        pages: zip(own.pages, book.pages).map { .init(id: $0, isTrue: true, hash: $1.hash, ink: $1.ink, isBlank: $1.isBlank, place: own.places[$0] ?? 0) }, count: own.count)
                    places = placed(it)
                    if !own.missing.isEmpty {
                        // Out of order, so no longer as this version of the notebook.
                        it.pages += kept
                        it.digest = ""
                    }
                    k = it
                } else {
                    var it: KnownBook
                    if let id = claimed.first(where: { known[$0]!.isTrue }) ?? claimed.first { it = known[id]! } else {
                        var n = 0
                        func id() -> UUID { .derived(from: Self.scanBooks, "\(book.path)/\(n)") }
                        while known[id()] != nil { n += 1 }
                        it = KnownBook(id: id(), isTrue: false, job: "", path: "", digest: "", name: "", folder: [], pages: [], count: 0)
                    }
                    let isSame = it.digest == book.digest
                    // The job died after it replaced the pictures and before it said so: its list is of what was there before.
                    // Whatever it says of them by number is wrong, so they wait for its next run.
                    if isSame ? it.pages.map(\.hash) != book.pages.map(\.hash) : isCutOff { out.append([]); continue }
                    // After its own pages, those of other stand-ins for it.
                    var olds = it.pages.map { (book: it.id, page: $0) }
                    for id in claimed where id != it.id { olds += known[id]!.pages.filter { !$0.isTrue && !$0.isBlank }.map { (id, $0) } }
                    let match = isSame ? Dictionary(uniqueKeysWithValues: book.pages.indices.map { ($0, $0) }) : Self.match(book.pages, olds.map(\.page)) { _ in true }
                    for (i, old) in match where olds[old].book != it.id {
                        let (from, page) = olds[old]
                        try hand(over: (from, page.id), to: (it.id, page.id), hash: book.pages[i].hash, now: now, db)
                        known[from]!.pages.removeAll { $0.id == page.id }
                    }
                    for id in claimed where id != it.id && known[id]!.pages.allSatisfy(\.isBlank) { known[id] = nil }
                    var used = Set(olds.map(\.page.id)), added = 0
                    let pages = book.pages.enumerated().map { i, page in
                        if let old = match[i].map({ olds[$0] }) {
                            if old.book != it.id { added += 1 }
                            return KnownBook.Page(id: old.page.id, isTrue: old.page.isTrue, hash: page.hash, ink: page.ink, isBlank: page.isBlank, place: old.book == it.id ? old.page.place : it.count + added)
                        }
                        var n = 0
                        func id() -> UUID { .derived(from: it.id, "\(page.hash)/\(n)") }
                        while used.contains(id()) { n += 1 }
                        used.insert(id())
                        added += 1
                        return KnownBook.Page(id: id(), isTrue: false, hash: page.hash, ink: page.ink, isBlank: page.isBlank, place: it.count + added)
                    }
                    it.pages = pages
                    it.count += added
                    // Where nobody knows the notebook's order, the pictures' has to do.
                    if !it.isTrue {
                        for i in pages.indices { it.pages[i].place = i + 1 }
                        it.count = pages.count
                    }
                    // The true name, which the path may only stand for, for as long as it hasn't been moved.
                    if it.path != book.path || it.name.isEmpty { (it.name, it.folder) = (book.name, book.folder) }
                    (it.job, it.path, it.digest) = (book.job, book.path, book.digest)
                    k = it
                    places = placed(it)
                }
                known[k.id] = k
                out.append(places)
            }
            // Of one that's gone from the tablet, and whose notes I've deleted for good, only what tells it apart is kept.
            for (id, k) in known where !taken.contains(id) && !k.name.isEmpty && !books.contains(where: { $0.own?.document == id || $0.path == k.path }) {
                if try Bool.fetchOne(db, sql: """
                    SELECT EXISTS (SELECT 1 FROM scan_page p JOIN record n ON n.type = 'note' AND n.id = p.note WHERE p.document = ? AND json_extract(n.clocks, '$._purged') IS NULL)
                    """, arguments: [id.uuidString]) == true { continue }
                (known[id]!.name, known[id]!.path, known[id]!.job, known[id]!.folder) = ("", "", "", [])
                for i in k.pages.indices { known[id]!.pages[i].ink = nil }
            }
            for id in before.keys where known[id] == nil { try db.execute(sql: "DELETE FROM scan_book WHERE id = ?", arguments: [id.uuidString]) }
            for (id, k) in known {
                let state = try JSON.encode(k)
                if before[id] != state { try db.execute(sql: "INSERT OR REPLACE INTO scan_book (id, state) VALUES (?, ?)", arguments: [id.uuidString, state]) }
            }
            return out
        }
    }

    private static let scanBooks = UUID(uuidString: "6E1D0A52-6B0E-4C5B-9C57-0C2F6B1F0B9A")!

    /// The remembered notebooks each one is. It may be several: itself, and stand-ins from before. At most one is a true one.
    private static func claims(_ books: [ScanBook], _ known: [UUID: KnownBook]) -> [[UUID]] {
        var out = books.map { book in book.own.flatMap { known[$0.document] }.map { [$0.id] } ?? [] }, free = Set(known.keys).subtracting(out.flatMap { $0 })
        // Those whose file is there can't be another true one.
        free.subtract(books.compactMap { $0.own?.document })
        func share(_ book: ScanBook, _ k: KnownBook) -> Int { match(book.pages.filter { !$0.isBlank }, k.pages.filter { !$0.isBlank }) { _ in true }.count }
        func claim(_ fits: (ScanBook, KnownBook) -> Bool) {
            for (i, book) in books.enumerated() {
                let isKnown = book.own != nil || out[i].contains { known[$0]!.isTrue }
                let found = free.map { known[$0]! }.filter { !(isKnown && $0.isTrue) && fits(book, $0) }
                guard let best = found.max(by: { (share(book, $0), $1.id.uuidString) < (share(book, $1), $0.id.uuidString) }) else { continue }
                out[i].append(best.id)
                free.remove(best.id)
            }
        }
        claim { $0.digest == $1.digest }
        // The same name may be another notebook by now.
        claim { $0.path == $1.path && share($0, $1) > 0 }
        claim { $0.job == $1.job && share($0, $1) > 0 }
        claim { book, k in
            let written = min(book.pages.count { !$0.isBlank }, k.pages.count { !$0.isBlank })
            return written > 0 && share(book, k) * 2 >= written
        }
        // One that's nowhere else by now, and has the very same picture of a page.
        claim { book, k in
            let hashes = Set(k.pages.filter { !$0.isBlank }.map(\.hash))
            return book.pages.contains { !$0.isBlank && hashes.contains($0.hash) }
        }
        return out
    }

    /// Which old page each is: the one with the same picture, or else the one whose ink it has most of.
    /// - Parameter mayDiffer: false for one that's known not to have changed.
    private static func match(_ pages: [ScanBook.Page], _ olds: [KnownBook.Page], _ mayDiffer: (Int) -> Bool) -> [Int: Int] {
        var out: [Int: Int] = [:], left = Array(olds.indices)
        for (i, page) in pages.enumerated() {
            guard let at = left.firstIndex(where: { olds[$0].hash == page.hash }) else { continue }
            out[i] = left.remove(at: at)
        }
        var alike: [(Double, Int, Int)] = []
        for (i, page) in pages.enumerated() where out[i] == nil && mayDiffer(i) {
            for old in left { if let l = page.ink.flatMap({ ink in olds[old].ink.flatMap { ink.likeness($0) } }) { alike.append((l, i, old)) } }
        }
        for (_, i, old) in alike.sorted(by: { $0.0 > $1.0 }) where out[i] == nil && left.contains(old) {
            out[i] = old
            left.removeAll { $0 == old }
        }
        return out
    }

    // MARK: Two notes of one page

    /// Notes of pages that nothing here knows of: made by a server that was restored since from a backup of before, under
    /// another id than the page's note has now, and sent back by a device. That comes without `scan`, which is the server's.
    /// `seq` changes when the note does, or its picture.
    public func strayScans() throws -> [(note: UUID, seq: Int64)] {
        try db.read { db in try strays(db).compactMap { n in try strayImage(n, db).map { (n.ref.id, max(n.seq, $0.seq)) } } }
    }

    /// Only this job makes notes of this kind, and only a restore makes it forget one: any other is a device's own invention.
    /// Only a device with the whole library is believed. What another sends stays a note of its own, or it would be a way to
    /// see a page or to write in it. Nor does one count that was put into another.
    func strays(_ db: Database) throws -> [RecordState] {
        try String.fetchAll(db, sql: """
            SELECT id FROM record WHERE type = 'note' AND json_extract(fields, '$.kind') = '\(NoteKind.handwritten.rawValue)' AND json_extract(clocks, '$._purged') IS NULL
                AND NOT EXISTS (SELECT 1 FROM scan_page WHERE note = record.id)
                AND EXISTS (SELECT 1 FROM scan_sent WHERE note = record.id) ORDER BY deleted, id
            """).compactMap { try UUID(uuidString: $0).flatMap { try load(RecordRef(.note, $0), db) } }.filter { !$0.deleted || $0.clocks[Schema.deleted]?.node != Self.scanNode }
    }

    func strayImage(_ note: RecordState, _ db: Database) throws -> RecordState? {
        try String.fetchAll(db, sql: """
            SELECT id FROM record WHERE type = 'attachment' AND \(Self.reference("owner")) = ? AND substr(id, 15, 1) = '5' AND json_extract(clocks, '$._purged') IS NULL ORDER BY seq DESC LIMIT 1
            """, arguments: [note.ref.description.lowercased()]).compactMap { try UUID(uuidString: $0).flatMap { try load(RecordRef(.attachment, $0), db) } }.first
    }

    /// Puts a stray note together with the note of the page it's of, if there's one with exactly that picture. If there's none,
    /// the page has changed since or is gone from the tablet, and the note only gets its picture back.
    public func gather(_ stray: UUID, now: Date = Date()) throws {
        try db.write { db in
            guard try !wasJustRestored(now, db), let note = try strays(db).first(where: { $0.ref.id == stray }), let image = try strayImage(note, db) else { return }
            let at = try Row.fetchAll(db, sql: "SELECT document, page, hash FROM scan_page").first { try hasPicture(note.ref, $0[2], db) }.map { ($0[0] as String, $0[1] as String) }
            if let at, var row = try scanRow(at.0, at.1, db) {
                let kept = try load(row.note, db).flatMap { $0.deleted ? nil : $0 }
                if note.deleted {
                    // I threw the page away, and this one was made before that was known. Unless I've done something with it since.
                    guard let kept, kept.fields["title"]?.string == row.title, kept.fields[Schema.body]?.string ?? "" == row.transcript ?? "" else { return }
                    try dropTodos(of: kept, for: note, row, now: now, db)
                    try perform(.delete, on: kept.ref, kept, job: Self.scanJob, clock: later(kept, now), now: now, db)
                    row.note = note.ref
                    return try save(row, at.0, at.1, db)
                }
                if let kept {
                    // It may be of an earlier version: only what both say is sure not to be mine.
                    let base = Self.shared(row.transcript ?? "", note.fields[Schema.body]?.string ?? "")
                    try dropTodos(of: kept, for: note, row, now: now, db)
                    return try fold(note, title: nil, base: base, into: kept, title: row.title, now: now, db)
                }
                row.note = note.ref
                return try save(row, at.0, at.1, db)
            }
            if !note.deleted, note.fields[Schema.scan] ?? .null == .null {
                let title = note.fields["title"]?.string ?? "", name = title.replacing(/, page \d+$/, with: ""), place = title.firstMatch(of: /, page (\d{1,6})$/).flatMap { Int($0.1) } ?? 1
                try perform(.set([Schema.scan: Scan(from: "reMarkable", document: name, page: place, pages: place, written: nil, image: image.ref.id).value]), on: note.ref, note,
                            job: Self.scanJob, clock: later(note, now), now: now, db)
            }
        }
    }

    /// Takes away what was suggested from the lines of one note that the other had suggested already: what I did about those holds.
    private func dropTodos(of kept: RecordState, for note: RecordState, _ row: ScanRow, now: Date, _ db: Database) throws {
        for hash in row.todos.sorted() {
            guard try load(scanTodo(hash, of: note.ref), db) != nil, let todo = try load(scanTodo(hash, of: kept.ref), db), !todo.deleted, todo.fields["state"]?.string == TodoState.suggested.rawValue else { continue }
            try perform(.delete, on: todo.ref, todo, job: Self.scanJob, clock: later(todo, now), now: now, db)
        }
    }

    /// Whether a note has ever had this version of a page: the picture's id is made from both, and from how often it was lost.
    /// A device doesn't send back those that were.
    func hasPicture(_ note: RecordRef, _ hash: String, _ db: Database) throws -> Bool {
        try (0..<4).contains { try load(RecordRef(.attachment, .derived(from: note.id, "scan/image/\(hash)/\($0)")), db) != nil }
    }

    /// A page's true ids are known: what was made under the stand-in's is the page's.
    private func hand(over old: (UUID, UUID), to new: (UUID, UUID), hash: String, now: Date, _ db: Database) throws {
        guard old != new, let from = try scanRow(old.0.uuidString, old.1.uuidString, db) else { return }
        try db.execute(sql: "DELETE FROM scan_page WHERE document = ? AND page = ?", arguments: [old.0.uuidString, old.1.uuidString])
        var row = from
        if let there = try scanRow(new.0.uuidString, new.1.uuidString, db) {
            // Whichever note is left, none is suggested again.
            row.todos = from.todos.union(there.todos)
            if let a = try load(there.note, db), !a.deleted {
                let todos = row.todos
                row = there
                row.todos = todos
                if let b = try load(from.note, db), !b.deleted {
                    // The one that has the page as it is now stays.
                    if from.hash == hash, there.hash != hash {
                        row = from
                        row.todos = todos
                        try dropTodos(of: b, for: a, row, now: now, db)
                        try fold(a, title: there.title, base: there.transcript, into: b, title: from.title, now: now, db)
                    } else {
                        try dropTodos(of: a, for: b, row, now: now, db)
                        try fold(b, title: from.title, base: from.transcript, into: a, title: there.title, now: now, db)
                    }
                }
            }
            row.waiting = from.waiting || there.waiting
        }
        try save(row, new.0.uuidString, new.1.uuidString, db)
    }

    /// Takes one of two notes of a page away, with everything of mine in it put into the other. It goes to the Trash.
    /// - Parameters:
    ///   - was: the title and the text the importer gave it, so whatever differs is mine.
    private func fold(_ note: RecordState, title was: String?, base: String?, into kept: RecordState, title keptWas: String?, now: Date, _ db: Database) throws {
        var kept = kept
        func isGiven(_ n: RecordState, _ was: String?) -> Bool {
            // `gather` makes one without a version from the title, whoever gave that.
            let title = n.fields["title"]?.string ?? "", scan = Scan(n.fields[Schema.scan]).flatMap { $0.version == nil ? nil : $0 } ?? Scan(kept.fields[Schema.scan])
            return title == was || title.replacing(/, page \d+$/, with: "") == scan?.document
        }
        let body = note.fields[Schema.body]?.string ?? ""
        if body != base ?? "", body != kept.fields[Schema.body]?.string {
            kept = try perform(.noteEdit(baseRevision: kept.revision, body: body, baseBody: base ?? ""), on: kept.ref, kept, job: Self.scanJob, clock: later(kept, now), now: now, db)
        }
        var fields: Fields = [:]
        if !isGiven(note, was), isGiven(kept, keptWas) { fields["title"] = note.fields["title"] }
        let places = ["area", "project", Schema.folder]
        if places.allSatisfy({ kept.fields[$0]?.string == nil }) { for key in places { if let v = note.fields[key], v != .null { fields[key] = v } } }
        if note.fields["pinned"]?.bool == true, kept.fields["pinned"]?.bool != true { fields["pinned"] = .bool(true) }
        if case .array(let tags)? = note.fields["tags"], !tags.isEmpty {
            var all: [Value] = []
            if case .array(let had)? = kept.fields["tags"] { all = had }
            let more = tags.filter { !all.contains($0) }
            if !more.isEmpty { fields["tags"] = .array(all + more) }
        }
        if !fields.isEmpty { kept = try perform(.set(fields), on: kept.ref, kept, job: Self.scanJob, clock: later(kept, now), now: now, db) }
        for id in try String.fetchAll(db, sql: "SELECT id FROM record WHERE type = 'link' AND deleted = 0 AND \(Self.reference("to")) = ?", arguments: [note.ref.description.lowercased()]) {
            guard let link = try UUID(uuidString: id).flatMap({ try load(RecordRef(.link, $0), db) }), let from = link.fields["from"]?.string.flatMap(Schema.parseRef) else { continue }
            try linkScan(from, to: kept.ref, kind: link.fields["kind"]?.string, clock: later(kept, now), now: now, db)
        }
        // Images I put in it, which would be purged with it. The page's own pictures have derived ids, version 5.
        for id in try String.fetchAll(db, sql: "SELECT id FROM record WHERE type = 'attachment' AND \(Self.reference("owner")) = ? AND substr(id, 15, 1) != '5' AND json_extract(clocks, '$._purged') IS NULL",
                                      arguments: [note.ref.description.lowercased()]) {
            guard let a = try UUID(uuidString: id).flatMap({ try load(RecordRef(.attachment, $0), db) }) else { continue }
            try perform(.set(["owner": .string(kept.ref.description)]), on: a.ref, a, job: Self.scanJob, clock: later(a, now), now: now, db)
        }
        try perform(.delete, on: note.ref, note, job: Self.scanJob, clock: later(note, now), now: now, db)
    }

    func linkScan(_ todo: RecordRef, to note: RecordRef, kind: String?, clock: HLC, now: Date, _ db: Database) throws {
        let ref = RecordRef(.link, .derived(from: note.id, "scan/link/\(todo.id)"))
        guard try load(ref, db) == nil else { return }   // or I took it off
        var f: Fields = ["from": .string(todo.description), "to": .string(note.description)]
        if let kind { f["kind"] = .string(kind) }
        try perform(.create(f), on: ref, nil, job: Self.scanJob, clock: clock, now: now, db)
    }
}
