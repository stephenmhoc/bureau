import BureauCore
import Foundation
import GRDB
import Testing
@testable import BureauEngine

/// A made-up tablet and the job that copies it, with that job's habits: a notebook's own file goes by its bare name, so
/// namesakes overwrite each other's; what it calls a notebook changes when it gets a namesake; and a changed notebook's
/// pictures are all made again, which throws away every page's text.
struct Desk {
    struct Page { var id = UUID(); var ink: Set<Int>; var words: String }
    struct Notebook { var id = UUID(); var path: String; var pages: [Page]; var turn = 0 }
    struct Copy { var notebook: Notebook; var job: String }

    var notebooks: [Notebook] = []
    var raw: [String: (id: UUID, digest: String)] = [:]
    /// What its list says, which it writes last.
    var copies: [String: Copy] = [:]
    var isCutOff = false
    /// The pages in each notebook's folder, and their text there.
    var drawings: [String: [Page]] = [:], texts: [String: [UUID: String]] = [:]
    /// Pages whose picture can't be read just now.
    var hidden: Set<UUID> = []
    /// Which page each picture ever made was of, and its ink.
    var pictures: [String: (page: UUID, ink: ScanInk)] = [:]

    static func ink(_ marks: Set<Int>) -> ScanInk {
        var i = ScanInk(width: 40, height: 60)
        for m in marks { i.mark(m % 40, m / 40) }
        return i
    }
    static func hash(_ p: Page) -> String { UUID.derived(from: Schema.settings.id, "\(p.ink.sorted())").uuidString }
    static func base(_ path: String) -> String { String(path.split(separator: "/").last!) }
    static func digest(_ n: Notebook) -> String { "\(n.id) \(n.turn)" }

    /// - Parameter diesAfter: how many changed notebooks it gets done before it's cut off.
    mutating func sync(diesAfter: Int = .max) {
        let names = Dictionary(grouping: notebooks) { Self.base($0.path) }
        var now: [String: Copy] = [:], left = diesAfter
        for n in notebooks.sorted(by: { $0.path < $1.path }) {
            let base = Self.base(n.path), job = names[base]!.count == 1 ? base : n.path.replacingOccurrences(of: "/", with: "__")
            if let old = copies[job], Self.digest(old.notebook) == Self.digest(n) { now[job] = old; continue }
            if left == 0 { isCutOff = true; return }
            left -= 1
            raw[base] = (n.id, Self.digest(n))
            (drawings[job], texts[job]) = (Self.drawn(n), [:])
            now[job] = Copy(notebook: n, job: job)
            for p in n.pages where !p.ink.isEmpty { pictures[Self.hash(p)] = (p.id, Self.ink(p.ink)) }
        }
        isCutOff = diesAfter != .max
        if !isCutOff { copies = now }
    }

    mutating func transcribe(_ chosen: (UUID) -> Bool = { _ in true }) {
        for job in copies.keys { for p in drawings[job]! where chosen(p.id) { texts[job]![p.id] = p.words } }
    }

    /// In the order of the pictures, which is that of the ids.
    static func drawn(_ n: Notebook) -> [Page] { n.pages.sorted { $0.id.uuidString < $1.id.uuidString } }

    func books() -> [(book: ScanBook, texts: [String?])] {
        copies.values.sorted { $0.job < $1.job }.compactMap { c in
            let n = c.notebook, parts = n.path.split(separator: "/").map(String.init), all = Array(drawings[c.job]!.prefix(n.pages.count)), pages = all.filter { !hidden.contains($0.id) }, isOwn = raw[Self.base(n.path)]! == (n.id, Self.digest(n))
            let own = ScanBook.Own(document: n.id, pages: pages.map(\.id), places: Dictionary(uniqueKeysWithValues: n.pages.enumerated().map { ($1.id, $0 + 1) }), count: n.pages.count, missing: Set(all.map(\.id)).intersection(hidden))
            if !isOwn, pages.count < n.pages.count { return nil }
            return (ScanBook(job: c.job, path: n.path, digest: Self.digest(n), name: parts.last!, folder: Array(parts.dropLast()), pages: pages.map { .init(hash: Self.hash($0), ink: Self.ink($0.ink), isBlank: $0.ink.isEmpty) }, own: isOwn ? own : nil),
                    pages.map { texts[c.job]![$0.id] })
        }
    }

