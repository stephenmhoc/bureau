import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
@testable import BureauMac

/// Which record Items › History… is about, and the sample history shown without a server.
@MainActor
struct HistoryWindowTests {
    let library: Library
    let model: WindowModel

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = WindowModel(library: library)
    }

    @Test func historyIsAboutTheSelectionOrTheListShown() throws {
        let p = try #require(library.addProject("P", area: nil))
        let a = try #require(library.addTodo("a", at: .project(p))), b = try #require(library.addTodo("b", at: .project(p)))
        #expect(model.historyRecord == nil, "a built-in list has none")
        model.go(to: .project(p))
        #expect(model.historyRecord == RecordRef(.project, p))
        model.selection = [a]
        #expect(model.historyRecord == RecordRef(.todo, a))
        model.selection = [a, b]
        #expect(model.historyRecord == nil)

        library.delete(RecordRef(.todo, a))
        model.go(to: .trash)
        model.selection = [a]
        model.showHistory()
        #expect(model.history == HistoryTarget(record: RecordRef(.todo, a), title: "a"), "the Trash's to-dos have one too")
        library.deleteList(RecordRef(.project, p))
        model.selection = [p]
        #expect(model.historyRecord == RecordRef(.project, p))
    }

    #if DEBUG
    @Test func sampleHistoryShowsEveryKindOfEntry() async throws {
        let sample = try #require(SampleData.library())
        let todo = try #require(sample.list(.today).allTodos.first)
        let history = HistoryModel(record: todo.ref, library: sample, fetch: SampleData.history(of: sample))
        await history.load()
        #expect(history.phase == .loaded && history.items.count == 7)
        #expect(history.items[0].superseded && history.items[0].synced != nil)
        #expect(history.items[1].lines.map(\.status) == [.applied, .superseded])
        #expect(history.items.contains { $0.actor.isAgent } && history.items.allSatisfy { !$0.notSynced })
        sample.rename(todo.ref, "Changed here")
        await history.load()
        #expect(history.items.first?.notSynced == true)
    }
    #endif
}
