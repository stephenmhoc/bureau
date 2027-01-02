import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
@testable import BureauMac

/// The window's own logic: where new to-dos go, moving by keyboard, and what a drop into a section means.
@MainActor
struct WindowModelTests {
    let library: Library
    let model: WindowModel

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = WindowModel(library: library)
    }

    private func titles(_ id: ListID) -> [String] { library.list(id).allTodos.map(\.title) }

    @Test func newToDoInheritsTheListAndHeading() throws {
        let p = try #require(library.addProject("P", area: nil))
        let h = try #require(library.addHeading("H", project: p))
        let first = try #require(library.addTodo("first", at: .project(p, heading: h)))
        model.go(to: .project(p))
        model.selection = [first]
        model.newTodo()
        model.draftTitleChanged("second")
        let id = try #require(model.commitDraft())
        let t = try #require(library.snapshot.todo(id))
        #expect(t.heading == h)
        #expect(library.list(.project(p)).sections.first { $0.kind == .heading(h) }?.todos.map(\.title) == ["first", "second"])
    }

    @Test func newToDoInTodayIsForTodayAndGoesBelowTheSelection() throws {
        let a = try #require(library.addTodo("a", at: .today(evening: false)))
        _ = try #require(library.addTodo("b", at: .today(evening: false)))
        model.go(to: .today)
        model.newTodo(below: a)
        model.draftTitleChanged("new")
        model.commitDraft()
        #expect(titles(.today) == ["a", "new", "b"])
    }

    @Test func showInAreaGoesToTheProjectWithTheToDoSelected() throws {
        let p = try #require(library.addProject("P", area: nil))
        let t = try #require(library.addTodo("t", at: .project(p)))
        library.setWhen([t], .day(library.today))
        model.go(to: .today)
        model.selection = [t]
        #expect(model.showInListTarget?.list == .project(p))
        model.showInList()
        #expect(model.list == .project(p))
        #expect(model.selection == [t])
        #expect(model.showInListTarget == nil, "already there")
    }

    @Test func theSelectionBarShowsOnlyForSelectedRows() throws {
        let library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        let id = try #require(library.addTodo("Water the plants", at: .inbox))
        let model = WindowModel(library: library)
        model.go(to: .inbox)
        #expect(!model.showsSelectionBar)
        model.selection = [id]
        #expect(model.showsSelectionBar)
        model.open(id)
        #expect(!model.showsSelectionBar, "an open card has its own buttons")
        model.expanded = nil
        model.selection = [UUID()]
        #expect(!model.showsSelectionBar, "a selection that isn't in the list doesn't count")
    }

    @Test func pastedListMarkersAreDropped() {
        #expect(WindowModel.strippingListMarker("- milk") == "milk")
        #expect(WindowModel.strippingListMarker("- [ ] eggs") == "eggs")
        #expect(WindowModel.strippingListMarker("12. bread") == "bread")
        #expect(WindowModel.strippingListMarker("3.5 kg flour") == "3.5 kg flour")
        #expect(WindowModel.strippingListMarker("plain") == "plain")
    }

    @Test func copiedToDosReadAsAnOutline() throws {
        let id = try #require(library.addTodo("Pack", at: .inbox))
        library.set(RecordRef(.todo, id), ["notes": "passport\ntickets"])
        let t = try #require(library.snapshot.todo(id))
        #expect(WindowModel.text(of: [t]) == "Pack\n\tpassport\n\ttickets")
    }

    @Test func printingAListListsItsToDos() throws {
        let p = try #require(library.addProject("Garden", area: nil))
        let h = try #require(library.addHeading("Beds", project: p))
        library.addTodo("dig", at: .project(p, heading: h))
        model.go(to: .project(p))
        let text = PrintList.attributedText(for: model).string
        #expect(text.hasPrefix("Garden\n"))
        #expect(text.contains("Beds\n☐  dig\n"))
    }

    @Test func emptyDraftLeavesNothingBehind() {
        model.go(to: .inbox)
        model.newTodo()
        model.collapse()
        #expect(library.snapshot.todos.isEmpty)
        #expect(model.draft == nil)
    }

    @Test func pastingLinesMakesOneToDoEach() {
        model.go(to: .inbox)
        model.newTodo()
        model.draftTitleChanged("milk\neggs\n\nbread")
        #expect(model.pasted?.lines == ["milk", "eggs", "bread"])
        model.resolvePaste(separate: true)
        #expect(titles(.inbox) == ["milk", "eggs", "bread"])
    }

    @Test func commandArrowMovesTheSelection() throws {
        for t in ["a", "b", "c"] { library.addTodo(t, at: .inbox) }
        let c = try #require(library.list(.inbox).allTodos.last?.id)
        model.go(to: .inbox)
        model.selection = [c]
        model.moveSelection(up: true)
        #expect(titles(.inbox) == ["a", "c", "b"])
        model.moveSelection(up: true)
        #expect(titles(.inbox) == ["c", "a", "b"])
        model.moveSelection(up: true)
        #expect(titles(.inbox) == ["c", "a", "b"])
        model.moveSelection(up: false)
        #expect(titles(.inbox) == ["a", "c", "b"])
    }

    @Test func droppingIntoThisEveningSetsEvening() throws {
        let a = try #require(library.addTodo("a", at: .today(evening: false)))
        _ = try #require(library.addTodo("b", at: .today(evening: true)))
        model.go(to: .today)
        model.drop([a], into: .evening, at: 0)
        #expect(library.snapshot.todo(a)?.evening == true)
        #expect(library.list(.today).sections.first { $0.kind == .evening }?.todos.map(\.title) == ["a", "b"])
    }

    @Test func groupedTodayPrintsMovesOnAndTakesNewToDos() throws {
        let p = try #require(library.addProject("Garden", area: nil))
        let today: Fields = ["when": .string(library.today.description)]
        let dig = try #require(library.addTodo("dig", at: .project(p), fields: today))
        let loose = try #require(library.addTodo("loose", at: .today(evening: false)))
        model.go(to: .today)
        model.groupsToday = true
        #expect(model.visibleTodos.map(\.id) == [loose, dig])
        #expect(PrintList.attributedText(for: model).string.contains("loose\n\nGarden\n☐  dig\n"))

        // Deleting moves the selection across the header.
        model.selection = [loose]
        model.delete()
        #expect(model.selection == [dig])

        // Ungrouping while a to-do is typed into a group keeps it.
        model.newTodo(below: dig)
        model.draftTitleChanged("rake")
        model.groupsToday = false
        #expect(model.draft == nil)
        #expect(titles(.today) == ["dig", "rake"])
        #expect(library.snapshot.todos.first { $0.title == "rake" }?.project == p)
    }

    @Test func droppingOnAnUpcomingDayReschedules() throws {
        let tomorrow = library.today.adding(days: 1, calendar: library.calendar)
        let later = library.today.adding(days: 3, calendar: library.calendar)
        let a = try #require(library.addTodo("a", at: .day(tomorrow)))
        model.go(to: .upcoming)
        model.drop([a], into: .day(later), at: 0)
        #expect(library.snapshot.todo(a)?.when == later)
    }

    @Test func droppingOnTheSidebar() throws {
        let p = try #require(library.addProject("P", area: nil))
        let a = try #require(library.addTodo("a", at: .inbox))
        model.drop([a], onSidebar: .today)
        #expect(titles(.today) == ["a"])
        model.drop([a], onSidebar: .project(p))
        #expect(titles(.project(p)) == ["a"])
        model.drop([a], onSidebar: .logbook)
        #expect(library.snapshot.todo(a)?.state == .completed)
    }

    @Test func completeTogglesAndCompletedStayUntilTheListIsLeft() throws {
        let a = try #require(library.addTodo("a", at: .inbox))
        model.go(to: .inbox)
        model.selection = [a]
        model.complete()
        #expect(library.snapshot.todo(a)?.state == .completed)
        #expect(model.content.allTodos.map(\.title) == ["a"], "stays visible while the list is shown")
        model.go(to: .today)
        model.go(to: .inbox)
        #expect(model.content.allTodos.isEmpty)
    }

    @Test func eachWindowKeepsItsOwnCheckedRowsAndErrors() throws {
        let other = WindowModel(library: library)
        let a = try #require(library.addTodo("a", at: .inbox))
        model.go(to: .inbox)
        other.go(to: .inbox)
        model.selection = [a]
        model.complete()
        model.go(to: .today)
        model.go(to: .inbox)
        #expect(model.content.allTodos.isEmpty)
        #expect(other.content.allTodos.map(\.title) == ["a"], "the other window still shows its checked row")
        model.session.perform { _ = library.addTodo("x", at: .inbox, fields: ["when": "bogus"]) }
        #expect(model.lastError != nil)
        #expect(other.lastError == nil)
    }

    @Test func deletingAListAsksWhenThereIsSomethingInIt() throws {
        let empty = try #require(library.addProject("Empty", area: nil)), p = try #require(library.addProject("P", area: nil))
        _ = library.addNote("Ideas", in: NotePlace(project: p))
        model.askToDeleteList(RecordRef(.project, empty))
        #expect(model.deletingList == nil && library.snapshot.project(empty) == nil)
        model.askToDeleteList(RecordRef(.project, p))
        #expect(model.deletingList == RecordRef(.project, p) && library.snapshot.project(p) != nil)
    }

    /// The disk is full, say: what was typed in a card stays on screen rather than going with the list.
    @Test func aListIsntLeftWhileItsTextCantBeSaved() throws {
        let id = try #require(library.addTodo("a", at: .inbox))
        model.go(to: .inbox)
        model.expanded = id
        let card = try #require(model.cardText)
        card.shown.notes = "typed"
        try library.store.db.write { try $0.execute(sql: "CREATE TEMP TRIGGER full BEFORE INSERT ON outbox BEGIN SELECT RAISE(ABORT, 'full'); END") }
        model.go(to: .today)
        #expect(model.list == .inbox && model.cardText?.shown.notes == "typed" && library.lastError != nil)
        try library.store.db.write { try $0.execute(sql: "DROP TRIGGER full") }
        model.go(to: .today)
        #expect(model.list == .today && library.snapshot.todo(id)?.notes == "typed")
    }

    @Test func deletingAProjectTakesItsToDosAndLeavesIt() throws {
        let p = try #require(library.addProject("P", area: nil))
        let a = try #require(library.addTodo("a", at: .project(p)))
        model.go(to: .project(p))
        model.selection = [a]
        model.deleteList(RecordRef(.project, p))
        #expect(model.list == .today)
        #expect(model.selection.isEmpty)
        #expect(library.snapshot.todos.isEmpty)
        #expect(library.trash().allTodos.map(\.title) == ["a"])
    }

    @Test func emptyingTheTrashAsksFirst() throws {
        let a = try #require(library.addTodo("a", at: .inbox))
        let b = try #require(library.addTodo("b", at: .inbox))
        library.delete(RecordRef(.todo, a))
        library.delete(RecordRef(.todo, b))
        model.go(to: .trash)
        #expect(model.content.allTodos.map(\.title) == ["b", "a"], "newest deletion first")

        model.askToDeleteImmediately([a])
        #expect(model.purging == .items([a]))
        model.purging = nil   // Cancel
        #expect(model.content.allTodos.count == 2)
        model.askToDeleteImmediately([a])
        model.finishPurging()
        #expect(model.content.allTodos.map(\.title) == ["b"])

        #expect(model.canEmptyTrash)
        model.askToEmptyTrash()
        #expect(model.purging == .everything)
        model.finishPurging()
        #expect(model.content.allTodos.isEmpty && !model.canEmptyTrash)
        model.askToEmptyTrash()
        #expect(model.purging == nil, "nothing to ask about")
    }

    @Test func whatIsFoldedAwayInTheTrashIsntSelected() throws {
        let p = try #require(library.addProject("P", area: nil)), a = try #require(library.addTodo("a", at: .project(p)))
        library.deleteList(RecordRef(.project, p))
        model.go(to: .trash)
        model.toggleTrash(a)
        #expect(model.openedTrash.isEmpty, "there's no more of it")
        model.toggleTrash(p)
        model.selection = [p, a]
        model.toggleTrash(p)
        #expect(model.openedTrash.isEmpty && model.selection == [p])
        model.open(a)
        #expect(!model.isEditing, "nothing can be written in the Trash")
        model.putBack([p])
        #expect(model.selection.isEmpty && library.snapshot.todo(a) != nil)
    }

    @Test func aDeletedProjectCanBeDeletedForGoodFromTheTrash() throws {
        let p = try #require(library.addProject("P", area: nil))
        library.addTodo("a", at: .project(p))
        library.deleteList(RecordRef(.project, p))
        model.go(to: .trash)
        model.askToDeleteImmediately([p])
        model.finishPurging()
        #expect(library.trashItems().isEmpty && !model.canEmptyTrash, "its to-dos go with it")
    }

    @Test func newToDoInAnytimeGoesToTheDefaultArea() throws {
        let area = try #require(library.addArea("Home"))
        model.go(to: .anytime)
        model.newTodo()
        model.draftTitleChanged("whenever")
        let id = try #require(model.commitDraft())
        #expect(library.snapshot.todo(id)?.area == area)
        #expect(titles(.inbox).isEmpty)
        #expect(titles(.anytime) == ["whenever"])
    }

    @Test func searchGroupsByHome() throws {
        let p = try #require(library.addProject("Garden", area: nil))
        library.addTodo("water roses", at: .project(p))
        library.addTodo("buy roses", at: .inbox)
        let groups = SearchGroup.make(library.search("roses"), library: library)
        #expect(groups.map(\.title) == ["Inbox", "Garden"])
    }
}
