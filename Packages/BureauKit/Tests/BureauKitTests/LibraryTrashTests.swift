import BureauCore
import BureauEngine
import Foundation
import Observation
import Synchronization
import Testing
@testable import BureauKit

/// The Trash: newest deletion first, Empty Trash and Delete Immediately.
extension LibraryTests {
    @Test func theTrashShowsTheNewestDeletionFirst() throws {
        let a = try #require(library.addTodo("first deleted", at: .inbox))
        let b = try #require(library.addTodo("second deleted", at: .inbox))
        let c = try #require(library.addTodo("third deleted", at: .inbox))
        library.delete(RecordRef(.todo, b))
        library.delete(RecordRef(.todo, c))
        library.delete(RecordRef(.todo, a))
        #expect(library.trash().allTodos.map(\.title) == ["first deleted", "third deleted", "second deleted"])
        // Put back and deleted again, it's the newest.
        library.restore(RecordRef(.todo, b))
        library.delete(RecordRef(.todo, b))
        #expect(library.trash().allTodos.first?.title == "second deleted")
    }

    @Test func emptyTrashDeletesEverythingInItForGood() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let p = try #require(library.addProject("Party", area: nil))
        library.addTodo("cake", at: .project(p))
        let keep = try #require(library.addTodo("keep", at: .inbox))
        let loose = try #require(library.addTodo("loose", at: .inbox))
        undo.beginUndoGrouping()
        library.deleteList(RecordRef(.project, p), undo: undo)
        library.delete(RecordRef(.todo, loose), undo: undo)
        undo.endUndoGrouping()
        #expect(library.trashCount == 3)

        library.emptyTrash()
        #expect(library.trash().allTodos.isEmpty && library.trashCount == 0)
        #expect(library.snapshot.todos.map(\.id) == [keep])
        // Never synced, so nothing is left at all; once synced, a tombstone with no fields (see BureauEngine's tests).
        #expect(try library.store.record(RecordRef(.project, p)) == nil)
        #expect(try library.store.record(RecordRef(.todo, loose)) == nil)
        #expect(library.search("cake").isEmpty && library.search("loose").isEmpty)

        // An earlier Delete's undo can't bring anything back.
        undo.undo()
        #expect(library.trash().allTodos.isEmpty)
        #expect(library.snapshot.projects.isEmpty && library.snapshot.todos.map(\.id) == [keep])
    }

    @Test func deleteImmediatelyTakesOnlyWhatsInTheTrash() throws {
        let a = try #require(library.addTodo("gone", at: .inbox))
        let b = try #require(library.addTodo("stays in trash", at: .inbox))
        let c = try #require(library.addTodo("not deleted", at: .inbox))
        library.delete(RecordRef(.todo, a))
        library.delete(RecordRef(.todo, b))
        library.deleteImmediately([RecordRef(.todo, a), RecordRef(.todo, c)])
        #expect(library.trash().allTodos.map(\.title) == ["stays in trash"])
        #expect(library.snapshot.todo(c)?.title == "not deleted")
        #expect(library.lastError == nil)
    }

    @Test func discardedRecordsArentInTheTrashCount() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        library.addTodo("undone", at: .inbox, undo: undo)
        undo.endUndoGrouping()
        undo.undo()
        #expect(library.trashCount == 0)
    }

    /// Pushes this library's changes to `server` and pulls everything back.
    func sync(with server: ServerStore) throws {
        let me = Principal.device(name: "test", scope: .all)
        try library.store.acknowledge(server.push(library.store.pending(), as: me))
        try library.store.apply(server.pull(PullRequest(since: library.store.cursor()), as: me))
        library.reload()
    }

    @Test func aRepeatsPurgedCopyIsReplacedNotLost() throws {
        let server = try ServerStore()
        let id = try weekly()
        library.complete(id)
        let copy = try #require(openCopies().first { $0.id != id })
        library.delete(copy.ref)
        try sync(with: server)
        library.emptyTrash()
        try sync(with: server)
        #expect(try server.record(copy.ref)?.purged == true)
        // Its id stays taken by the tombstone, so the next copy takes one derived from it.
        library.reopen(id)
        library.complete(id)
        let next = try #require(openCopies().first)
        #expect(next.id == UUID.derived(from: copy.id, "after-purge"))
        try sync(with: server)
        #expect(try server.record(next.ref)?.fields["title"] == "weekly")
    }

    @Test func emptyingTheTrashTellsWhatShowsIt() throws {
        let a = try #require(library.addTodo("a", at: .inbox))
        library.delete(RecordRef(.todo, a))
        let list = Flag(), count = Flag()
        withObservationTracking { _ = library.trash() } onChange: { list.set() }
        withObservationTracking { _ = library.trashCount } onChange: { count.set() }
        library.emptyTrash()
        #expect(list.isSet && count.isSet)
    }

    @Test func reopeningTakesBackTheCopyMadeAfterAPurge() throws {
        let id = try weekly()
        library.complete(id)
        let copy = try #require(openCopies().first)
        library.delete(copy.ref)
        // As once synced: a tombstone is left.
        let server = try ServerStore()
        try sync(with: server)
        library.emptyTrash()
        library.reopen(id)
        library.complete(id)
        #expect(openCopies().map(\.id) == [UUID.derived(from: copy.id, "after-purge")])
        library.reopen(id)
        #expect(openCopies().map(\.id) == [id])
    }
}

/// Set when an observed change arrives.
final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}
