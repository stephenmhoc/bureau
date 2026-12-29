import BureauCore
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
        model.setFrame(CGRect(x: 0, y: 100, width: 300, height: 60), of: ids[0], from: UUID())
        model.setFrame(CGRect(x: 0, y: 160, width: 300, height: 60), of: ids[1], from: UUID())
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

    @Test func aRowOnItsWayOutLeavesTheNewOnesFrame() {
        let todo = UUID(), old = UUID(), new = UUID()
        model.setFrame(CGRect(x: 0, y: 100, width: 300, height: 60), of: todo, from: old)
        model.setFrame(CGRect(x: 0, y: 400, width: 300, height: 60), of: todo, from: new)
        model.removeFrame(of: todo, from: old)
        #expect(model.rowFrames[todo]?.minY == 400)
        model.removeFrame(of: todo, from: new)
        #expect(model.rowFrames[todo] == nil)
    }

    /// The list scrolls under a finger held still near its edge.
    @Test func theDropFollowsTheListAsItScrolls() {
        for t in ["One", "Two"] { model.newTodo(); type(t) }
        let ids = model.content.allTodos.map(\.id), row = UUID()
        func place(_ y: CGFloat) {
            for (i, id) in ids.enumerated() { model.setFrame(CGRect(x: 0, y: y + CGFloat(i) * 60, width: 300, height: 60), of: id, from: row) }
        }
        place(100)
        model.dragMoved(to: CGPoint(x: 0, y: 160), addsTodo: false)
        #expect(model.insertion?.above == ids[0])
        place(40)
        model.scrolledUnderDrag()
        #expect(model.insertion?.above == ids[1])
        model.dragEnded()
        model.scrolledUnderDrag()
        #expect(model.insertion == nil)
    }

    /// Each slide over the circles starts afresh, even one that begins beside a row.
    @Test func aSlideDoesntRememberTheOneBefore() {
        for t in ["One", "Two", "Three"] { model.newTodo(); type(t) }
        let ids = model.content.allTodos.map(\.id)
        for (i, id) in ids.enumerated() { model.setFrame(CGRect(x: 0, y: 100 + CGFloat(i) * 60, width: 300, height: 60), of: id, from: UUID()) }
        model.startSelecting()
        model.slideSelection(to: CGPoint(x: 5, y: 110), began: true)
        model.select(ids[0])
        model.startSelecting()
        model.slideSelection(to: CGPoint(x: 5, y: 20), began: true)
        model.slideSelection(to: CGPoint(x: 5, y: 230), began: false)
        #expect(model.selection == [ids[2]])
    }

    @Test func aProjectWithOpenToDosAsksFirst() throws {
        let project = try #require(library.addProject("Trip", area: nil))
        model.go(to: .project(project))
        model.newTodo()
        type("Pack")
        model.completeProject(project)
        #expect(model.completingProject == project)
        model.finishCompletingProject(project, cancelRemaining: true)
        #expect(library.snapshot.todos.first?.state == .canceled && library.openTodos(inProject: project).isEmpty)
    }

    /// From the ••• menu as from a swipe: only something empty goes unasked.
    @Test func deletingAListAsksWhenThereIsSomethingInIt() throws {
        let empty = try #require(library.addProject("Empty", area: nil)), project = try #require(library.addProject("Trip", area: nil))
        model.askToDeleteList(RecordRef(.project, empty))
        #expect(model.deletingList == nil && library.snapshot.project(empty) == nil)
        let note = try #require(library.addNote("Ideas", in: NotePlace(project: project)))
        let session = try #require(library.noteSession(note))
        model.go(to: .project(project))
        session.edit(text: "typed just now")
        model.askToDeleteList(RecordRef(.project, project))
        #expect(model.deletingList == RecordRef(.project, project) && library.snapshot.project(project) != nil)
        model.deleteList(RecordRef(.project, project))
        session.save()
        #expect(library.snapshot.project(project) == nil && library.snapshot.note(note) == nil)
        #expect(try library.store.record(RecordRef(.note, note))?.fields["body"] == "typed just now")
    }

    @Test func aDeletedProjectIsLeft() throws {
        let project = try #require(library.addProject("Trip", area: nil))
        model.go(to: .project(project))
        model.session.deleteList(RecordRef(.project, project))
        model.followSession(isCompact: false)
        #expect(model.shown == model.session.list && model.shown != .project(project))
        model.go(to: .today)
        model.followSession(isCompact: true)
        #expect(model.shown == .today)
    }

    /// On an iPhone: through the folders to the area they were opened from.
    @Test func backGoesUpThroughTheFolders() throws {
        let area = try #require(library.addArea("Home")), outer = try #require(library.addFolder("Rooms", in: NotePlace(area: area)))
        let inner = try #require(library.addFolder("Hall", in: NotePlace(folder: outer)))
        model.go(to: .area(area))
        model.openFolder(outer)
        model.openFolder(inner)
        #expect(model.listTrail == [.area(area), .folder(outer)] && model.backTitle(from: model.shown) == "Rooms")
        model.leaveList()
        #expect(model.shown == .folder(outer) && model.backTitle(from: model.shown) == "Home")
        model.openFolder(inner)
        #expect(model.backTitle(from: .folder(outer)) == "Home" && model.backTitle(from: .area(area)) == "Lists")
        // On an iPad it's the same, and nothing is left under the list shown.
        model.session.deleteList(RecordRef(.folder, inner))
        model.followSession(isCompact: false)
        #expect(model.shown == .folder(outer) && model.listTrail == [.area(area)])
        library.putBack([inner])
        // Deleted, it's left the same way.
        model.openFolder(inner)
        model.deleteList(RecordRef(.folder, outer))
        model.followSession(isCompact: true)
        #expect(model.shown == .area(area) && model.listTrail.isEmpty && model.backTitle(from: model.shown) == "Lists")
        // Made where I am, over the list I'm in, with nothing left behind by going elsewhere.
        model.newFolder()
        guard case .folder(let made) = model.shown else { Issue.record("it isn't shown"); return }
        #expect(library.snapshot.folder(made)?.area == area && model.listTrail == [.area(area)] && model.renaming == RecordRef(.folder, made))
        model.leaveList(to: -1)
        #expect(model.shown == nil && model.listTrail.isEmpty)
        // From a list that holds none, it goes in the default area.
        model.go(to: .today)
        model.newFolder()
        #expect(library.snapshot.folders.count == 2 && library.snapshot.folders.allSatisfy { $0.area == area } && model.listTrail.isEmpty)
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