    /// As the importer does it.
    func bring(to store: ServerStore, now: Date = Date()) throws {
        let books = books()
        if try store.db.read({ try store.wasJustRestored(now, $0) }) { return }
        for (places, (book, texts)) in zip(try store.settle(books.map(\.book), isCutOff: isCutOff, now: now), books) {
            for (i, place) in places.enumerated() {
                guard let place, !book.pages[i].isBlank else { continue }
                let page = ScanPage(document: place.document, page: place.page, hash: book.pages[i].hash, from: "reMarkable", name: place.name, folder: place.folder, place: place.place, places: place.places,
                                    firstSeen: "2026-12-01", written: "2026-12-02", transcript: texts[i], reader: "scribe")
                switch try store.need(of: page, now: now) {
                case .nothing: break
                case .record: _ = try store.bring(page, now: now)
                case .image:
                    let blob = try Blob.seal(Data(UUID().uuidString.utf8))
                    try store.blobStored(blob.id, bytes: blob.ciphertext.count, now: now) { true }
                    _ = try store.bring(page, image: ScanImage(blob: blob, size: 36, width: 10, height: 10), now: now)
                }
            }
        }
        for s in try store.strayScans() { try store.gather(s.note, now: now) }
        try store.dropOldScans(now: now)
    }

    /// Each page once, with its own words. After a restore there may also be a note of how one was, sent back by a device.
    func check(_ store: ServerStore, all: Bool = true, _ why: Comment = "") throws {
        let notes = try store.allRecords().filter { $0.ref.type == .note && !$0.deleted }
        let known = Set(try store.db.read { try String.fetchAll($0, sql: "SELECT note FROM scan_page") })
        var of: [UUID: [RecordState]] = [:]
        for n in notes {
            let scan = Scan(n.fields[Schema.scan]), marker = (n.fields["body"]?.string ?? "").split(separator: "\n").first { $0.hasPrefix("page ") }.flatMap { UUID(uuidString: String($0.dropFirst(5))) }
            guard let page = pictures[scan?.version ?? ""]?.page ?? marker else { continue }
            let now = notebooks.flatMap(\.pages).first { $0.id == page }.map(Self.hash)
            // Nobody files or names a page here but a device that has no business with it.
            if known.contains(n.ref.id.uuidString) { #expect(n.fields["area"] ?? .null == .null && n.fields["title"] != "Taken", why) }
            if try known.contains(n.ref.id.uuidString) || now.map({ h in try store.db.read { try store.hasPicture(n.ref, h, $0) } }) == true { of[page, default: []].append(n) }
            for line in n.fields["body"]?.string?.split(separator: "\n") ?? [] where line.hasPrefix("page ") { #expect(line == "page \(page)", why) }
        }
        for n in notebooks {
            // A run that was cut off may have put another's pictures in its folder, and it's not drawn again until it changes.
            let isDrawn = copies.values.contains { $0.notebook.id == n.id && drawings[$0.job]!.map(Self.hash) == Self.drawn(n).map(Self.hash) }, all = all && isDrawn
            for p in n.pages where !p.ink.isEmpty {
                let found = of[p.id] ?? []
                #expect(all ? found.count == 1 : found.count <= 1, why)
                if all, let f = found.first {
                    #expect(Scan(f.fields[Schema.scan])?.version == Self.hash(p), why)
                }
            }
        }
    }
}

@Suite struct ScanBooks {
    let server: ServerStore, mac = try! Device("mac")
    static let area = UUID()
    let work = try! Device("work", scope: Scope(areas: [ScanBooks.area]))
    init() throws { server = try ServerStore(); mac.wall.ms = UInt64(Date().timeIntervalSince1970 * 1000) }

    static func page(_ rng: inout Rng) -> Desk.Page {
        let id = UUID()
        return Desk.Page(id: id, ink: Set((0..<60).map { _ in Int.random(in: 0..<2400, using: &rng) }), words: "page \(id)\n")
    }
    static func fake(_ rng: inout Rng) -> String { (0..<4).map { _ in String(UInt64.random(in: 1 << 60 ... .max, using: &rng), radix: 16) }.joined() }
    static func blank() -> Desk.Page { let id = UUID(); return Desk.Page(id: id, ink: [], words: "page \(id)\n") }
    static func write(_ p: inout Desk.Page, _ rng: inout Rng) {
        for _ in 0..<20 { p.ink.insert(Int.random(in: 0..<2400, using: &rng)) }
        p.words += "- line \(Int.random(in: 0..<1_000_000, using: &rng))\n"
    }
    func notes(_ store: ServerStore? = nil) throws -> [RecordState] { try (store ?? server).allRecords().filter { $0.ref.type == .note && !$0.deleted } }
    func note(_ page: UUID, _ store: ServerStore? = nil) throws -> RecordState? { try notes(store).first { $0.fields["body"]?.string?.contains("page \(page)") == true } }

    /// What a device that has only one area might send to get at the page with a picture, or at any.
    @discardableResult
    func take(_ hash: String, on store: ServerStore) throws -> RecordRef {
        let note = RecordRef(.note, .v7()), clock = HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: 0, node: "work"), blob = try Blob.seal(Data(UUID().uuidString.utf8))
        try store.blobStored(blob.id, bytes: blob.ciphertext.count) { true }
        let results = try store.push([
            Op(actor: .user(device: "work"), record: note, kind: .create(["kind": "handwritten", "title": "Taken", "body": "From work\n", "area": .string(Self.area.uuidString)]), clock: clock),
            Op(actor: .user(device: "work"), record: RecordRef(.attachment, .derived(from: note.id, "scan/image/\(hash)/0")),
               kind: .create(["owner": .string(note.description), "blob": .string(blob.id), "key": .string(blob.key), "mime": "image/png", "size": .int(36)]), clock: clock),
        ], as: work.principal)
        #expect(results.values.allSatisfy { $0.seq != nil })
        return note
    }

    /// A device with one area sends a note that looks like a page's, before a restore and after. It gets to see no page by it.
    @Test(arguments: [false, true], [false, true]) func aNoteSentByADeviceWithOneAreaTakesNoPage(isRestored: Bool, isExact: Bool) throws {
        var rng = Rng(state: 9), d = namesakes(&rng, 1), store = server
        if isRestored { store = try ServerStore(path: server.backup().path) }
        try ServerStore.$scanRestorePause.withValue(-60) {
            try d.bring(to: store); try d.check(store)
            let page = d.notebooks[0].pages[0], ref = try #require(try note(page.id, store)).ref
            let sent = try take(isExact ? Desk.hash(page) : String(repeating: "f", count: 64), on: store)
            try d.bring(to: store); try d.bring(to: store); try d.check(store)
            let after = try #require(try store.record(ref))
            #expect(!after.deleted && after.fields["title"] == "Plans" && after.fields["area"] ?? .null == .null)
            #expect(try after.fields["body"] == .string(page.words) && store.conflictCopies(of: ref.id).isEmpty, "nor to write in it")
            #expect(try store.record(sent)?.deleted == false && Scan(store.record(sent)?.fields[Schema.scan]) == nil, "it's nothing of this job's")
            // Nor when the page's note is gone, or the page is new.
            try mac.sync(with: store); try mac.store.perform(.delete, on: ref); try mac.sync(with: store)
            try take(Desk.hash(page), on: store)
            d.notebooks[1].pages.append(Self.page(&rng)); d.notebooks[1].turn += 1
            try take(Desk.hash(d.notebooks[1].pages[1]), on: store)
            d.sync(); d.transcribe()
            try d.bring(to: store); try d.bring(to: store)
            #expect(try store.record(ref)?.deleted == true)
            try d.check(store, all: false)
            try work.sync(with: store)
            #expect(try work.store.records(.note).allSatisfy { $0.fields["title"] == "Taken" && $0.fields["body"] == "From work\n" })
        }
    }

    /// The page's own note, which it had until I moved that out of its sight. Only a device with everything knows I did.
    @Test func aNoteSentBackByADeviceWithOneAreaWaitsForOneWithAll() throws {
        var rng = Rng(state: 11), d = Desk()
        d.notebooks = [.init(path: "Plans", pages: [Self.page(&rng)])]
        d.sync(); d.transcribe()
        let backup = try server.backup()
        try d.bring(to: server); try mac.sync(with: server)
        let ref = try notes()[0].ref, area = Self.area.uuidString.lowercased()
        try mac.store.perform(.set(["area": .string(area)]), on: ref); try mac.sync(with: server); try work.sync(with: server)
        #expect(try work.store.records(.note).count == 1)
        try mac.store.perform(.set(["area": .null]), on: ref); try mac.sync(with: server)
        Self.write(&d.notebooks[0].pages[0], &rng); d.notebooks[0].turn += 1
        d.sync(); d.transcribe()
        let restored = try ServerStore(path: backup.path)
        try ServerStore.$scanRestorePause.withValue(-60) {
            try work.sync(with: restored)
            let was = try #require(try restored.record(ref))
            try d.bring(to: restored); try d.bring(to: restored)
            #expect(try restored.record(ref) == was && notes(restored).count == 1)
            try mac.sync(with: restored)
            try d.bring(to: restored); try d.check(restored)
            try work.sync(with: restored); try mac.sync(with: restored)
            #expect(try notes(restored).map(\.ref) == [ref] && notes(restored)[0].fields["area"] ?? .null == .null && mac.agrees(with: restored))
            #expect(try work.store.records(.note).filter { !$0.deleted }.isEmpty)
        }
    }

    /// The job is cut off after it replaced the pictures of a notebook whose file is another's, and before it said so.
    @Test func picturesTheListKnowsNothingOfWait() throws {
        var rng = Rng(state: 10), d = namesakes(&rng, 3)
        try d.bring(to: server); try mac.sync(with: server)
        let gone = try #require(try note(Desk.drawn(d.notebooks[0])[2].id)).ref
        try mac.store.perform(.delete, on: gone); try mac.sync(with: server)
        let seq = try server.currentSeq(), was = d
        // One goes, and the others move up.
        d.notebooks[0].pages.removeAll { $0.id == Desk.drawn(was.notebooks[0])[0].id }
        d.notebooks[0].pages += [Self.page(&rng), Self.page(&rng)]; d.notebooks[0].turn += 1
        d.sync(diesAfter: 1)
        #expect(d.books()[0].book.own == nil && d.books()[0].book.digest == was.books()[0].book.digest)
        #expect(try server.settle(d.books().map(\.book))[0].isEmpty)
        // One that was never here may show anyone's.
        #expect(try ServerStore().settle(d.books().map(\.book), isCutOff: true).map(\.isEmpty) == [true, true])
        try d.bring(to: server); try d.check(server, all: false)
        #expect(try server.currentSeq() == seq && server.record(gone)?.deleted == true)
        d.sync(); d.transcribe()
        try d.bring(to: server)
        #expect(try server.record(gone)?.deleted == true && notes().count == 5 + 2)
        try d.check(server, all: false)
    }

    /// Ink all over a page has every other page's.
    @Test func aPageInkedAllOverIsLikeNoOther() {
        let all = Desk.ink(Set(0..<2400)), few = Desk.ink(Set(0..<100)), more = Desk.ink(Set(0..<700)), other = Desk.ink(Set(1000..<1100))
        #expect(all.likeness(few) == nil && few.likeness(all) == nil && few.likeness(other) == nil)
        #expect(few.likeness(more) != nil && more.likeness(few) != nil && few.likeness(few) == 1)
    }

    /// Two notebooks called the same, neither seen before: one has its file there, and the other comes in all the same.
    func namesakes(_ rng: inout Rng, _ n: Int = 2) -> Desk {
        var d = Desk()
        d.notebooks = ["Home/Plans", "Work/Plans"].map { path in Desk.Notebook(path: path, pages: (0..<n).map { _ in Self.page(&rng) }) }
        d.sync()
        d.transcribe()
        return d
    }

    @Test func aNamesakeComesInUnderAStandIn() throws {
        var rng = Rng(state: 1), d = namesakes(&rng)
        #expect(d.books().map { $0.book.own == nil } == [true, false])
        try d.bring(to: server); try d.check(server)
        let seq = try server.currentSeq()
        try d.bring(to: server)
        #expect(try server.currentSeq() == seq && notes().count == 4)

        // Its own file turns up: the same notes, mine as I left them.
        try mac.sync(with: server)
        let page = d.notebooks[0].pages[0].id, ref = try #require(try note(page)).ref
        try mac.store.perform(.set(["title": "Beans"]), on: ref)
        try mac.store.editNote(ref, body: "page \(page)\nMine.\n")
        try mac.sync(with: server)
        Self.write(&d.notebooks[0].pages[0], &rng)
        d.notebooks[0].pages.insert(Self.page(&rng), at: 0)
        d.notebooks[0].turn += 1
        d.sync(); d.transcribe()
        #expect(d.books().map { $0.book.own == nil } == [false, true])
        try d.bring(to: server); try d.check(server)
        let after = try #require(try server.record(ref))
        #expect(try notes().count == 5 && after.fields["title"] == "Beans" && after.fields["body"]?.string?.contains("Mine.\n- line") == true && Scan(after.fields["scan"])?.page == 2)
        #expect(try notes().allSatisfy { try server.conflictCopies(of: $0.ref.id).isEmpty })
    }

    @Test func aDeletedStandInStaysGone() throws {
        var rng = Rng(state: 2), d = namesakes(&rng, 1)
        try d.bring(to: server); try mac.sync(with: server)
        let ref = try #require(try note(d.notebooks[0].pages[0].id)).ref
        try mac.store.perform(.delete, on: ref); try mac.sync(with: server)
        // The job is put right, and nothing was written.
        d.raw["Plans"] = (d.notebooks[0].id, Desk.digest(d.notebooks[0]))
        try d.bring(to: server)
        #expect(try notes().count == 1)
        Self.write(&d.notebooks[0].pages[0], &rng); d.notebooks[0].turn += 1
        d.sync(); d.transcribe()
        try d.bring(to: server); try d.check(server)
        #expect(try server.record(ref)?.deleted == false)
    }

    @Test func aNotebookThatGetsANamesakeIsTheSame() throws {
        var rng = Rng(state: 3), d = Desk()
        d.notebooks = [.init(path: "Home/Plans", pages: [Self.page(&rng), Self.page(&rng)])]
        d.sync(); d.transcribe()
        try d.bring(to: server)
        let refs = try Set(notes().map(\.ref))
        d.notebooks.append(.init(path: "Work/Plans", pages: [Self.page(&rng)]))
        d.sync()
        #expect(d.copies.keys.sorted() == ["Home__Plans", "Work__Plans"] && d.books()[0].book.own == nil && d.books()[0].texts == [nil, nil])
        try d.bring(to: server); try d.check(server)
        #expect(try refs.isSubset(of: Set(notes().map(\.ref))) && notes().count == 3)
        #expect(try d.notebooks[0].pages.allSatisfy { try note($0.id).flatMap { Scan($0.fields["scan"])?.reader } == "scribe" }, "text that's gone from the folder stays in the note")
    }

    /// Both change at once, so the first one's file never shows, and it has a new page before its others.
    @Test func aPageAddedWithoutItsFileMovesNoOther() throws {
        var rng = Rng(state: 5), d = namesakes(&rng)
        try d.bring(to: server)
        for _ in 0..<4 {
            for i in 0..<2 { d.notebooks[i].pages.insert(Self.page(&rng), at: 0); Self.write(&d.notebooks[i].pages[1], &rng); d.notebooks[i].turn += 1 }
            d.sync(); d.transcribe()
            #expect(d.books()[0].book.own == nil)
            try d.bring(to: server); try d.check(server)
        }
        #expect(try notes().count == 12)
    }

    /// Every blank page looks the same, and that makes no two notebooks one.
    @Test func aBlankPageTellsNothing() throws {
        var rng = Rng(state: 6), d = Desk()
        d.notebooks = [.init(path: "Home/Plans", pages: [Self.page(&rng), Self.blank()])]
        d.sync(); d.transcribe()
        try d.bring(to: server)
        let ref = try #require(try note(d.notebooks[0].pages[0].id)).ref, seq = try server.record(ref)?.seq, gone = d.notebooks[0].id
        // It goes, and another comes in its place, whose file is hidden by yet another's.
        d.notebooks = [.init(path: "Home/Plans", pages: [Self.page(&rng), Self.blank()]), .init(path: "Work/Plans", pages: [Self.page(&rng), Self.blank()])]
        d.sync(); d.transcribe()
        #expect(d.books()[0].book.own == nil)
        try d.bring(to: server); try d.check(server)
        #expect(try notes().count == 3 && server.record(ref)?.seq == seq)
        let known = try server.settle(d.books().map(\.book))
        #expect(known.count == 2 && !known.joined().contains { $0?.document == gone })
    }

    /// A stand-in's page whose picture is missing just when the notebook's file turns up.
    @Test func aPageWithoutItsPictureIsHandedOverLater() throws {
        var rng = Rng(state: 7), d = namesakes(&rng)
        try d.bring(to: server)
        let refs = try Set(notes().map(\.ref)), hidden = d.notebooks[0].pages[1].id
        d.raw["Plans"] = (d.notebooks[0].id, Desk.digest(d.notebooks[0]))
        d.hidden = [hidden]
        try d.bring(to: server)
        d.hidden = []
        try d.bring(to: server); try d.check(server)
        #expect(try Set(notes().map(\.ref)) == refs)
        // The other way about: it's missing, and then the file is another's again.
        d.hidden = [hidden]
        try d.bring(to: server)
        d.hidden = []
        d.raw["Plans"] = (d.notebooks[1].id, Desk.digest(d.notebooks[1]))
        let ids = try server.settle(d.books().map(\.book))[0].map { $0?.page }
        #expect(Set(ids) == Set(d.notebooks[0].pages.map(\.id)))
    }

    /// Two notes of a page become one, and an image I put in the other is still there when that's deleted for good.
    @Test func myImageOutlivesTheNoteItWasIn() throws {
        var rng = Rng(state: 8), d = namesakes(&rng, 1)
        try d.bring(to: server); try mac.sync(with: server)
        let page = d.notebooks[0].pages[0].id, first = try #require(try note(page)).ref
        let blob = try Blob.seal(Data("mine".utf8)), image = RecordRef(.attachment, UUID())
        try server.blobStored(blob.id, bytes: blob.ciphertext.count) { true }
        try mac.store.perform(.create(["owner": .string(first.description), "blob": .string(blob.id), "key": .string(blob.key), "mime": "image/png", "size": .int(4)]), on: image)
        try mac.store.editNote(first, body: "page \(page)\n![](\(AttachmentLink.url(image.id)))\n")
        try mac.sync(with: server)
        // The page has a note under its true ids too, of a newer version.
        let true_ = ScanPage(document: d.notebooks[0].id, page: page, hash: String(repeating: "e", count: 64), from: "reMarkable", name: "Plans", folder: ["Home"], place: 1, places: 1, firstSeen: "2026-12-01", written: "2026-12-02", transcript: "page \(page)\n", reader: "scribe")
        let picture = try Blob.seal(Data("p".utf8))
        try server.blobStored(picture.id, bytes: picture.ciphertext.count) { true }
        _ = try server.bring(true_, image: ScanImage(blob: picture, size: 1, width: 10, height: 10))
        Self.write(&d.notebooks[0].pages[0], &rng); d.notebooks[0].turn += 1
        d.sync(); d.transcribe()
        try d.bring(to: server); try mac.sync(with: server); try d.check(server)
        let kept = try #require(try note(page)).ref
        #expect(try kept != first && server.record(first)?.deleted == true)
        try mac.store.perform(.purge, on: first); try mac.sync(with: server)
        let a = try #require(try server.record(image))
        #expect(!a.purged && a.fields["owner"]?.string == kept.description && a.fields["key"]?.string == blob.key)
    }

    /// Both notes suggested the same line, and I turned one down.
    @Test func aToDoIDealtWithStaysSoWhenNotesAreJoined() throws {
        var rng = Rng(state: 12), d = namesakes(&rng, 1)
        d.notebooks[0].pages[0].words += "- [ ] Order bean poles\n"; d.notebooks[0].turn += 1; d.notebooks[1].turn += 1
        d.sync(); d.transcribe()
        // `Desk` dates its pages.
        let now = ISO8601DateFormatter().date(from: "2026-12-05T12:00:00Z")!
        func todos() throws -> [RecordState] { try server.allRecords().filter { $0.ref.type == .todo && !$0.deleted } }
        try d.bring(to: server, now: now); try mac.sync(with: server)
        let first = try #require(try todos().first)
        try mac.store.perform(.set(["state": "dismissed"]), on: first.ref); try mac.sync(with: server)
        let page = d.notebooks[0].pages[0], picture = try Blob.seal(Data("p".utf8))
        try server.blobStored(picture.id, bytes: picture.ciphertext.count) { true }
        _ = try server.bring(ScanPage(document: d.notebooks[0].id, page: page.id, hash: String(repeating: "e", count: 64), from: "reMarkable", name: "Plans", folder: ["Home"], place: 1, places: 1, firstSeen: "2026-12-01", written: "2026-12-02",
                                      transcript: page.words, reader: "scribe"), image: ScanImage(blob: picture, size: 1, width: 10, height: 10), now: now)
        #expect(try todos().count == 2)
        Self.write(&d.notebooks[0].pages[0], &rng); d.notebooks[0].turn += 1
        d.sync(); d.transcribe()
        try d.bring(to: server, now: now); try d.check(server)
        #expect(try todos().map(\.ref) == [first.ref] && todos()[0].fields["state"] == "dismissed")
    }

    /// The first copy of its picture was lost, and a device sends back only the next.
    @Test func aNoteIsKnownByAnyCopyOfItsPicture() throws {
        var rng = Rng(state: 13), d = Desk()
        d.notebooks = [.init(path: "Plans", pages: [Self.page(&rng)])]
        d.sync(); d.transcribe()
        let restored = try ServerStore(path: server.backup().path), note = RecordRef(.note, .v7()), page = d.notebooks[0].pages[0], blob = try Blob.seal(Data("p".utf8))
        try restored.blobStored(blob.id, bytes: blob.ciphertext.count) { true }
        try mac.store.perform(.create(["kind": "handwritten", "title": "Mine", "body": .string(page.words)]), on: note)
        try mac.store.perform(.create(["owner": .string(note.description), "blob": .string(blob.id), "key": .string(blob.key), "mime": "image/png", "size": .int(1)]), on: RecordRef(.attachment, .derived(from: note.id, "scan/image/\(Desk.hash(page))/1")))
        try mac.sync(with: restored)
        try ServerStore.$scanRestorePause.withValue(-60) { try d.bring(to: restored) }
        #expect(try notes(restored).map(\.ref) == [note])
    }

    /// With pictures that can't be compared, what names the whole notebook or its place has to do.
    @Test func anUnchangedNotebookNeedsNoInk() throws {
        let id = UUID(), page = UUID(), other = UUID()
        func book(_ job: String, _ path: String, _ digest: String, _ hashes: [String], own: Bool) -> ScanBook {
            ScanBook(job: job, path: path, digest: digest, name: "Plans", folder: [], pages: hashes.map { .init(hash: $0, ink: nil) }, own: own ? .init(document: id, pages: [page, other], places: [page: 1, other: 2], count: 2) : nil)
        }
        let first = try server.settle([book("Plans", "Home/Plans", "d", ["a", "b"], own: true)])
        #expect(first[0].map { $0?.page } == [page, other])
        // Under another name.
        #expect(try server.settle([book("Home__Plans", "Home/Plans", "d", ["a", "b"], own: false)])[0].map { $0?.page } == [page, other])
        // Those can't be the pictures the list is about.
        #expect(try server.settle([book("Home__Plans", "Home/Plans", "d", ["b", "a"], own: false)])[0].isEmpty)
        // Changed, but where it was, and one page as it was.
        let changed = try server.settle([book("Home__Plans", "Home/Plans", "e", ["n", "b"], own: false)])[0]
        #expect(changed[1]?.page == other && changed[0]?.document == id && changed[0]?.page != page)
    }

    /// The server is restored from before the pages came in; meanwhile the notebook's own file turned up.
    @Test(arguments: [true, false]) func aStandInsNoteIsKnownAfterARestore(deviceFirst: Bool) throws {
        var rng = Rng(state: 4), d = namesakes(&rng, 1)
        let backup = try server.backup()
        try d.bring(to: server); try mac.sync(with: server)
        let page = d.notebooks[0].pages[0].id, ref = try #require(try note(page)).ref
        try mac.store.editNote(ref, body: "page \(page)\nMine.\n"); try mac.sync(with: server)
        Self.write(&d.notebooks[0].pages[0], &rng); d.notebooks[0].turn += 1
        d.sync(); d.transcribe()
        let restored = try ServerStore(path: backup.path)
        try d.bring(to: restored)
        #expect(try notes(restored).isEmpty, "devices come first")
        if deviceFirst { try mac.sync(with: restored) }
        try ServerStore.$scanRestorePause.withValue(-60) {
            try d.bring(to: restored); try mac.sync(with: restored)
            try d.bring(to: restored); try mac.sync(with: restored); try d.bring(to: restored)
        }
        try d.check(restored)
        let body = try #require(try note(page, restored)?.fields["body"]?.string), copies = try notes(restored).flatMap { try [$0.fields["body"]?.string ?? ""] + restored.conflictCopies(of: $0.ref.id) }
        #expect((copies + [body]).contains { $0.contains("Mine.") } && (copies + [body]).contains { $0.contains("- line") }, "\(copies + [body])")
        // The page was written on meanwhile, so there's nothing to tell for sure that the note sent back is of it.
        #expect(try notes(restored).count == 3)
        try mac.sync(with: restored)
        #expect(try mac.agrees(with: restored))
    }

    /// Whatever happens on the tablet, in the job, on my devices and to the server, in any order.
    @Test(arguments: Array(1...histories(60)) + [276, 486, 900, 1075, 1115, 2309, 2461, 2565, 2732, 2965, 3761]) func eachPageIsOneNoteInAnyOrder(seed: Int) throws {
        var rng = Rng(state: UInt64(seed) &* 0x9E37_79B9), d = Desk(), store = server, backup: URL?, mine: [String] = [], log = "seed \(seed):"
        let paths = ["Home/Plans", "Work/Plans", "Plans", "Home/10/26", "Work/10/26", "Work/Lists"]
        func add() {
            guard let path = paths.filter({ p in !d.notebooks.contains { $0.path == p } }).randomElement(using: &rng) else { return }
            d.notebooks.append(.init(path: path, pages: (0..<Int.random(in: 1...3, using: &rng)).map { _ in Self.page(&rng) }))
        }
        add(); add(); add()
        try ServerStore.$scanRestorePause.withValue(-60) {
            for step in 0..<50 {
                mac.wall.ms = UInt64(Date().timeIntervalSince1970 * 1000)
                let i = d.notebooks.indices.randomElement(using: &rng)
                let what = Int.random(in: 0..<23, using: &rng)
                log += " \(what)"
                switch what {
                case 0: add()
                case 1: if let i { d.notebooks[i].pages.insert(Int.random(in: 0..<3, using: &rng) == 0 ? Self.blank() : Self.page(&rng), at: Int.random(in: 0...d.notebooks[i].pages.count, using: &rng)); d.notebooks[i].turn += 1 }
                case 2: if let i, d.notebooks[i].pages.count > 1 { d.notebooks[i].pages.remove(at: Int.random(in: 0..<d.notebooks[i].pages.count, using: &rng)); d.notebooks[i].turn += 1 }
                case 3: if let i, let path = paths.filter({ p in !d.notebooks.contains { $0.path == p } }).randomElement(using: &rng) { d.notebooks[i].path = path; d.notebooks[i].turn += 1 }
                case 4: if let i, d.notebooks.count > 2 { d.notebooks.remove(at: i) }
                case 5...8: if let i { Self.write(&d.notebooks[i].pages[Int.random(in: 0..<d.notebooks[i].pages.count, using: &rng)], &rng); d.notebooks[i].turn += 1 }
                case 9...11: d.sync()
                case 12: d.transcribe { _ in Bool.random(using: &rng) }
                case 13, 14:
                    d.sync(); d.transcribe()
                    try d.bring(to: store)
                    try d.check(store, "\(log)")
                case 15:
                    d.hidden = Set(d.notebooks.flatMap(\.pages).map(\.id).filter { _ in Int.random(in: 0..<3, using: &rng) == 0 })
                    try d.bring(to: store)
                    d.hidden = []
                    try d.check(store, all: false, "\(log)")
                case 16: try mac.sync(with: store)
                case 17:
                    let held = try mac.store.records(.note).filter { !$0.purged && !$0.deleted }.randomElement(using: &rng)
                    if let held {
                        mine.append("mine \(step)")
                        try mac.store.editNote(held.ref, body: (held.fields["body"]?.string ?? "") + "mine \(step)\n")
                        // On the server, or a restore could lose the page and what I wrote on it with it.
                        try mac.sync(with: store)
                    }
                case 18: backup = try store.backup()
                case 20: d.sync(diesAfter: Int.random(in: 1...3, using: &rng))
                case 21: try take(Self.fake(&rng), on: store)
                default: if let b = backup { store = try ServerStore(path: b.path); backup = nil }
                }
            }
            // In the end each notebook is written in by itself, so its own file has been there.
            for i in d.notebooks.indices {
                Self.write(&d.notebooks[i].pages[0], &rng); d.notebooks[i].turn += 1
                d.sync(); d.transcribe(); try d.bring(to: store)
            }
            for _ in 0..<3 { try mac.sync(with: store); try d.bring(to: store) }
            try mac.sync(with: store)
        }
        try d.check(store, "\(log)")
        #expect(try mac.agrees(with: store))
        let kept = try store.allRecords().filter { $0.ref.type == .note }.flatMap { try [$0.fields["body"]?.string ?? ""] + store.conflictCopies(of: $0.ref.id) }
        for line in mine { #expect(kept.contains { $0.contains(line + "\n") }, "\(line) \(log)") }
    }
}
