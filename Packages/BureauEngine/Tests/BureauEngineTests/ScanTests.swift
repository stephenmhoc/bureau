import BureauCore
import Foundation
import GRDB
import Testing
@testable import BureauEngine

/// Handwritten pages brought in from the tablet's folder.
@Suite struct Scans {
    let server: ServerStore, mac = try! Device("mac"), phone = try! Device("phone")
    static let monday = ISO8601DateFormatter().date(from: "2026-12-07T15:00:00Z")!, day: TimeInterval = 86_400
    let page = Self.page("a", text: "Garden plan\n- beds by the wall\n")

    init() throws {
        server = try ServerStore()
        at(Self.monday)
    }

    func at(_ date: Date) { for d in [mac, phone] { d.wall.ms = UInt64(date.timeIntervalSince1970 * 1000) } }

    static func hash(_ c: Character) -> String { String(repeating: c, count: 64) }

    static func page(_ version: Character, _ place: Int = 1, of places: Int = 1, text: String? = nil, written: String = "2026-12-07", document: UUID = UUID()) -> ScanPage {
        ScanPage(document: document, page: UUID(), hash: hash(version), from: "reMarkable", name: "Plans", folder: ["Home"], place: place, places: places,
                 firstSeen: "2026-12-01", written: written, transcript: text, reader: "scribe")
    }

    /// As the importer does it.
    @discardableResult
    func bring(_ page: ScanPage, on date: Date = monday, to store: ServerStore? = nil) throws -> ScanChanges {
        let store = store ?? server
        defer { try? store.dropOldScans(now: date) }
        switch try store.need(of: page, now: date) {
        case .nothing: return ScanChanges()
        case .record: return try store.bring(page, now: date)
        case .image:
            let picture = Data(page.hash.utf8) + Data(UUID().uuidString.utf8), blob = try Blob.seal(picture)
            try store.blobStored(blob.id, bytes: blob.ciphertext.count, now: date) { true }
            return try store.bring(page, image: ScanImage(blob: blob, size: picture.count, width: 1404, height: 1872), now: date)
        }
    }

    func notes(_ store: ServerStore? = nil) throws -> [RecordState] { try (store ?? server).allRecords().filter { $0.ref.type == .note } }
    func todos(_ store: ServerStore? = nil) throws -> [RecordState] { try (store ?? server).allRecords().filter { $0.ref.type == .todo && !$0.purged } }
    func body(_ store: ServerStore? = nil) throws -> String? { try notes(store).first?.fields["body"]?.string }
    /// The pages' pictures that are there still.
    func pictures(_ store: ServerStore? = nil) throws -> [UUID] { try (store ?? server).allRecords().filter { $0.ref.type == .attachment && !$0.purged }.map(\.ref.id) }
    func version(_ page: ScanPage, _ version: Character, _ text: String? = nil, _ written: String? = nil) -> ScanPage {
        var p = page
        (p.hash, p.transcript, p.written) = (Self.hash(version), text, written ?? p.written)
        return p
    }

    @Test func aPageBecomesOneNote() throws {
        var expected = ScanChanges()
        (expected.made, expected.images, expected.texts) = (1, 1, 1)
        #expect(try bring(page) == expected)
        let note = try #require(try notes().first), scan = try #require(Scan(note.fields["scan"]))
        #expect(note.fields["kind"] == "handwritten" && note.fields["title"] == "Plans" && note.fields["body"] == "Garden plan\n- beds by the wall\n")
        #expect(note.createdBy == .system(job: "remarkable"))
        #expect(scan.document == "Plans" && scan.folder == ["Home"] && scan.page == 1 && scan.pages == 1 && scan.written == "2026-12-07" && scan.reader == "scribe")
        let picture = try #require(try server.record(RecordRef(.attachment, scan.image)))
        #expect(picture.fields["owner"] == .string(note.ref.description) && picture.fields["mime"] == "image/png" && picture.fields["width"] == 1404)

        // Again, or on a server started again, there's nothing to do.
        let seq = try server.currentSeq()
        #expect(try server.need(of: page, now: Self.monday) == .nothing && bring(page) == ScanChanges() && server.currentSeq() == seq)
        #expect(try server.bring(page, now: Self.monday) == ScanChanges() && notes().count == 1 && pictures().count == 1)

        try mac.sync(with: server)
        #expect(try mac.agrees(with: server))
        // An agent sees it as any note, by where it is.
        let reader = AgentPolicy(name: "scout", permissions: may("read.notes"), scope: Scope(unfiled: true)), other = AgentPolicy(name: "scout", permissions: may("read.notes"), scope: Scope(areas: [.v7()]))
        #expect(try server.pull(PullRequest(since: 0), as: .agent(reader, session: "s")).records.count == 2)
        #expect(try server.pull(PullRequest(since: 0), as: .agent(other, session: "s")).records.isEmpty)
    }

