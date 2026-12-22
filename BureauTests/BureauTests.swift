import BureauEngine
import BureauKit
import Foundation
import Testing
@testable import Bureau

/// The screen's own logic: new to-dos, selecting, and where the add button drops.
@MainActor
struct ScreenModelTests {
    let library: Library
    let model: ScreenModel

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = ScreenModel(library: library)
    }

    private var titles: [String] { model.content.allTodos.map(\.title) }

    private func type(_ title: String) { model.updateDraft { $0.title = title }; model.close() }

    @Test func anEmptyDraftLeavesNothingBehind() {
        model.newTodo()
        model.close()
        #expect(library.snapshot.todos.isEmpty)
    }

    @Test func notesAloneAreKept() {
        model.newTodo()
        model.updateDraft { $0.notes = "Only notes" }
        model.close()
        #expect(library.snapshot.todos.first?.notes == "Only notes")
    }

    @Test func leavingTheListSavesTheDraft() {
        model.newTodo()
        model.updateDraft { $0.title = "Kept" }
        model.shown = nil
        #expect(titles == ["Kept"])
    }

    @Test func theAddButtonDropsBetweenRows() throws {
        for t in ["One", "Two"] { model.newTodo(); type(t) }
        let ids = model.content.allTodos.map(\.id)
        model.rowFrames = [ids[0]: CGRect(x: 0, y: 100, width: 300, height: 60), ids[1]: CGRect(x: 0, y: 160, width: 300, height: 60)]
        #expect(model.insertion(at: CGPoint(x: 0, y: 400)) == nil)
        model.newTodo(at: try #require(model.insertion(at: CGPoint(x: 0, y: 155))))
        type("Between")
        model.newTodo(at: try #require(model.insertion(at: CGPoint(x: 0, y: 95))))
        type("First")
        #expect(titles == ["First", "One", "Between", "Two"])
    }

    @Test func newToDosFromTheLogbookGoToTheInbox() {
        model.go(to: .logbook)
        model.newTodo()
        type("Idea")
        #expect(model.shown == .inbox)
        #expect(titles == ["Idea"])
    }

    @Test func selectingEndsWithTheLastOne() throws {
        model.newTodo()
        type("One")
        let id = try #require(model.content.allTodos.first?.id)
        model.select(id)
        #expect(model.isSelecting && model.targets == [id])
        model.select(id)
        #expect(!model.isSelecting)
    }
}
