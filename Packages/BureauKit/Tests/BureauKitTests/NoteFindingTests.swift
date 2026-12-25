import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// Search, tags, order and places: finding a note again.
@MainActor
struct NoteFindingTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))

    private func found(_ query: String, in body: String) -> String? {
        SearchWords(query).place(in: body).map { (body as NSString).substring(with: $0) }
    }

    /// With the matches in brackets.
    private func shown(_ text: MarkedText) -> String { text.pieces.map { $0.isMatch ? "[\($0.text)]" : $0.text }.joined() }

    @Test func aResultShowsTheWordsAroundTheMatchWithoutMarkdown() async throws {
        let image = AttachmentLink.markdown(UUID(), alt: "The hall")
        library.addNote("Offsite", body: "First words.\n\n\(image)\n\n- [ ] Ask **Céline** about the [café](https://example.com/cafe) on the corner\n- [ ] Print the roadmap\n")
        library.addNote("Rooms", body: "This one is a long way into its line before it says anything of a bistro.")
        #expect(await library.findNotes("bistro").map { shown($0.excerpt) } == ["…it says anything of a [bistro]."])
        library.addNote("Costs", body: "| Thing | Price |\n|---|---|\n| Cafe | 40 |\n")
        let all = await library.findNotes("CAFE")
        #expect(Set(all.map(\.title.text)) == ["Offsite", "Costs"])
        #expect(all.first { $0.title.text == "Offsite" }.map { shown($0.excerpt) } == "Ask Céline about the [café] on the corner Print the roadmap")
        #expect(all.first { $0.title.text == "Costs" }.map { shown($0.excerpt) } == "[Cafe]  40")
        let title = try #require(await library.findNotes("offs").first)
        #expect(shown(title.title) == "[Offs]ite")
        #expect(shown(title.excerpt) == "First words. The hall Ask Céline about the café on the corner")
    }

    @Test func aMatchIsWhereTheWordsStandTogetherOrMostOfThemAre() {
        #expect(found("old life", in: "An old boat.\nThe **Old Lifeboat** House") == "Old Life")
        #expect(found("won't do", in: "do\nwhat we **won’t** do") == "won’t** do")
        // On one line, though not together.
        #expect(SearchWords("deposit venue").place(in: "The venue is nice.\nAsk the venue for the deposit back.\n")?.location == 41)
        #expect(found("ro", in: "a bro and a road") == "ro")
        #expect(SearchWords("ro").place(in: "a bro and a road")?.location == 12)
        #expect(found("naïve", in: "So naive.") == "naive")
        // Hidden in an address, which isn't what's read.
        #expect(found("example", in: "[here](https://example.com/a) and example") == "example")
        #expect(SearchWords("example").place(in: "[here](https://example.com/a) and example")?.location == 34)
        // The longest word isn't on the best line.
        #expect(SearchWords("roadmap venue review").place(in: "A roadmap.\nThe venue has a review.\n")?.location == 27)
        #expect(found("nothing", in: "") == nil)
        #expect(SearchWords("👍🏽 —").isEmpty)
    }

    @Test func aResultShowsTheMatchItOpensAt() async throws {
        library.addNote("Rooms", body: "An apple a day. " + String(repeating: "Then more of the same. ", count: 30) + "There is an bistro here.")
        #expect(await library.findNotes("an bistro").first?.excerpt.text.contains("an bistro") == true)
    }

    @Test func eachWordMayBeInATagOrTheText() async throws {
        let a = try #require(library.addNote("Bread")), b = try #require(library.addNote("Offsite review"))
        library.setTags(a, ["review"])
        library.setTags(b, ["work"])
        #expect(await library.findNotes("review work").map(\.id) == [b])
        #expect(await library.findNotes("work").map(\.id) == [b])
        #expect(await library.findNotes("bread work").isEmpty)
    }

    @Test func tagsAreOneWhateverTheirCase() throws {
        let a = try #require(library.addNote("A")), b = try #require(library.addNote("B", tags: ["work"]))
        library.setTags(a, ["Work"])
        library.changeTags([a, b], ["work"], adding: true)
        #expect(library.snapshot.note(a)?.tags == ["Work"])
        library.changeTags([a, b], ["Work"], adding: false)
        #expect(library.snapshot.notes.flatMap(\.tags) == [])
    }

    @Test func aNewNoteWithATagIsOneStepAndWaitsToBeSent() throws {
        let undo = UndoManager(), id = try #require(library.addNote(tags: ["work"], undo: undo))
        #expect(library.snapshot.note(id)?.tags == ["work"])
        library.discardBlank(RecordRef(.note, id), unlessSent: true)
        #expect(library.snapshot.note(id) == nil)
    }

    /// Without this device leaving another note first.
    @Test func aPlaceGoesWhenItsNoteIsPurgedElsewhere() throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString)), id = try #require(library.addNote("Boat", body: "one\ntwo"))
        library.notesHere.defaults = defaults
        library.leave(id, at: ReadingPlace(top: nil, offset: 0, cursor: TextSpot(at: 5, in: "one\ntwo")))
        try library.store.perform(.delete, on: RecordRef(.note, id))
        library.reload()
        #expect(library.notesHere.place(in: id) != nil)
        try library.store.perform(.purge, on: RecordRef(.note, id))
        library.reload()
        #expect(library.notesHere.place(in: id) == nil)
    }

    @Test func anImagesAddressIsNoMatch() async throws {
        let id = UUID()
        library.addNote("Boat", body: AttachmentLink.markdown(id, alt: "Red boat"))
        library.addNote("Bill", body: "See the attachment.")
        #expect(await library.findNotes("attachment").map(\.note.title) == ["Bill"])
        #expect(await library.findNotes(String(id.uuidString.prefix(8))).isEmpty)
        #expect(await library.findNotes("red").map(\.note.title) == ["Boat"])
    }

    @Test func aVeryLongParagraphIsReadOnlyAroundItsMatch() async throws {
        library.addNote("Long", body: String(repeating: "word 👩‍👩‍👧 ", count: 20_000) + "needle at the end")
        let one = try #require(await library.findNotes("needle").first)
        #expect(one.excerpt.pieces.contains { $0.isMatch && $0.text == "needle" })
        #expect(one.excerpt.text.count < 230)
    }

    @Test func tagsOnNotesAreFoundFilteredAndUndone() async throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let a = try #require(library.addNote("Venue", body: "Lifeboat house")), b = try #require(library.addNote("Bread"))
        undo.beginUndoGrouping()
        library.setTags(a, ["Work", "travel"], undo: undo)
        undo.endUndoGrouping()
        library.setTags(b, ["home"])
        library.addTodo("Pay", at: .inbox, fields: ["tags": .array(["errand"])])
        #expect(library.allTags == ["errand", "home", "travel", "Work"])
        #expect(library.noteTags(in: .notes) == ["home", "travel", "Work"])
        #expect(library.noteSections(in: .notes, tag: "work").flatMap(\.notes).map(\.id) == [a])
        #expect(await library.findNotes("trav").map(\.id) == [a])
        #expect(await library.findNotes("lifeboat #work").map(\.id) == [a])
        #expect(await library.findNotes("bread work").isEmpty)
        undo.undo()
        #expect(library.snapshot.note(a)?.tags == [])
        // Changing tags isn't editing the note.
        #expect(library.snapshot.note(b).map { abs($0.editedAt.timeIntervalSince($0.createdAt)) < 5 } == true)
    }

    @Test func aListKeepsItsOrder() throws {
        let defaults = try #require(UserDefaults(suiteName: "order-\(UUID())"))
        library.notesHere.defaults = defaults
        // A millisecond apart at least, which is as fine as "created" goes.
        let ids = ["banana", "Note 10", "Éclair", "Note 9"].map { title in
            Thread.sleep(forTimeInterval: 0.002)
            return library.addNote(title)!
        }
        library.setPinned([ids[1]], true)
        func titles() -> [String] { library.noteSections(in: .notes).flatMap { [$0.title] + $0.notes.map(\.title) } }
        library.notesHere.setOrder(NoteOrder(by: .title), of: .notes)
        #expect(titles() == ["Pinned", "Note 10", "Notes", "banana", "Éclair", "Note 9"])
        let session = try #require(library.noteSession(ids[3]))
        session.edit(title: "Apple")
        session.save()
        #expect(titles() == ["Pinned", "Note 10", "Notes", "Apple", "banana", "Éclair"])
        library.notesHere.setOrder(NoteOrder(by: .created, groups: false), of: .notes)
        #expect(titles() == ["Pinned", "Note 10", "Notes", "Apple", "Éclair", "banana"])
        library.notesHere.setOrder(NoteOrder(by: .created), of: .notes)
        #expect(library.noteSections(in: .notes).map(\.id) == ["pinned", "today"])
        // Its own, and still so after a launch.
        #expect(library.notesHere.order(of: .handwritten) == NoteOrder(by: .created))
        let again = NotesHere()
        again.defaults = defaults
        #expect(again.order(of: .notes) == NoteOrder(by: .created))
    }

    @Test func aSpotAfterTheLastLineStaysThere() {
        #expect(TextSpot(at: 8, in: "one\ntwo\n").location(in: "New line\none\ntwo\n") == 17)
        // Never inside an emoji.
        #expect(TextSpot(at: 1, in: "abc").location(in: "👍🏽") == 0)
    }

    @Test func aSpotIsFoundAgainWhenTheTextChanged() {
        let text = "one\ntwo\nthree\ntwo\nfour\n", spot = TextSpot(at: 16, in: text)
        #expect(spot.location(in: text) == 16)
        #expect(spot.location(in: "new line\n" + text) == 25)
        // The line itself is gone: about there, and never outside.
        #expect(spot.location(in: "one\ntwo\n") <= 8)
        #expect(spot.location(in: "") == 0)
        #expect(TextSpot(at: 99, in: text).location(in: text) == 23)
        #expect(TextSpot(at: 23, in: text).location(in: "a") == 1)
    }

    @Test func placesOutliveALaunchButNotTheirNote() throws {
        let defaults = try #require(UserDefaults(suiteName: "places-\(UUID())"))
        library.notesHere.defaults = defaults
        let ids = (0..<210).map { library.addNote("Note \($0)")! }, text = "secretword\nb\nc"
        let place = ReadingPlace(top: TextSpot(at: 11, in: text), offset: 4, cursor: TextSpot(at: 13, in: text))
        for id in ids { library.leave(id, at: place) }
        #expect(library.notesHere.place(in: ids[0]) == nil)
        let saved = try #require(defaults.data(forKey: NotesHere.placesKey))
        #expect(!String(decoding: saved, as: UTF8.self).contains("secretword"))
        let again = NotesHere()
        again.defaults = defaults
        #expect(again.place(in: ids[209]) == place)
        library.deleteNotes([ids[209]])
        #expect(library.notesHere.place(in: ids[209]) == place)
        library.emptyTrash()
        #expect(library.notesHere.place(in: ids[209]) == nil)
        #expect(library.notesHere.place(in: ids[208]) == place)
        // Back at the start there's nothing to remember.
        library.leave(ids[208], at: ReadingPlace(top: nil, offset: 0, cursor: TextSpot(at: 0, in: text)))
        #expect(library.notesHere.place(in: ids[208]) == nil)
    }

    @Test func plainTextHasNoMarkdown() {
        let id = UUID()
        library.addNote("", body: "# Plan\n\nSee \(AttachmentLink.markdown(id, alt: "the hall"))\n\n| a | b |\n|---|---|\n| 1 | **2** |\n\n1. first\n- [x] done\n```\n")
        #expect(library.snapshot.notes[0].plainBody(limit: 1000) == "Plan\nSee the hall\na  b\n1  2\nfirst\ndone")
        #expect(library.snapshot.notes[0].plainBody(limit: 6) == "Plan\nS")
    }
}
