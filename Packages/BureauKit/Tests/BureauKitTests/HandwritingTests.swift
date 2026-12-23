import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// Handwritten pages: what they're called, what's on them, and finding them.
@MainActor
struct HandwritingTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))
    private let undo = { let u = UndoManager(); u.groupsByEvent = false; return u }()

    /// One thing I did.
    private func step(_ act: () throws -> Void) rethrows {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        try act()
    }

    /// As the server brings records.
    private func pull(_ records: [(RecordRef, Fields)]) throws {
        let at = try library.store.cursor(), server = Actor.system(job: "remarkable")
        try library.store.apply(PullResponse(records: records.enumerated().map { i, r in
            RecordState(ref: r.0, fields: r.1, clocks: [:], deleted: false, createdBy: server, updatedBy: server, seq: at + Int64(i) + 1)
        }, cursor: at + Int64(records.count), more: false))
        library.reload()
    }

    @discardableResult
    private func page(_ document: String = "Offsite", _ n: Int = 1, of pages: Int = 1, in folder: [String] = [], title: String? = nil, body: String = "", ago: Int = 0, reader: String? = "Nightly") throws -> Note {
        let id = UUID.v7()
        var scan = Scan(from: "reMarkable", document: document, page: n, pages: pages, written: library.today.adding(days: -ago).description, image: .v7())
        (scan.folder, scan.reader) = (folder, reader)
        try pull([(RecordRef(.note, id), ["kind": "handwritten", "title": .string(title ?? document), "body": .string(body), "scan": scan.value])])
        return try #require(library.snapshot.note(id))
    }

    @Test func aPageSaysWhereItIsAndWhoReadIt() throws {
        let two = try page("Offsite", 2, of: 3, body: "Venue"), one = try page("List", reader: nil)
        #expect(two.scan?.place == "reMarkable, page 2 of Offsite" && two.scan?.pageName == "Page 2 of Offsite" && two.scan?.readBy == "Transcribed by Nightly")
        #expect(one.scan?.place == "reMarkable, List" && one.scan?.pageName == "List" && one.scan?.readBy == "Not transcribed yet")
        #expect(one.isUnread && !two.isUnread && two.page == two.scan?.image)
        // The page goes with the note, once, before what its text shows.
        let shown = UUID()
        let both = try page(body: AttachmentLink.markdown(shown))
        #expect(both.attachments == [both.page, shown])
        let typed = try #require(library.addNote("Typed", body: "x")), note = try #require(library.snapshot.note(typed))
        #expect(note.page == nil && note.attachments.isEmpty)
    }

    @Test func aPagesToDosAreAddedTurnedDownOrMineAlready() throws {
        let note = try page(), mine = try #require(library.addTodo("Ask IT", at: .inbox)), other = try #require(library.addTodo("Something else", at: .inbox))
        let found = [1, 2].map { UUID.v7(now: .now.addingTimeInterval($0)) }
        try pull(found.enumerated().map { i, id in
            (RecordRef(.todo, id), ["title": .string("Found \(i)"), "state": "suggested", "sortKey": "U", "source": .string("scan:\(note.id.uuidString.lowercased())#\(i)")])
        } + (found + [mine]).map { id in
            (RecordRef(.link, .v7()), ["from": .string(RecordRef(.todo, id).description), "to": .string(note.ref.description), "kind": id == mine ? "same" : .null])
        })
        library.link(RecordRef(.todo, other), to: note.ref)
        func on() -> [PageTodo] { library.snapshot.pageTodos(of: note) }
        // One I linked myself isn't on the page.
        #expect(on().map(\.id) == [mine] + found)
        #expect(on().filter(\.isSuggested).count == 2 && on().first { $0.id == mine }?.isSame == true)

        step { library.accept(found[0], undo: undo) }
        #expect(on().first { $0.id == found[0] }.map { !$0.isSuggested && !$0.isSame && $0.todo.isOpen } == true)
        try step { library.dismiss(try #require(on().first { $0.id == found[1] }), from: note, undo: undo) }
        try step { library.dismiss(try #require(on().first { $0.id == mine }), from: note, undo: undo) }
        #expect(on().map(\.id) == [found[0]])
        #expect(library.snapshot.todo(mine)?.isOpen == true, "only no longer linked")
        undo.undo()
        #expect(on().contains { $0.id == mine && $0.isSame })
        undo.undo()
        library.acceptAll(on(), undo: undo)
        #expect(on().allSatisfy { $0.todo.isOpen })
        undo.undo()
        #expect(on().filter(\.isSuggested).map(\.id) == [found[1]])
    }

    /// What was found on a page goes and comes back with it, however it's deleted, and what I've added stays.
    @Test func aDeletedPagesSuggestionsGoWithIt() throws {
        let note = try page(), ids = [1, 2].map { UUID.v7(now: .now.addingTimeInterval($0)) }
        try pull(ids.map { (RecordRef(.todo, $0), ["title": "Ask", "state": "suggested", "sortKey": "U", "source": .string("scan:\(note.id.uuidString.lowercased())#\($0)")]) }
            + ids.map { (RecordRef(.link, .v7()), ["from": .string(RecordRef(.todo, $0).description), "to": .string(note.ref.description)]) })
        func suggested() -> [UUID] { library.list(.today).suggested.map(\.id) }
        library.accept(ids[0])
        step { library.deleteNotes([note.id], undo: undo) }
        #expect(suggested().isEmpty && library.list(.inbox).allTodos.map(\.id) == [ids[0]])
        #expect(library.trash().allTodos.isEmpty && library.trashCount == 1, "only the note is in the Trash")
        undo.undo()
        #expect(suggested() == [ids[1]] && library.snapshot.pageTodos(of: note).map(\.id) == ids)
        library.deleteNotes([note.id])
        library.putBack([note.id])
        #expect(suggested() == [ids[1]])
        // For good, there's nothing they could come back with.
        library.deleteNotes([note.id])
        library.emptyTrash()
        #expect(library.snapshot.todo(ids[1]) == nil && library.snapshot.todo(ids[0])?.isOpen == true)
        #expect(library.trash().allTodos.isEmpty && library.trashCount == 0)
    }

    /// A notebook brought in whole would bury what agents suggest for today.
    @Test func todayOffersOnlyRecentPagesToDos() throws {
        for (ago, title) in [(2, "New"), (30, "Old")] {
            let note = try page(ago: ago)
            try pull([(RecordRef(.todo, .v7()), ["title": .string(title), "state": "suggested", "sortKey": "U", "source": .string("scan:\(note.id.uuidString.lowercased())#1")])])
        }
        try pull([(RecordRef(.todo, .v7()), ["title": "Agent", "state": "suggested", "sortKey": "U"])])
        #expect(Set(library.list(.today).suggested.map(\.title)) == ["New", "Agent"])
    }

    @Test func pagesGoByWhenTheyWereWrittenOrByNotebook() throws {
        try page("Diary", 1, of: 2, title: "a", ago: 40)
        try page("Offsite", 2, of: 2, title: "b", ago: 0)
        try page("Offsite", 1, of: 2, title: "c", ago: 1)
        try page("Diary", 2, of: 2, title: "d", ago: 1)
        try page("10", in: ["Letters"], title: "e", ago: 50)
        try page("10", in: ["Trips"], title: "f", ago: 60)
        // All of them were brought in just now.
        let days = library.noteSections(in: .handwritten)
        #expect(days.first?.title == "Today" && days.first?.notes.map(\.title) == ["b"])
        #expect(days.dropFirst().first?.title == "Yesterday" && days.dropFirst().first?.notes.map(\.title) == ["d", "c"])
        library.notesHere.setOrder(NoteOrder(by: .notebook), of: .handwritten)
        let books = library.noteSections(in: .handwritten)
        #expect(books.map(\.title) == ["Offsite", "Diary", "10 (Letters)", "10 (Trips)"])
        #expect(books.map { $0.notes.map(\.title) } == [["c", "b"], ["a", "d"], ["e"], ["f"]])
        #expect(Set(books.map(\.id)).count == 4)
    }

    @Test func aPageIsFoundByItsTitleItsTranscriptAndItsNotebook() async throws {
        let read = try page("Letters 2019", 4, of: 9, in: ["Journal"], title: "To Ana", body: "- The **lifeboat** left early\n"), unread = try page("Letters 2019", 5, of: 9, title: "Reply", reader: nil)
        library.addNote("Letters", body: "typed")
        #expect(await library.findNotes("lifeb").map(\.isOnPage) == [true])
        #expect(await library.findNotes("ana").map(\.isOnPage) == [false])
        #expect(Set(await library.findNotes("2019").map(\.id)) == [read.id, unread.id])
        // One word in the text and another in the notebook, or its folder.
        #expect(await library.findNotes("lifeboat 2019 journal").map(\.id) == [read.id])
        #expect(library.searchNotes("letters 2019 reply").map(\.id) == [unread.id])
        let excerpt = try #require(await library.findNotes("2019").first { $0.id == unread.id }).excerpt
        #expect(excerpt.text == "reMarkable, page 5 of Letters 2019" && excerpt.pieces.last?.isMatch == true)
        #expect(await library.findNotes("reply").first?.excerpt.text == "Not transcribed yet")
    }

    @Test func everythingIsFoundAtOnceAndCountedByKind() async throws {
        let open = try #require(library.addTodo("Ask about the sync server", at: .inbox)), done = try #require(library.addTodo("Buy a sync server", at: .inbox))
        library.complete(done)
        library.addTodo("Call", at: .inbox, fields: ["notes": "It's the sync server man"])
        try pull([(RecordRef(.todo, .v7()), ["title": "sync server?", "state": "suggested", "sortKey": "U"]),
                  (RecordRef(.note, .v7()), ["kind": "journal", "title": "Sunday", "body": "The sync server is up."]),
                  (RecordRef(.note, .v7()), ["kind": "nightly_note", "title": "", "body": "sync server"])])
        library.addNote("Typed", body: "my own sync server")
        try page(body: "Personal sync server OK")
        let all = await library.findEverything("sync serv")
        #expect(all.scopes == [.all, .todos, .notes, .handwritten, .journal])
        #expect(all.scopes.map(all.count) == [6, 3, 1, 1, 1])
        #expect(all.hits.count == 6 && all.hits.last?.id == done && all.hits.contains { $0.id == open })
        #expect(all.hits(in: .handwritten).first?.excerpt?.pieces.filter(\.isMatch).map(\.text) == ["sync", "serv"])
        #expect(all.hits(in: .todos).first { $0.title.text == "Call" }?.excerpt?.text == "It's the sync server man")
        #expect(await library.findEverything("nothing").scopes == [.all])
        // Counted, though only so many are shown.
        let few = await library.findEverything("sync serv", limit: 1)
        #expect(few.count(.todos) == 3 && few.hits(in: .todos).count == 1)
        // Many done ones don't take the place of an open one.
        for _ in 0..<5 { library.complete(try #require(library.addTodo("sync server", at: .inbox))) }
        #expect(await library.findEverything("sync serv", limit: 2).hits(in: .todos).allSatisfy { $0.id != done })
        #expect(await library.findEverything("sync serv", limit: 3).hits(in: .todos).count == 3)
    }
}