    /// New pages go to the area Settings names, while it's there. One that's in already stays where I put it.
    @Test func newPagesGoToTheAreaChosenForThem() throws {
        let area = RecordRef(.area, .v7())
        try mac.store.perform(.create(["title": "Work"]), on: area)
        try mac.store.perform(.create([Schema.handwrittenArea: .ref(area.id)]), on: Schema.settings)
        try mac.sync(with: server)
        try bring(page)
        let note = try #require(try notes().first)
        #expect(note.fields["area"] == .ref(area.id))
        try mac.sync(with: server)
        try mac.store.perform(.set(["area": .null]), on: note.ref)
        try mac.sync(with: server)
        try bring(version(page, "b", "Garden plan\n", "2026-12-08"), on: Self.monday + Self.day)
        #expect(try server.record(note.ref)?.fields["area"] ?? .null == .null)
        try mac.store.perform(.delete, on: area)
        try mac.sync(with: server)
        try bring(Self.page("c", text: "Later"))
        #expect(try notes().allSatisfy { ($0.fields["area"] ?? .null).isNull }, "an area that's gone takes none")
    }

    @Test func theImageComesFirstAndTheTranscriptLater() throws {
        var p = page
        p.transcript = nil
        try bring(p)
        #expect(try body() == "" && Scan(notes()[0].fields["scan"])?.reader == nil)
        try mac.sync(with: server)
        try mac.store.editNote(notes()[0].ref, body: "Mine.\n")
        try mac.sync(with: server)
        try bring(page, on: Self.monday + Self.day)
        #expect(try body() == "Mine.\nGarden plan\n- beds by the wall\n" && Scan(notes()[0].fields["scan"])?.reader == "scribe" && pictures().count == 1)
        // Reading it isn't writing on it: it's still Monday's.
        #expect(try notes()[0].clocks["body"]!.date <= Self.monday + 60)
    }

    @Test func whatICorrectedStays() throws {
        try bring(page)
        try mac.sync(with: server)
        let ref = try notes()[0].ref
        try mac.store.editNote(ref, body: "Garden plan\n- beds by the well\n\nAsk about gravel.\n")
        try mac.store.perform(.set(["title": "The garden", "tags": .array(["garden"])]), on: ref)
        try mac.sync(with: server)
        // More on the page, and read again: what's new is merged in.
        try bring(version(page, "b", "Garden plan\n- beds by the wall\n- a bench\n"))
        #expect(try body()?.contains("- beds by the well\n") == true && body()?.contains("- a bench\n") == true && body()?.contains("Ask about gravel.") == true)
        #expect(try server.conflictCopies(of: ref.id).isEmpty && notes()[0].fields["title"] == "The garden" && notes()[0].fields["tags"] == .array(["garden"]))
        // The line I corrected, read in other marks: nothing in it is news.
        try bring(version(page, "c", "Garden plan\n- Beds by the well.\n- a bench\n"))
        #expect(try server.conflictCopies(of: ref.id).isEmpty && body()?.contains("- beds by the well\n") == true)
        // Something else there now. Mine stays, and what it says is kept beside it, only the last time.
        try bring(version(page, "d", "Garden plan\n- Beds behind the shed\n- a bench\n"))
        #expect(try body()?.contains("- beds by the well\n") == true && server.conflictCopies(of: ref.id).count == 1 && notes()[0].fields[Schema.conflicts] == 1)
        try bring(version(page, "e", "Garden plan\n- Beds along the path\n- a bench\n"))
        #expect(try notes()[0].fields[Schema.conflicts] == 1 && server.conflictCopies(of: ref.id).last?.contains("along the path") == true)
        try mac.sync(with: server)
        #expect(try mac.agrees(with: server))
    }

