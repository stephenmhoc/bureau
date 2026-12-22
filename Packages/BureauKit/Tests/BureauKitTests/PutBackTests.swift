import BureauCore
import BureauEngine
import Foundation
import Synchronization
import Testing
@testable import BureauKit

/// Putting lists back from the Trash with what was deleted along with them, and to-dos whose list is gone.
extension LibraryTests {
    private func undoManager() -> UndoManager {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }

    /// The lists a to-do shows in.
    private func lists(with id: UUID) -> [ListID] {
        let all: [ListID] = [.inbox, .today, .upcoming, .anytime, .someday, .logbook]
            + library.snapshot.projects.map { .project($0.id) } + library.snapshot.areas.map { .area($0.id) }
        return all.filter { library.list($0).allTodos.contains { $0.id == id } }
    }

    @Test func puttingAProjectBackBringsWhatWasDeletedWithIt() throws {
        let undo = undoManager()
        let p = try #require(library.addProject("P", area: nil))
        let h = try #require(library.addHeading("H", project: p))
        library.addTodo("a", at: .project(p))
        library.addTodo("b", at: .project(p, heading: h))
        // As an agent may write it: only the heading, not the project.
        try library.store.perform(.create(["title": "c", "state": "open", "heading": .ref(h)]), on: RecordRef(.todo, .v7()))
        library.reload()
        let earlier = try #require(library.addTodo("trashed earlier", at: .project(p)))
        library.delete(RecordRef(.todo, earlier))
        library.deleteList(RecordRef(.project, p))
        #expect(Set(library.trashedLists().map(\.title)) == ["P", "H"])
        #expect(library.trashCount == library.trashedLists().count + library.trash().count)

        undo.beginUndoGrouping()
        library.putBack([p], undo: undo)
        undo.endUndoGrouping()
        #expect(Set(titles(.project(p))) == ["a", "b", "c"])
        #expect(library.snapshot.heading(h) != nil)
        #expect(library.trash().allTodos.map(\.title) == ["trashed earlier"])
        #expect(library.trashedLists().isEmpty && library.trashCount == 1)

        // One undo step, after which it can all be put back again.
        undo.undo()
        #expect(library.snapshot.projects.isEmpty && library.snapshot.todos.isEmpty && library.trashCount == 6)
        library.putBack([p])
        #expect(Set(titles(.project(p))) == ["a", "b", "c"])
    }

    @Test func puttingAnAreaBackBringsItsProjects() throws {
        let area = try #require(library.addArea("Work"))
        let earlier = try #require(library.addProject("Earlier", area: area))
        library.addTodo("in Earlier", at: .project(earlier))
        let p = try #require(library.addProject("P", area: area))
        library.addTodo("in P", at: .project(p))
        library.addTodo("in Work", at: .area(area))
        library.deleteList(RecordRef(.project, earlier))
        library.deleteList(RecordRef(.area, area))
        library.putBack([area])
        #expect(library.snapshot.projects.map(\.title) == ["P"])
        #expect(Set(library.snapshot.todos.map(\.title)) == ["in P", "in Work"])
        #expect(library.snapshot.project(p)?.area == area)
        #expect(library.trash().allTodos.map(\.title) == ["in Earlier"])
    }

    @Test func aHeadingBringsItsProjectBack() throws {
        let p = try #require(library.addProject("P", area: nil))
        let h = try #require(library.addHeading("H", project: p))
        library.deleteList(RecordRef(.project, p))
        library.putBack([h])
        #expect(library.list(.project(p)).sections.map(\.title) == [nil, "H"])
        #expect(library.snapshot.project(p) != nil && library.trashCount == 0)
        // With its project gone for good, it stays where it can be seen.
        library.deleteList(RecordRef(.project, p))
        library.deleteImmediately([RecordRef(.project, p)])
        library.putBack([h])
        #expect(library.trashedLists().map(\.title) == ["H"])
    }

    @Test func deletingAProjectForGoodTakesItsHeadingsButNotItsToDos() throws {
        let p = try #require(library.addProject("P", area: nil))
        let h = try #require(library.addHeading("H", project: p))
        let a = try #require(library.addTodo("a", at: .project(p)))
        library.deleteList(RecordRef(.project, p))
        library.deleteImmediately(ids: [h, p])   // both selected
        #expect(library.lastError == nil)
        #expect(library.trashedLists().isEmpty)
        library.putBack([a])
        #expect(lists(with: a) == [.anytime])
    }

    @Test func whatWasDeletedAgainOnItsOwnStaysInTheTrash() throws {
        let start = UInt64(Date().timeIntervalSince1970 * 1000), later = Atomic<UInt64>(0)
        let l = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test", wallClock: { start + later.load(ordering: .relaxed) }))
        let p = try #require(l.addProject("P", area: nil))
        let a = try #require(l.addTodo("a", at: .project(p)))
        l.addTodo("b", at: .project(p))
        l.deleteList(RecordRef(.project, p))
        l.putBack([a])
        later.store(60_000, ordering: .relaxed)
        l.delete(RecordRef(.todo, a))
        l.putBack([p])
        #expect(l.list(.project(p)).allTodos.map(\.title) == ["b"])
        #expect(l.trash().allTodos.map(\.title) == ["a"])
    }

    @Test func aToDoPutBackWithoutItsProjectShowsUntilTheProjectReturns() throws {
        let p = try #require(library.addProject("P", area: nil))
        let a = try #require(library.addTodo("a", at: .project(p)))
        library.deleteList(RecordRef(.project, p))
        library.putBack([a])
        #expect(lists(with: a) == [.anytime])
        library.putBack([p])
        #expect(titles(.project(p)) == ["a"])
    }

    @Test func aToDoInAListDeletedElsewhereStillShows() throws {
        let p = try #require(library.addProject("P", area: nil))
        let h = try #require(library.addHeading("H", project: p))
        let other = try #require(library.addProject("Other", area: nil))
        let area = try #require(library.addArea("Area"))
        let inArea = try #require(library.addTodo("in area", at: .area(area)))
        let under = try #require(library.addTodo("under heading", at: .project(p, heading: h)))
        let loose = try #require(library.addTodo("in Other", at: .project(other)))
        let dated = try #require(library.addTodo("in Other today", at: .project(other), fields: ["when": .string(today.description)]))
        let someday = try #require(library.addTodo("in Other someday", at: .project(other), fields: ["when": "someday"]))
        let ops = try library.store.pending().count
        // Only the lists go, as when the to-dos were added on a device that hadn't heard.
        for ref in [RecordRef(.heading, h), RecordRef(.project, other), RecordRef(.area, area)] { library.delete(ref) }
        #expect(lists(with: under) == [.anytime, .project(p)])
        #expect(library.list(.project(p)).sections.map(\.kind) == [.plain])
        #expect(lists(with: loose) == [.anytime])
        #expect(lists(with: dated) == [.today, .anytime])
        #expect(lists(with: someday) == [.someday])
        #expect(lists(with: inArea) == [.anytime])
        #expect(ListSession(library: library).home(of: loose) == .anytime)
        #expect(try library.store.pending().count == ops + 3, "showing them writes nothing")
    }

    @Test func aToDoReopenedUnderAnArchivedHeadingShowsInItsProject() throws {
        let p = try #require(library.addProject("P", area: nil))
        let h = try #require(library.addHeading("H", project: p))
        let a = try #require(library.addTodo("a", at: .project(p, heading: h)))
        library.complete(a)
        library.set(RecordRef(.heading, h), ["archived": true])
        library.reopen(a)
        #expect(titles(.project(p)) == ["a"])
    }
}
