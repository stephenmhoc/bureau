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
        try arrive(id) { $0.fields["body"] = "one, theirs\ntwo\n"; $0.seq = 2 }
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