    @Test func whatWasReadAsICorrectedItIsNoConflict() throws {
        try bring(page)
        try mac.sync(with: server)
        let ref = try notes()[0].ref
        try mac.store.editNote(ref, body: "Garden plan\n- beds by the well\n")
        try mac.sync(with: server)
        try bring(version(page, "b", "Garden plan\n- beds by the well.\n- a bench\n"))
        #expect(try body() == "Garden plan\n- beds by the well\n- a bench\n" && server.conflictCopies(of: ref.id).isEmpty)
    }

    @Test func anOldNotebookIsDatedByItsPages() throws {
        try bring(Self.page("a", text: "x\n", written: "2025-03-15"))
        let note = try notes()[0], day = ISO8601DateFormatter().date(from: "2025-03-15T12:00:00Z")!
        #expect(abs(note.clocks["body"]!.date.timeIntervalSince(day)) < Self.day && note.clocks["title"]! < note.clocks["body"]!)
    }

    /// Lost with the server, brought in again with more on it, before the device that has my edit is back.
    @Test func neitherMyEditNorThePageIsLostInARestore() throws {
        let backup = try server.backup()
        try bring(page)
        try mac.sync(with: server)
        at(Self.monday + 60)
        let ref = try notes()[0].ref
        try mac.store.editNote(ref, body: "Garden plan\n- beds by the wall\nMine.\n")
        try mac.sync(with: server)
        let restored = try ServerStore(path: backup.path)
        try ServerStore.$scanRestorePause.withValue(-60) { _ = try bring(version(page, "b", "Garden plan\n- beds by the wall\n- a bench\n"), on: Date(), to: restored) }
        try mac.sync(with: restored)
        let words = try #require(try body(restored)), all = try [words] + restored.conflictCopies(of: ref.id)
        #expect(all.contains { $0.contains("Mine.") } && all.contains { $0.contains("- a bench") }, "\(all)")
        #expect(try mac.agrees(with: restored))
    }

    @Test func aPageWrittenOnGetsANewPicture() throws {
        try bring(page)
        let first = try pictures()[0], ref = try notes()[0].ref
        try bring(version(page, "b", nil, "2026-12-09"), on: Self.monday + 2 * Self.day)
        let second = try pictures()
        #expect(try second.count == 1 && second != [first] && Scan(notes()[0].fields["scan"])?.image == second[0])
        #expect(try server.record(RecordRef(.attachment, first))?.purged == true && body()?.isEmpty == false && Scan(notes()[0].fields["scan"])?.reader == "scribe")
        #expect(try notes()[0].clocks["body"]!.date > Self.monday + Self.day, "dated by when it was written on")
        // As it was at first: another picture, since that one's gone for good.
        try bring(page, on: Self.monday + 3 * Self.day)
        #expect(try pictures().count == 1 && notes().count == 1)

        // The tidy keeps it for as long as the note, and drops the others' bytes.
        #expect(try server.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM blob") } == 3)
        let files = try server.db.read { try Row.fetchAll($0, sql: "SELECT id, bytes FROM blob") }.reduce(into: [String: Int]()) { $0[$1["id"]] = $1["bytes"] }
        var gone: [String] = []
        for days in [4.0, 40, 200] { _ = try server.sweepBlobs(files: { files.filter { !gone.contains($0.key) } }, now: Self.monday + days * Self.day) { gone.append($0) } }
        #expect(gone.count == 2)
        #expect(try pictures().count == 1)

        // One I've put in a text stays.
        let shown = try pictures()[0]
        try mac.sync(with: server)
        try mac.store.perform(.create(["kind": "note", "body": .string(AttachmentLink.markdown(shown))]), on: RecordRef(.note, .v7()))
        try mac.sync(with: server)
        try bring(version(page, "c"), on: Self.monday + 5 * Self.day)
        #expect(try pictures().contains(shown) && pictures().count == 2)
        // Deleting the note for good takes its picture along.
        try mac.sync(with: server)
        let image = try #require(Scan(server.record(ref)?.fields["scan"])?.image)
        try mac.store.perform(.delete, on: ref); try mac.store.perform(.purge, on: ref)
        try mac.sync(with: server)
        #expect(try server.record(RecordRef(.attachment, image))?.purged == true)
        #expect(try server.db.read { try Bool.fetchOne($0, sql: "SELECT transcript IS NULL AND title IS NULL FROM scan_page") } == true, "and its words")
    }

