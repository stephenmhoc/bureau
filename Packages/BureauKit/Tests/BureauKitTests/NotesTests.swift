import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

@MainActor
struct NotesTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))

    /// A pull that carries another device's version of a note.
    private func arrive(_ id: UUID, _ change: (inout RecordState) -> Void) throws {
        var s = try #require(try library.store.record(RecordRef(.note, id)))
        change(&s)
        s.seq += 1
        s.updatedBy = .agent(agent: "Claude Code", session: "s")
        try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
        library.reload()
    }

    /// Clears the outbox, as a finished sync does.
    private func synced(_ id: UUID) throws {
        let ops = try library.store.pending()
        try library.store.acknowledge(Dictionary(uniqueKeysWithValues: ops.map { ($0.id, .applied(seq: 1)) }))
        var s = try #require(try library.store.record(RecordRef(.note, id)))
        s.seq = 1
        try library.store.apply(PullResponse(records: [s], cursor: 1, more: false))
        library.reload()
    }

    @Test func typingWhileAnotherChangeArrivesKeepsBoth() throws {
        let id = try #require(library.addNote("Trip", body: "one\ntwo\nthree\n"))
        try synced(id)
        let session = try #require(library.noteSession(id))
        session.edit(text: "one\ntwo\nthree, mine\n")
        try arrive(id) { $0.fields["body"] = "one, theirs\ntwo\nthree\n" }
        #expect(session.text == "one, theirs\ntwo\nthree, mine\n")
        #expect(library.snapshot.note(id)?.body == session.text)
        #expect(session.conflict == nil)
        #expect(!session.hasUnsavedChanges)
    }

    /// The editor saved from text it took before the change landed, which must not undo that change.
    @Test func savingFromAnOlderTextDoesNotUndoWhatArrived() throws {
        let id = try #require(library.addNote("Trip", body: "one\ntwo\nthree\n"))
        try synced(id)
        try arrive(id) { $0.fields["body"] = "one, theirs\ntwo\nthree\n" }
        try library.store.editNote(RecordRef(.note, id), body: "one\ntwo\nthree, mine\n", seen: "one\ntwo\nthree\n")
        library.reload()
        #expect(library.snapshot.note(id)?.body == "one, theirs\ntwo\nthree, mine\n")
    }

    @Test func aLineChangedInTwoPlacesOffersMineBack() throws {
        let id = try #require(library.addNote("Trip", body: "one\ntwo\n"))
        try synced(id)
        let session = try #require(library.noteSession(id))
        session.edit(text: "one, mine\ntwo\n")
        try arrive(id) { $0.fields["body"] = "one, theirs\ntwo\n" }
        #expect(session.text == "one, theirs\ntwo\n")
        #expect(session.conflict == "one, mine\ntwo\n")
        session.keepMine()
        #expect(session.conflict == nil)
        #expect(library.snapshot.note(id)?.body == "one, mine\ntwo\n")
    }

    /// Keep Mine is about the lines that clash. What else came with the other version isn't mine to lose.
    @Test(arguments: [true, false]) func keepingMineKeepsTheOtherChangesThatArrived(saved: Bool) throws {
        let id = try #require(library.addNote("Trip", body: "one\n\ntwo\n\nthree\n\nfour\n\nend\n"))
        try synced(id)
        let session = try #require(library.noteSession(id))
        session.edit(text: "one, mine\n\ntwo\n\nthree\n\nfour, mine too\n\nend\n")
        if saved { session.save() }
        try arrive(id) { $0.fields["body"] = "one, theirs\n\ntwo, theirs\n\nthree\n\nfour\n\nend\nfive, theirs\n" }
        #expect(session.conflict != nil)
        // Typed over the other version before choosing, on the line that clashed and on another.
        session.edit(text: session.text.replacingOccurrences(of: "one, theirs", with: "one, theirs still").replacingOccurrences(of: "three", with: "three, since"))
        session.keepMine()
        #expect(session.conflict == nil)
        #expect(session.text == library.snapshot.note(id)?.body)
        for line in ["one, mine", "two, theirs", "three, since", "four, mine too", "five, theirs"] {
            #expect(session.text.components(separatedBy: "\n").filter { $0 == line }.count == 1, "\(line)")
        }
        #expect(!session.text.contains("theirs still"))
    }

    /// An input method was composing when the change arrived, so the editor's text is based on the one before it.
    /// The usual case: written here already when the other change to the same line turns out to have got there first.
    @Test(arguments: [true, false]) func aSavedLineThatLosesIsOfferedBackToo(sent: Bool) throws {
        let id = try #require(library.addNote("Trip", body: "one\ntwo\n"))
        try synced(id)
        let session = try #require(library.noteSession(id))
        session.edit(text: "one, mine\ntwo\n")
        session.save()
        if sent {
            let ops = try library.store.pending()
            try library.store.acknowledge(Dictionary(uniqueKeysWithValues: ops.map { ($0.id, .merged(seq: 2, conflicts: 1)) }))
            library.reload()
        }
        try arrive(id) { $0.fields["body"] = "one, theirs\ntwo\n"; $0.seq = 2; if sent { $0.fields["conflicts"] = 1 } }
        #expect(session.text == "one, theirs\ntwo\n")
        #expect(session.conflict == "one, mine\ntwo\n")
        session.edit(text: "one, theirs\ntwo\nthree\n")
        session.keepMine()
        // What was typed since stays.
        #expect(session.text == "one, mine\ntwo\nthree\n")
    }

    /// Once the server has it, a later change to the same line is just a change.
    @Test func aDeliveredLineChangedLaterIsNoConflict() throws {
        let id = try #require(library.addNote("Trip", body: "one\ntwo\n"))
        try synced(id)
        let session = try #require(library.noteSession(id))
        session.edit(text: "one, mine\ntwo\n")
        session.save()
        let ops = try library.store.pending()
        try library.store.acknowledge(Dictionary(uniqueKeysWithValues: ops.map { ($0.id, .applied(seq: 2)) }))
        try arrive(id) { $0.fields["body"] = "one, mine\ntwo\n" }
        try arrive(id) { $0.fields["body"] = "one, later\ntwo\n" }
        #expect(session.text == "one, later\ntwo\n" && session.conflict == nil)
    }

    // MARK: Against a real server

    /// A server in this process, for `library` and another device.
    @MainActor
    final class Pair {
        let server = try! ServerStore()
        let library: Library, other = try! ReplicaStore(actor: .user(device: "phone"), node: "phone")

        init(_ library: Library) { self.library = library }

        func push(_ store: ReplicaStore) throws {
            guard case .user(let name) = store.actor else { return }
            try store.acknowledge(server.push(store.pending(), as: .device(name: name, scope: .all)))
        }
        func pull(_ store: ReplicaStore) throws {
            guard case .user(let name) = store.actor else { return }
            try store.apply(server.pull(store.nextPull(), as: .device(name: name, scope: .all)))
        }
        func sync() throws {
            for _ in 0..<2 { for s in [library.store, other] { try push(s); try pull(s) } }
            library.reload()
        }
        func theirs(_ id: UUID, _ change: (String) -> String) throws {
            let ref = RecordRef(.note, id)
            try other.editNote(ref, body: change(try #require(try other.record(ref)?.fields["body"]?.string)))
        }
    }

    /// Typing on, on a line of mine that isn't delivered yet, while something arrives for another line.
    @Test func whatArrivesElsewhereIsNoConflictWithMyOwnTyping() throws {
        let id = try #require(library.addNote("Trip", body: "one\ntwo\nthree\n")), pair = Pair(library)
        try pair.sync()
        let session = try #require(library.noteSession(id))
        session.edit(text: "one\ntwo\nthree, mi\n")
        session.save()
        try pair.theirs(id) { $0.replacingOccurrences(of: "one", with: "one, theirs") }
        try pair.push(pair.other)
        session.edit(text: "one\ntwo\nthree, mine\n")
        // Pulled, and not read by the library yet.
        try pair.pull(library.store)
        session.save()
        #expect(session.text == "one, theirs\ntwo\nthree, mine\n" && session.conflict == nil)
        // And again, on the line that arrived.
        try pair.theirs(id) { $0.replacingOccurrences(of: "theirs", with: "theirs again") }
        try pair.push(pair.other)
        try pair.pull(library.store)
        library.reload()
        #expect(session.text == "one, theirs again\ntwo\nthree, mine\n" && session.conflict == nil)
    }

    /// A word that was being composed when the question came up, on the very line it's about, is mine too.
    @Test func keepMineHasTheWordStillBeingComposed() throws {
        let id = try #require(library.addNote("Trip", body: "one\ntwo\n")), pair = Pair(library)
        try pair.sync()
        let session = try #require(library.noteSession(id))
        session.edit(text: "one, mine\ntwo\n")
        session.save()
        try pair.theirs(id) { $0.replacingOccurrences(of: "one", with: "one, theirs") }
        try pair.push(pair.other)
        try pair.sync()
        #expect(session.conflict == "one, mine\ntwo\n" && session.text == "one, theirs\ntwo\n")
        // The editor couldn't take that in, and hands over what it has when the word is done.
        session.edit(text: "one, mine 言葉\ntwo\n", from: "one, mine\ntwo\n")
        #expect(session.text == "one, theirs\ntwo\n")
        session.keepMine()
        #expect(session.text == "one, mine 言葉\ntwo\n" && session.conflict == nil)
        try pair.sync()
        #expect(try pair.other.record(session.ref)?.fields["body"] == "one, mine 言葉\ntwo\n")
    }

    /// Swift calls both ways of writing an é equal, but they're different lengths to an editor, and a change from one to the other is a change.
    @Test func anAccentWrittenAnotherWayIsStored() throws {
        func bytes(_ s: String?) -> [UInt8] { Array((s ?? "").utf8) }
        let whole = "caf\u{E9}\ntwo\n", parts = "cafe\u{301}\ntwo\n"
        let id = try #require(library.addNote("Trip", body: whole)), pair = Pair(library)
        try pair.sync()
        let session = try #require(library.noteSession(id))
        session.edit(text: parts)
        #expect(bytes(session.text) == bytes(parts) && session.hasUnsavedChanges)
        session.save()
        #expect(bytes(session.text) == bytes(parts) && !session.hasUnsavedChanges)
        #expect(bytes(library.snapshot.note(id)?.body) == bytes(parts))
        try pair.sync()
        for store in [library.store, pair.other] { #expect(bytes(try store.record(session.ref)?.fields["body"]?.string) == bytes(parts)) }
        // Beside a change to another line from elsewhere, and arriving from there.
        try pair.theirs(id) { _ in "caf\u{E9}\ntwo\n" }
        try pair.sync()
        #expect(bytes(session.text) == bytes(whole) && session.conflict == nil)
        try pair.theirs(id) { $0 + "three\n" }
        try pair.push(pair.other)
        session.edit(text: parts)
        session.save()
        try pair.sync()
        #expect(bytes(session.text) == bytes(parts + "three\n") && session.conflict == nil)
    }

    /// Mine reached the server cleanly, and someone went on from it before I heard: that's no disagreement.
    @Test func goingOnFromMineIsNoConflict() throws {
        let id = try #require(library.addNote("Trip", body: "one\ntwo\n")), pair = Pair(library)
        try pair.sync()
        let session = try #require(library.noteSession(id))
        session.edit(text: "one, mine\ntwo\n")
        session.save()
        try pair.push(library.store)
        try pair.pull(pair.other)
        try pair.theirs(id) { $0.replacingOccurrences(of: "one, mine", with: "one, mine and theirs") }
        try pair.push(pair.other)
        try pair.pull(library.store)
        library.reload()
        #expect(session.text == "one, mine and theirs\ntwo\n" && session.conflict == nil)
    }

    /// The title is written first, and reading it back brings what has arrived for the text.
    @Test func whatArrivesDuringASaveIsTakenIn() throws {
        let id = try #require(library.addNote("Trip", body: "one\n")), pair = Pair(library)
        try pair.sync()
        let session = try #require(library.noteSession(id))
        try pair.theirs(id) { $0 + "two, theirs\n" }
        try pair.push(pair.other)
        try pair.pull(library.store)
        session.edit(title: "Trip, mine")
        session.save()
        #expect(session.text == "one\ntwo, theirs\n" && session.title == "Trip, mine" && !session.hasUnsavedChanges)
        // The other way round: a title while the text is saved.
        try pair.sync()
        try pair.other.perform(.set(["title": "Trip, theirs"]), on: session.ref)
        try pair.push(pair.other)
        try pair.pull(library.store)
        session.edit(text: "one\ntwo, theirs\nthree\n")
        session.save()
        #expect(session.title == "Trip, theirs" && session.text.hasSuffix("three\n"))
    }

    /// Typing, saving, syncing and the other device's edits in any order. When the two write in different paragraphs there's
    /// never a question; when they may write in the same ones, nothing typed is gone without one, or a copy beside the note.
    @Test(arguments: [false, true]) func anyOrderOfTypingSavingAndArriving(clashing: Bool) async throws {
        // The same ones each time, so more are only worth it when notes or merging change: BUREAU_CONVERGENCE_RUNS=150.
        for seed in 1...(ProcessInfo.processInfo.environment["BUREAU_CONVERGENCE_RUNS"].flatMap(UInt64.init) ?? 40) {
            // Others need the main actor too, some within a time.
            await Task.yield()
            var rng = SplitMix(state: seed &* 0x9E37_79B9_7F4A_7C15)
            let library = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac")), pair = Pair(library)
            let id = try #require(library.addNote("N", body: "a0\n\nfixed\n\nb0\n"))
            try pair.sync()
            let session = try #require(library.noteSession(id))
            var asked = false, choices: Set<String> = [], n = 0, mine: [String] = [], theirs: [String] = []
            /// Writes at the end of the paragraph that begins with `head`, or in a new line after it.
            func type(_ text: String, _ head: String, _ word: String) -> String {
                var lines = text.components(separatedBy: "\n")
                guard let i = lines.firstIndex(where: { $0.hasPrefix(head) }) else { return text + "\(head) \(word)\n" }
                if Int.random(in: 0..<4, using: &rng) == 0 { lines.insert("\(head)+ \(word)", at: i + 1) } else { lines[i] += " \(word)" }
                return lines.joined(separator: "\n")
            }
            for _ in 0..<40 {
                n += 1
                switch Int.random(in: 0..<10, using: &rng) {
                case 0...2: mine.append("m\(n)."); session.edit(text: type(session.text, "a", "m\(n)."))
                case 3: session.save()
                case 4, 5:
                    theirs.append("t\(n).")
                    let head = clashing && Bool.random(using: &rng) ? "a" : "b"
                    try pair.theirs(id) { type($0, head, "t\(n).") }
                case 6: try pair.push(library.store)
                case 7: try pair.pull(library.store); if Bool.random(using: &rng) { library.reload() }
                case 8: try pair.push(pair.other); try pair.pull(pair.other)
                default: library.reload()
                }
                if let c = session.conflict {
                    asked = true
                    if Bool.random(using: &rng) { choices.formUnion([c, session.text]); if Bool.random(using: &rng) { session.keepMine() } else { session.keepTheirs() } }
                }
            }
            session.save()
            try pair.sync(); try pair.sync()
            #expect(session.text == library.snapshot.note(id)?.body && !session.hasUnsavedChanges, "seed \(seed)")
            #expect(try pair.server.record(RecordRef(.note, id))?.fields["body"]?.string == session.text, "seed \(seed)")
            if !clashing { #expect(!asked && session.conflict == nil, "seed \(seed): asked about nothing") }
            let kept = ([session.text, session.conflict ?? ""] + (clashing ? try pair.server.conflictCopies(of: id) + Array(choices) : [])).joined()
            for word in mine + theirs where !asked || mine.contains(word) { #expect(kept.contains(word), "seed \(seed): \(word) is gone from \(session.text)") }
            #expect(session.text.components(separatedBy: "fixed").count == 2, "seed \(seed)")
        }
    }

    struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The server's own copy of the version not kept, which every device would offer.
    @Test(arguments: [true, false]) func theChoiceSettlesTheServersCopyToo(mine: Bool) async throws {
        let id = try #require(library.addNote("Trip", body: "one\ntwo\n")), pair = Pair(library), ref = RecordRef(.note, id)
        library.revisions = LocalRevisions(server: pair.server)
        try pair.sync()
        let session = try #require(library.noteSession(id))
        try pair.theirs(id) { $0.replacingOccurrences(of: "one", with: "one, theirs") }
        try pair.push(pair.other)
        session.edit(text: "one, mine\ntwo\n")
        session.save()
        try pair.push(library.store)
        #expect(try pair.server.record(ref)?.fields["conflicts"] == 1)
        try pair.pull(library.store)
        library.reload()
        #expect(session.conflict == "one, mine\ntwo\n")
        if mine { session.keepMine() } else { session.keepTheirs() }
        for _ in 0..<200 where try pair.server.record(ref)?.fields["conflicts"] == 1 {
            try pair.sync()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try pair.server.record(ref)?.fields["conflicts"] != 1)
        #expect(session.text == (mine ? "one, mine\ntwo\n" : "one, theirs\ntwo\n") && library.chosen.isEmpty)
    }

    /// Choices in two notes, the second made while the first is being settled. Nothing else has to happen for it to be.
    @Test func twoChoicesInARowAreBothSettled() async throws {
        let pair = Pair(library)
        library.revisions = LocalRevisions(server: pair.server)
        let ids = try (0..<2).map { _ in try #require(library.addNote("Trip", body: "one\n")) }
        try pair.sync()
        let sessions = try ids.map { try #require(library.noteSession($0)) }
        for (id, s) in zip(ids, sessions) { try pair.theirs(id) { _ in "theirs\n" }; s.edit(text: "mine\n") }
        try pair.push(pair.other)
        for s in sessions { s.save() }
        try pair.push(library.store); try pair.pull(library.store)
        library.reload()
        for s in sessions { #expect(s.conflict == "mine\n"); s.keepTheirs() }
        for _ in 0..<200 where !library.chosen.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(library.chosen.isEmpty)
        try pair.sync()
        for s in sessions { #expect(try pair.server.record(s.ref)?.fields["conflicts"] != 1) }
    }

    struct LocalRevisions: RevisionSource {
        let server: ServerStore
        func revisions(_ request: RevisionsRequest) async throws -> RevisionsResponse { try server.revisions(request, as: .device(name: "mac", scope: .all)) }
        func revision(_ request: RevisionRequest) async throws -> RevisionResponse { try server.revision(request, as: .device(name: "mac", scope: .all)) }
    }

    /// Typed and not saved yet when it's deleted: writing it afterwards would bring the note back.
    @Test(arguments: [true, false]) func deletingSavesWhatsTypedFirst(list: Bool) throws {
        let area = UUID.v7()
        try library.store.perform(.create(["title": "Home"]), on: RecordRef(.area, area))
        library.reload()
        let id = try #require(library.addNote("Trip", body: "one\n", in: NotePlace(area: area)))
        let session = try #require(library.noteSession(id))
        session.edit(text: "one\ntwo\n")
        if list { library.deleteList(RecordRef(.area, area)) } else { library.delete(session.ref) }
        session.save()
        let s = try #require(try library.store.record(session.ref))
        #expect(s.deleted && s.fields["body"] == "one\ntwo\n")
    }

    @Test func anEditFromAnOlderTextIsMergedIntoWhatArrived() throws {
        let id = try #require(library.addNote("Trip", body: "one\ntwo\nthree\n"))
        try synced(id)
        let session = try #require(library.noteSession(id))
        try arrive(id) { $0.fields["body"] = "one, theirs\ntwo\nthree\n" }
        session.edit(text: "one\ntwo\nthree, mine\n", from: "one\ntwo\nthree\n")
        #expect(session.text == "one, theirs\ntwo\nthree, mine\n")
        #expect(session.conflict == nil)
        session.save()
        #expect(library.snapshot.note(id)?.body == "one, theirs\ntwo\nthree, mine\n")
        session.edit(text: "one, mine\ntwo\nthree\n", from: "one\ntwo\nthree\n")
        #expect(session.conflict == "one, mine\ntwo\nthree\n")
    }

    @Test func aBlankNoteStaysWhileAnotherWindowShowsIt() throws {
        let id = try #require(library.addNote())
        let session = try #require(library.noteSession(id))
        session.opened()
        session.opened()
        session.close()
        #expect(library.snapshot.note(id) != nil)
        session.close()
        #expect(library.snapshot.note(id) == nil)
    }

    @Test func anEmptiedNoteStays() throws {
        let id = try #require(library.addNote(body: "words"))
        let session = try #require(library.noteSession(id))
        session.edit(text: "")
        session.close()
        #expect(library.snapshot.note(id) != nil)
    }

    @Test func editsTellApartTheTwoWaysToWriteAnAccent() {
        let old = "caf\u{65}\u{301}\none\n", new = "caf\u{e9}\ntwo\n"
        var text = old
        for e in TextEdit.edits(from: old, to: new) { text = (text as NSString).replacingCharacters(in: e.range, with: e.text) }
        #expect(text.utf16.elementsEqual(new.utf16))
    }

    @Test func theTrashNamesAnUntitledNoteByItsFirstWords() throws {
        let id = try #require(library.addNote(body: "- [ ] Buy **flour**\n"))
        library.deleteNotes([id])
        #expect(library.trashedLists().map(\.title) == ["Buy flour"])
    }

    @Test func typingIsSentAtAPauseRatherThanAtEveryKey() throws {
        let id = try #require(library.addNote("Trip"))
        try synced(id)
        var sends = 0
        library.onLocalChange = { sends += 1 }
        let session = try #require(library.noteSession(id))
        for text in ["a", "ab", "abc"] { session.edit(text: text); library.reload() }
        #expect(sends == 0)
        session.save()
        #expect(sends == 1)
        #expect(try library.store.pending().count == 1)
    }

    @Test func aBlankNoteGoesWithoutReachingTheTrash() throws {
        let id = try #require(library.addNote())
        let session = try #require(library.noteSession(id))
        session.close()
        #expect(library.snapshot.note(id) == nil)
        #expect(library.trashCount == 0)
    }

    @Test func deletingAProjectTakesItsNotesAndPuttingItBackBringsThem() throws {
        let project = try #require(library.addProject("Blog", area: nil))
        let note = try #require(library.addNote("Draft", body: "words", in: NotePlace(project: project)))
        #expect(library.snapshot.notes(in: .project(project)).map(\.id) == [note])
        library.deleteList(RecordRef(.project, project))
        #expect(library.snapshot.note(note) == nil)
        library.putBack([project])
        #expect(library.snapshot.note(note)?.project == project)
        library.deleteNotes([note])
        library.emptyTrash()
        #expect(library.trashCount == 0)
        // The server never had it, so nothing is left.
        #expect(try library.store.record(RecordRef(.note, note)) == nil)
    }

    @Test func linksShowFromBothSides() throws {
        let note = try #require(library.addNote("Options")), todo = try #require(library.addTodo("Decide", at: .inbox))
        library.link(RecordRef(.todo, todo), to: RecordRef(.note, note))
        library.link(RecordRef(.note, note), to: RecordRef(.todo, todo))
        #expect(library.snapshot.links.count == 1)
        #expect(library.snapshot.linkedNotes(of: RecordRef(.todo, todo)).map(\.id) == [note])
        #expect(library.snapshot.linkedTodos(of: RecordRef(.note, note)).map(\.id) == [todo])
        library.unlink(RecordRef(.note, note), RecordRef(.todo, todo))
        #expect(library.snapshot.linkedNotes(of: RecordRef(.todo, todo)).isEmpty)
    }

    @Test func rowsShowWordsNotMarkdown() throws {
        let id = try #require(library.addNote(body: "# Offsite\n\n- [ ] Book **a room** at [the inn](https://example.com)\n"))
        let n = try #require(library.snapshot.note(id))
        #expect(n.displayTitle == "Offsite")
        #expect(n.preview == "Book a room at the inn")
        #expect(Note.plainText("a \\*b\\* *c*") == "a *b* c")
    }
}

struct MarkdownEditingTests {
    private func apply(_ e: TextEdit?, to s: String) -> String? { e.map { (s as NSString).replacingCharacters(in: $0.range, with: $0.text) } }
    private func at(_ i: Int, _ n: Int = 0) -> NSRange { NSRange(location: i, length: n) }

    @Test func returnContinuesAndEndsLists() {
        #expect(apply(MarkdownEditing.newline("- a", at(3)), to: "- a") == "- a\n- ")
        #expect(apply(MarkdownEditing.newline("9. a", at(4)), to: "9. a") == "9. a\n10. ")
        #expect(apply(MarkdownEditing.newline("- [x] a", at(7)), to: "- [x] a") == "- [x] a\n- [ ] ")
        #expect(apply(MarkdownEditing.newline("- a\n- ", at(6)), to: "- a\n- ") == "- a\n")
        #expect(apply(MarkdownEditing.newline("- a\n  - ", at(8)), to: "- a\n  - ") == "- a\n- ")
        #expect(MarkdownEditing.newline("plain", at(5)) == nil)
        #expect(MarkdownEditing.newline("```\n- a", at(7)) == nil)
    }

    @Test func blocksToggleAndSelectionStaysOnTheWords() throws {
        let text = "a\n\nb"
        let e = try #require(MarkdownEditing.toggle(.check, text, at(0, 4)))
        let on = try #require(apply(e, to: text))
        #expect(on == "- [ ] a\n\n- [ ] b")
        #expect(e.selection == at(6, 10))
        #expect(apply(MarkdownEditing.toggle(.check, on, at(0, (on as NSString).length)), to: on) == text)
        #expect(apply(MarkdownEditing.toggle(.heading, "# a", at(1)), to: "# a") == "## a")
        #expect(apply(MarkdownEditing.toggle(.number, "a\nb", at(0, 3)), to: "a\nb") == "1. a\n2. b")
    }

    @Test func ticking() {
        #expect(apply(MarkdownEditing.toggleCheck("x\n- [ ] é", at: 4), to: "x\n- [ ] é") == "x\n- [x] é")
        #expect(MarkdownEditing.toggleCheck("- a", at: 1) == nil)
    }

    @Test func wrappingKeepsWholeCharacters() {
        #expect(apply(MarkdownEditing.wrap("**", "cafe\u{301}", at(5)), to: "cafe\u{301}") == "**cafe\u{301}**")
        let family = "👨‍👩‍👧"
        #expect(apply(MarkdownEditing.wrap("**", family, at(family.utf16.count)), to: family) == family + "****")
    }

    @Test func wrapping() throws {
        #expect(apply(MarkdownEditing.wrap("**", "a word here", at(4)), to: "a word here") == "a **word** here")
        #expect(apply(MarkdownEditing.wrap("**", "a **word** here", at(4, 4)), to: "a **word** here") == "a word here")
        #expect(apply(MarkdownEditing.wrap("*", "**word**", at(2, 4)), to: "**word**") == "***word***")
        #expect(apply(MarkdownEditing.wrap("**", "", at(0)), to: "") == "****")
    }

    /// Whatever two texts are, the edits turn one into the other.
    @Test func editsRebuildTheNewText() {
        let pieces = ["one\n", "two\n", "\n", "- [ ] é👩‍👩‍👧\n", "same", "\r\n", "café\n", "🇺🇸🇬🇧\n"]
        for _ in 0..<3000 {
            let old = (0..<Int.random(in: 0...8)).map { _ in pieces.randomElement()! }.joined()
            let new = (0..<Int.random(in: 0...8)).map { _ in pieces.randomElement()! }.joined()
            let s = NSMutableString(string: old)
            for e in TextEdit.edits(from: old, to: new) { s.replaceCharacters(in: e.range, with: e.text) }
            #expect(s as String == new, "\(old.debugDescription) → \(new.debugDescription)")
        }
    }

    @Test func anEditElsewhereLeavesOtherLinesAlone() {
        #expect(TextEdit.edits(from: "one\ntwo\nthree", to: "one!\ntwo\nthree") == [TextEdit(NSRange(location: 3, length: 0), "!")])
    }
}
