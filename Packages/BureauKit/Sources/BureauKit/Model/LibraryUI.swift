import BureauCore
import Foundation

/// Small additions for the apps' views.
public extension Library {
    /// The Trash: deleted to-dos, which the snapshot leaves out, except discarded and purged ones, most recently
    /// deleted first. Deleting keeps a tombstone with the record's fields, so they're read from the store; reading
    /// `snapshot` first makes views that call this update with every change.
    func trash() -> ListContent {
        _ = snapshot
        let todos = trashedStates(.todo).compactMap { s -> Todo? in
            var s = s
            s.deleted = false
            return Todo(s)
        }
        return ListContent(sections: [ListSection(kind: .plain, title: nil, todos: todos)], suggested: [], projects: [])
    }

    /// Deleted records of one type that the Trash holds, newest deletion first (by the clock of the op that deleted
    /// each), ties by id. Discarded records (undone creations, unused repeat copies) were never really there, and
    /// purged ones are gone.
    internal func trashedStates(_ type: RecordType) -> [RecordState] {
        let states = (try? store.records(type, includeDeleted: true)) ?? []
        return states.filter { $0.deleted && !$0.purged && $0.fields[Schema.discarded] != true }
            .sorted { a, b in
                let x = a.clocks[Schema.deleted] ?? .zero, y = b.clocks[Schema.deleted] ?? .zero
                return x != y ? x > y : a.ref.id.uuidString < b.ref.id.uuidString
            }
    }
}