    @Test func aLostPictureIsBroughtInAgain() throws {
        try bring(page)
        _ = try server.sweepBlobs(files: { [:] }, now: Self.monday) { _ in }
        #expect(try server.need(of: page, now: Self.monday) == .image)
        try bring(page)
        #expect(try pictures().count == 1 && server.need(of: page, now: Self.monday) == .nothing)
    }

    @Test func namesFollowTheNotebookUntilIGiveMyOwn() throws {
        let one = Self.page("a", text: "x\n"), two = Self.page("b", 2, of: 2, text: "y\n", document: one.document)
        try bring(one); try bring(two)
        var moved = one
        (moved.places, moved.name, moved.folder) = (2, "Ideas", [])
        let edited = try notes()[0].clocks["body"]
        try bring(moved, on: Self.monday + Self.day)
        let note = try #require(try notes().first { $0.fields["body"] == "x\n" })
        #expect(note.fields["title"] == "Ideas, page 1" && Scan(note.fields["scan"])?.folder == [] && note.clocks["body"] == edited)
        #expect(try notes().first { $0.fields["body"] == "y\n" }?.fields["title"] == "Plans, page 2")
    }

    @Test func whatIDeletedStaysGoneUntilIWriteOnIt() throws {
        try bring(page)
        try mac.sync(with: server)
        let ref = try notes()[0].ref
        try mac.store.perform(.delete, on: ref)
        try mac.sync(with: server)
        var renamed = version(page, "a", "read again\n")
        renamed.name = "Other"
        try bring(renamed)
        #expect(try notes()[0].deleted)
        // Written on: it comes back, as any deleted note that's written in.
        try bring(version(page, "b", "Garden plan\n- a pond\n"))
        #expect(try !notes()[0].deleted && notes().count == 1 && body() == "Garden plan\n- a pond\n" && pictures().count == 1)

        try mac.sync(with: server)
        try mac.store.perform(.delete, on: ref); try mac.store.perform(.purge, on: ref)
        try mac.sync(with: server)
        try bring(version(page, "b", "read again\n"))
        #expect(try notes().filter { !$0.deleted }.isEmpty)
        try bring(version(page, "c", "More\n"))
        let back = try notes().filter { !$0.deleted }
        #expect(back.count == 1 && back[0].ref != ref && back[0].fields["body"] == "More\n")
        #expect(try bring(version(page, "c", "More\n")) == ScanChanges())
    }

