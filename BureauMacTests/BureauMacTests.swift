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
        #expect(titles(.inbox) == ["a"], "stays visible while the list is shown")
        model.go(to: .today)
        #expect(titles(.inbox).isEmpty)
    }

    @Test func searchGroupsByHome() throws {
        let p = try #require(library.addProject("Garden", area: nil))
        library.addTodo("water roses", at: .project(p))
        library.addTodo("buy roses", at: .inbox)
        let groups = SearchGroup.make(library.search("roses"), library: library)
        #expect(groups.map(\.title) == ["Inbox", "Garden"])
    }
}
