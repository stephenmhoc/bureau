import BureauCore
import Foundation

/// Small additions for the apps' views.
public extension Library {
    /// The Trash's to-dos, those inside something else there included: deleted ones, which the snapshot leaves out, except discarded and purged ones, most recently
    /// deleted first. Deleting keeps a tombstone with the record's fields, so they're read from the store; reading
    /// `loadedVersion` first makes views that call this update with every change.
    func trash() -> ListContent {
        _ = loadedVersion
        let todos = trashedStates(.todo).compactMap { s -> Todo? in
            var s = s
            s.deleted = false
            return Todo(s)
        }
        return ListContent(sections: [ListSection(kind: .plain, title: nil, todos: todos)], suggested: [], projects: [])
    }

    /// Deleted records of one type that the Trash holds, newest deletion first (by the clock of the op that deleted
    /// each), ties by id. Discarded records (undone creations, unused repeat copies) were never really there, unless
    /// someone was writing in one, and purged ones are gone.
    internal func trashedStates(_ type: RecordType) -> [RecordState] {
        ((try? store.deletedRecords(type)) ?? []).filter(\.isInTrash)
            .sorted { a, b in a.deletion != b.deletion ? a.deletion > b.deletion : a.ref.id.uuidString < b.ref.id.uuidString }
    }
}