    /// The server knows nothing of the page after a restore, but the note a device sends back has its old picture.
    @Test func whatIDeletedAndWroteOnComesBackAfterARestoreToo() throws {
        let backup = try server.backup()
        try bring(page); try mac.sync(with: server)
        let ref = try notes()[0].ref
        try mac.store.perform(.delete, on: ref); try mac.sync(with: server)
        let restored = try ServerStore(path: backup.path), now = Date()
        try mac.sync(with: restored)
        try ServerStore.$scanRestorePause.withValue(-60) {
            #expect(try restored.need(of: page, now: now) == .record)
            #expect(try restored.need(of: version(page, "b"), now: now) == .image)
            try bring(version(page, "b", "Garden plan\n- a pond\n"), on: now, to: restored)
            #expect(try notes(restored).map(\.ref) == [ref] && !notes(restored)[0].deleted)
            // Nobody knows what I changed in it, so its text stays as well.
            let texts = try [#require(try body(restored))] + restored.conflictCopies(of: ref.id)
            #expect(texts.contains { $0.contains("- a pond") }, "\(texts)")
            try mac.store.perform(.delete, on: ref); try mac.sync(with: restored)
            try bring(version(page, "b", "Garden plan\n- a pond\n"), on: now, to: restored)
            #expect(try notes(restored)[0].deleted)
        }
    }

    /// What's written on a page may look like a link to an image of another note. That gives it no right to the image.
    @Test func aLinkOnAPageIsNotMine() throws {
        let other = RecordRef(.note, .v7()), image = RecordRef(.attachment, .v7()), blob = try Blob.seal(Data("x".utf8))
        try server.blobStored(blob.id, bytes: blob.ciphertext.count) { true }
        try mac.store.perform(.create(["kind": "note", "title": "Other", "body": ""]), on: other)
        try mac.store.perform(.create(["owner": .string(other.description), "blob": .string(blob.id), "key": .string(blob.key), "mime": "image/png", "size": .int(1)]), on: image)
        try mac.sync(with: server)
        try bring(version(page, "a", "![](\(AttachmentLink.url(image.id)))\n"))
        // Read again with more in it, which is an edit.
        try bring(version(page, "a", "![](\(AttachmentLink.url(image.id)))\nMore\n"))
        try mac.store.perform(.delete, on: other); try mac.store.perform(.purge, on: other); try mac.sync(with: server)
        #expect(try server.record(image)?.purged == true)
    }

    /// Lines without end are not worth comparing, inside a transaction that everyone waits for.
    @Test func textThatsTooLongToCompareIsQuick() throws {
        func lines(_ c: String) -> String { (0..<20_000).map { "\(c)\($0)\n" }.joined() }
        try bring(version(page, "a", lines("a"))); try mac.sync(with: server)
        try mac.store.editNote(notes()[0].ref, body: lines("b")); try mac.sync(with: server)
        let start = ContinuousClock.now
        try bring(version(page, "b", lines("c")))
        #expect(ContinuousClock.now - start < .seconds(20))
        #expect(try body() == lines("b"))
        #expect(ServerStore.shared(lines("a"), lines("b")) == "" && ServerStore.shared("a\nb\nc\n", "a\nc\nd\n") == "a\nc\n")
    }

    // MARK: To-dos

    @Test func eachLineToDoIsSuggestedOnce() throws {
        let mine = RecordRef(.todo, .v7()), done = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Order the gravel!", "state": "open"]), on: mine)
        try mac.store.perform(.create(["title": "Sweep", "state": "completed", "completedAt": "2026-11-01T10:00:00Z"]), on: done)
        try mac.sync(with: server)
        let text = "Garden\n- [ ] Call Dan about the shed\n- [ ] order the  gravel\n- [x] Buy twine\n* [ ] Sweep\n- [ ] ...\n"
        #expect(try bring(version(page, "a", text)).todos == 2)
        let note = try notes()[0], made = try todos().filter { $0.createdBy == .system(job: "remarkable") }
        #expect(Set(made.map { $0.fields["title"]?.string }) == ["Call Dan about the shed", "Sweep"])
        #expect(made.allSatisfy { $0.fields["state"] == "suggested" && $0.fields["source"]?.string?.hasPrefix("scan:\(note.ref.id.uuidString.lowercased())#") == true })
        let links = try server.allRecords().filter { $0.ref.type == .link }
        #expect(links.count == 3 && links.allSatisfy { $0.fields["to"] == .string(note.ref.description) })
        #expect(links.first { $0.fields["from"] == .string(mine.description) }?.fields["kind"] == "same")

        // Turned down, deleted, added and renamed: none comes again, however it's read.
        try mac.sync(with: server)
        let dan = try #require(made.first { $0.fields["title"] != "Sweep" }).ref, sweep = try #require(made.first { $0.fields["title"] == "Sweep" }).ref
        try mac.store.perform(.set(["state": "dismissed"]), on: dan)
        try mac.store.perform(.delete, on: sweep); try mac.store.perform(.purge, on: sweep)
        try mac.store.perform(.delete, on: mine)
        try mac.sync(with: server)
        #expect(try bring(version(page, "b", text + "- [ ] Find the hose\n")).todos == 1)
        #expect(try bring(version(page, "c", text.replacingOccurrences(of: "Call Dan about", with: "Call Dana about") + "- [ ] Find the hose.\n")).todos == 0)
        #expect(try bring(version(page, "d", text)).todos == 0)
        // A line like one that's still there is another.
        #expect(try bring(version(page, "e", text + "- [ ] Call Dag about the shed\n")).todos == 1)
        try mac.sync(with: server)
        #expect(try mac.agrees(with: server))
    }

    @Test func aPileOfPagesFillsOnlySoMuchOfADay() throws {
        let document = UUID(), pages = (1...30).map { n in Self.page("a", n, of: 30, text: "- [ ] Thing \(n) of the pile\n- [ ] Other matter \(n)\n", document: document) }
        #expect(try pages.reduce(0) { try $0 + bring($1).todos } == 20)
        #expect(try notes().count == 30 && pages.reduce(0) { try $0 + bring($1).todos } == 0)
        #expect(try pages.reduce(0) { try $0 + bring($1, on: Self.monday + Self.day).todos } == 20)
        #expect(try pages.reduce(0) { try $0 + bring($1, on: Self.monday + 2 * Self.day).todos } == 20)
        #expect(try pages.allSatisfy { try server.need(of: $0, now: Self.monday + 3 * Self.day) == .nothing } && todos().count == 60)
    }

    /// An old notebook's are done by now, or won't be.
    @Test func onlyWhatWasWrittenLatelyIsSuggested() throws {
        let old = Self.page("a", text: "- [ ] Paint the fence\n- [ ] Order the gravel\n", written: "2026-11-06"), mine = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Order the gravel", "state": "open"]), on: mine); try mac.sync(with: server)
        #expect(try bring(old).todos == 0 && todos().count == 1)
        #expect(try server.need(of: old, now: Self.monday) == .nothing)
        #expect(try server.allRecords().contains { $0.ref.type == .link && $0.fields["from"] == .string(mine.description) }, "one I have is linked all the same")
        // Written on since: only the new line is about now.
        #expect(try bring(version(old, "b", old.transcript! + "- [ ] Call Dan about the shed\n", "2026-12-07")).todos == 1)
        #expect(try todos().contains { $0.fields["title"] == "Call Dan about the shed" } && todos().count == 2)
        #expect(try bring(Self.page("a", text: "- [ ] Buy twine\n", written: "2026-11-08")).todos == 1)
        // Its folder has forgotten since when it has it. And one that's written on isn't read by what it said before.
        #expect(try bring(version(old, "b", old.transcript! + "- [ ] Call Dan about the shed\n- [ ] Oil the gate\n", "2026-12-07")).todos == 1)
        let reset = Self.page("a", written: "2026-11-01")
        try bring(reset)
        #expect(try bring(version(reset, "a", "- [ ] Prune the roses\n", "2026-12-07")).todos == 0)
        // One that waited its turn for too long doesn't get it.
        let pile = Self.page("a", text: (1...30).map { "- [ ] Matter \($0) of the pile\n" }.joined())
        #expect(try bring(pile).todos == 17 && bring(pile, on: Self.monday + 40 * Self.day).todos == 0)
        #expect(try server.need(of: pile, now: Self.monday + 41 * Self.day) == .nothing)
        let crossed = Self.page("a", text: (1...30).map { "- [ ] Thing \($0) to cross out\n" }.joined() + "- [ ] Water the lemon tree\n", written: "2027-01-20"), later = Self.monday + 44 * Self.day
        #expect(try bring(crossed, on: later).todos == 20)
        #expect(try bring(version(crossed, "b"), on: later + Self.day).todos == 0, "it hasn't been read since")
        #expect(try bring(version(crossed, "b", "- [ ] Water the lemon tree\n"), on: later + Self.day).todos == 1)
    }

    // MARK: Restores

    /// From a backup of before the page came in, or after. Its devices still have it, with what I did to it.
    @Test(arguments: [true, false], [true, false]) func aRestoredServerMakesNoneTwice(wasIn: Bool, devicesFirst: Bool) throws {
        let gone = Self.page("a", text: "Thrown away\n"), text = "Garden plan\n- beds by the wall\n- [ ] Call Dan about the shed\n"
        if wasIn { try bring(version(page, "a", text)); try bring(gone) }
        let backup = try server.backup()
        try bring(version(page, "a", text)); try bring(gone)
        try mac.sync(with: server); try phone.sync(with: server)
        at(Self.monday + 60)
        let ref = try #require(try notes().first { $0.fields["body"]?.string?.hasPrefix("Garden") == true }).ref, trash = try #require(try notes().first { $0.ref != ref }).ref
        try mac.store.perform(.set(["title": "The garden"]), on: ref)
        try mac.store.editNote(ref, body: text + "\nMine.\n")
        try mac.store.perform(.set(["state": "dismissed"]), on: todos()[0].ref)
        try mac.store.perform(.delete, on: trash)
        try mac.sync(with: server)
        // And I wrote on it two days later.
        let later = version(page, "b", text + "- a bench\n", "2026-12-09"), wednesday = Self.monday + 2 * Self.day
        try bring(later, on: wednesday)
        try mac.sync(with: server); try phone.sync(with: server)
        let before = try notes().count

        let restored = try ServerStore(path: backup.path), now = Date()
        func importer(_ date: Date) throws { for p in [later, gone] { try bring(p, on: date, to: restored) } }
        if !devicesFirst { try importer(now) }
        try phone.sync(with: restored); try mac.sync(with: restored)
        try importer(now)
        try importer(now + 2 * ServerStore.scanRestorePause)
        try mac.sync(with: restored); try phone.sync(with: restored)
        #expect(try mac.agrees(with: restored) && phone.agrees(with: restored))
        #expect(try mac.store.rejected().isEmpty && phone.store.rejected().isEmpty)

        let note = try #require(try restored.record(ref)), scan = try #require(Scan(note.fields["scan"]))
        #expect(try notes(restored).count == before && restored.record(trash)?.deleted == true)
        let words = try #require(note.fields["body"]?.string)
        #expect(note.fields["title"] == "The garden" && words.components(separatedBy: "Mine.").count == 2 && words.components(separatedBy: "a bench").count == 2 && words.components(separatedBy: "Garden plan").count == 2, "\(words)")
        #expect(try restored.conflictCopies(of: ref.id).isEmpty)
        #expect(try pictures(restored).filter { try restored.record(RecordRef(.attachment, $0))?.fields["owner"] == .string(ref.description) } == [scan.image])
        #expect(try todos(restored).count == 1 && todos(restored)[0].fields["state"] == "dismissed")
        #expect(try restored.need(of: later, now: now + 2 * ServerStore.scanRestorePause) == .nothing)
    }

    /// The page is back before the only device that has what I did to it. The job may also have forgotten since when it has it,
    /// which gives the note another id.
    @Test(arguments: [false, true], ["2026-12-01", "2026-12-20"]) func aLateDeviceStillHasItsSay(isDeleted: Bool, firstSeen: String) throws {
        let backup = try server.backup(), area = RecordRef(.area, .v7()), page = Self.page("a", text: "Garden plan\n- [ ] Call Dan about the shed\n", written: "2026-12-02")
        try bring(page); try phone.sync(with: server)
        let ref = try notes()[0].ref
        at(ISO8601DateFormatter().date(from: "2026-12-02T09:00:00Z")!)
        if isDeleted { try phone.store.perform(.delete, on: ref) } else {
            try phone.store.perform(.create(["title": "Home"]), on: area)
            try phone.store.perform(.set(["title": "The garden", "area": .string(area.id.uuidString.lowercased())]), on: ref)
        }
        try phone.store.perform(.set(["state": "dismissed"]), on: todos()[0].ref)

        let restored = try ServerStore(path: backup.path), now = Date() + 2 * ServerStore.scanRestorePause
        var again = page
        (again.firstSeen, again.written) = (firstSeen, firstSeen == "2026-12-20" ? firstSeen : page.written)
        func importer() throws {
            try bring(again, on: now, to: restored)
            for s in try restored.strayScans() { try restored.gather(s.note, now: now) }
        }
        try importer(); try importer()
        try phone.sync(with: restored); try importer(); try phone.sync(with: restored); try mac.sync(with: restored)
        #expect(try phone.agrees(with: restored) && mac.agrees(with: restored))
        let left = try notes(restored).filter { !$0.deleted }
        #expect(left.count == (isDeleted ? 0 : 1))
        if !isDeleted { #expect(left[0].fields["title"] == "The garden" && left[0].fields["area"]?.string?.lowercased() == area.id.uuidString.lowercased()) }
        #expect(try todos(restored).filter { !$0.deleted && $0.fields["state"] == "suggested" }.isEmpty)
        try importer()
        #expect(try notes(restored).filter { !$0.deleted }.count == left.count)
    }

    /// Everyone writes at random, apart, and ends up with the same, with every line I wrote somewhere.
    @Test(arguments: 1...histories(12)) func importsRacingMyEditsConverge(seed: Int) throws {
        var rng = Rng(state: UInt64(seed) &* 0x9E37_79B9), pages = (0..<3).map { Self.page("a", $0 + 1, of: 3) }, mine: [(line: String, note: RecordRef)] = []
        for step in 0..<120 {
            let i = Int.random(in: 0..<3, using: &rng), d = [mac, phone].randomElement(using: &rng)!, date = Self.monday + Double(step) * 600
            d.wall.ms = UInt64(date.timeIntervalSince1970 * 1000)
            let held = try d.store.records(.note).filter { !$0.purged && !$0.deleted }.randomElement(using: &rng)
            switch Int.random(in: 0..<10, using: &rng) {
            case 0: pages[i] = version(pages[i], Array("abcdef").randomElement(using: &rng)!, nil)
            case 1, 2:
                pages[i].transcript = (0..<4).map { "line \($0) \(Int.random(in: 0..<3, using: &rng))\n" }.joined() + "- [ ] do \(Int.random(in: 0..<9, using: &rng))\n"
            case 3, 4: try bring(pages[i], on: date)
            case 5, 6:
                guard let held else { continue }
                var lines = TextMerge.lines(held.fields["body"]?.string ?? "").map(String.init)
                let line = "mine \(step)\n"
                lines.insert(line, at: Int.random(in: 0...lines.count, using: &rng))
                try d.store.editNote(held.ref, body: lines.joined())
                mine.append((line, held.ref))
            case 7: if let held { try d.store.perform(.delete, on: held.ref) }
            default: try d.sync(with: server)
            }
        }
        for _ in 0..<2 { for d in [mac, phone] { try d.sync(with: server) } }
        for p in pages { try bring(p, on: Self.monday + 2 * Self.day) }
        for d in [mac, phone] { try d.sync(with: server) }
        #expect(try mac.agrees(with: server) && phone.agrees(with: server) && notes().count <= 3)
        for (line, note) in mine {
            let kept = try [server.record(note)?.fields["body"]?.string ?? ""] + server.conflictCopies(of: note.id)
            #expect(kept.contains { $0.contains(line) }, "\(line)")
        }
        for p in pages { #expect(try server.need(of: p, now: Self.monday + 2 * Self.day) == .nothing) }
    }
}
