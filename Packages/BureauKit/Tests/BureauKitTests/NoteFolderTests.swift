import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

@MainActor
struct NoteFolderTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "test"), node: "test"))
    private var s: LibrarySnapshot { library.snapshot }

    @Test func aFolderHoldsNotesAndIsNoArea() throws {
        let area = try #require(library.addArea("Work")), folder = try #require(library.addFolder("Recipes"))
        #expect(s.folders.map(\.id) == [folder] && s.areas.map(\.id) == [area])
        let note = try #require(library.addNote("Bread", in: NotePlace(.folder(folder)))), other = try #require(library.addNote("Plan", in: NotePlace(area: area)))
        #expect(s.notes(in: .folder(folder)).map(\.id) == [note] && s.notes(in: .area(area)).map(\.id) == [other])
        #expect(Set(s.notes(in: .notes).map(\.id)) == [note, other])
        library.moveNotes([other], to: NotePlace(.folder(folder)))
        #expect(s.noteCount(in: .folder(folder)) == 2 && s.noteCount(in: .area(area)) == 0)
        library.moveNotes([note], to: NotePlace())
        #expect(s.notes(in: .folder(folder)).map(\.id) == [other])

        // An app from before folders takes it for an area, and may put a to-do or a project in it. They still show.
        let todo = try #require(library.addTodo("Lost?", at: .area(folder))), project = try #require(library.addProject("P", area: folder))
        #expect(library.list(.anytime).allTodos.map(\.id) == [todo] && s.project(project)?.area == nil)
    }

    @Test func deletingAFolderTakesItsNotesAlongAndBothComeBack() throws {
        let folder = try #require(library.addFolder("Recipes")), note = try #require(library.addNote("Bread", in: NotePlace(.folder(folder))))
        let question = try #require(library.questionBeforeDeleting(RecordRef(.area, folder)))
        #expect(question.title == "Delete “Recipes”?" && question.message.hasPrefix("1 note goes"))
        library.deleteList(RecordRef(.area, folder))
        #expect(s.folders.isEmpty && s.notes.isEmpty)
        library.putBack([folder])
        #expect(s.notes(in: .folder(folder)).map(\.id) == [note])

        // Deleted elsewhere while this device put a note in it: the note is in none, and still there.
        library.delete(RecordRef(.area, folder))
        library.restore(RecordRef(.note, note))
        #expect(s.note(note)?.area == nil && s.notes(in: .notes).map(\.id) == [note])
    }
}
