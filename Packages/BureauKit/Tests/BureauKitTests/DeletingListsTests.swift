import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

@MainActor
@Suite struct DeletingLists {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))

    func make(_ type: RecordType, _ fields: Fields) throws -> RecordRef {
        let ref = RecordRef(type, .v7())
        try library.store.perform(.create(fields), on: ref)
        library.reload()
        return ref
    }

    /// The same question wherever it's asked, counting notes too, and saying where it all goes.
    @Test func theQuestionCountsWhatGoes() throws {
        let area = try make(.area, ["title": "Home"]), project = try make(.project, ["title": "Garden", "area": .ref(area.id)])
        let empty = try make(.project, ["title": ""])
        #expect(library.questionBeforeDeleting(empty) == nil && library.questionBeforeDeleting(project) == nil)
        #expect(try #require(library.questionBeforeDeleting(area)).message == "1 project goes to the Trash with it. You can put it all back from there.")
        _ = try make(.note, ["kind": "note", "body": "x\n", "project": .ref(project.id)])
        let q = try #require(library.questionBeforeDeleting(project))
        #expect(q.title == "Delete “Garden”?" && q.message == "1 note goes to the Trash with it. You can put it all back from there.")
        let heading = try make(.heading, ["title": "H", "project": .ref(project.id)])
        _ = try make(.todo, ["title": "a", "state": "open", "heading": .ref(heading.id)])
        _ = try make(.todo, ["title": "b", "state": "completed", "project": .ref(project.id)])
        _ = try make(.todo, ["title": "c", "state": "open", "area": .ref(area.id)])
        _ = try make(.note, ["kind": "note", "body": "y\n", "area": .ref(area.id)])
        #expect(library.questionBeforeDeleting(project)?.message.hasPrefix("1 open to-do and 1 note go to") == true)
        #expect(library.questionBeforeDeleting(area)?.message.hasPrefix("1 project, 2 open to-dos and 2 notes go to") == true)
        _ = try make(.todo, ["title": "d", "state": "suggested", "project": .ref(project.id)])
        #expect(library.questionBeforeDeleting(area)?.message.hasPrefix("1 project, 2 open to-dos, 1 suggestion and 2 notes go to") == true)
        // As it says.
        library.deleteList(area)
        #expect(library.snapshot.notes.isEmpty && library.snapshot.todos.isEmpty && library.snapshot.projects.count == 1)
    }
}
