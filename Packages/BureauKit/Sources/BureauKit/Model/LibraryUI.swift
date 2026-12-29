import BureauCore
import Foundation

/// Small additions for the apps' views.
public extension Library {
    /// The Trash's to-dos: deleted ones, which the snapshot leaves out, except discarded and purged ones, most recently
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

    /// The Trash's deleted projects, areas, headings and notes, most recently deleted first. With `trash()`'s to-dos, that's
    /// everything `emptyTrash()` deletes and `trashCount` counts.
    func trashedLists() -> [TrashedList] {
        _ = loadedVersion
        return Self.newestDeletionFirst([RecordType.project, .area, .heading, .note].flatMap(trashedStates))
            .map { s in
                var there = s
                there.deleted = false
                // A note without a title goes by its first words, as in its list.
                return TrashedList(ref: s.ref, title: Note(there)?.displayTitle ?? s.fields["title"]?.string ?? "", isFolder: NoteFolder.isFolder(s))
            }
    }

    /// Deleted records of one type that the Trash holds, newest deletion first (by the clock of the op that deleted
    /// each), ties by id. Discarded records (undone creations, unused repeat copies) were never really there, unless
    /// someone was writing in one, and purged ones are gone.
    internal func trashedStates(_ type: RecordType) -> [RecordState] {
        let states = (try? store.records(type, includeDeleted: true)) ?? []
        return Self.newestDeletionFirst(states.filter(\.isInTrash))
    }

    private static func newestDeletionFirst(_ states: [RecordState]) -> [RecordState] {
        states.sorted { a, b in
            let x = a.clocks[Schema.deleted] ?? .zero, y = b.clocks[Schema.deleted] ?? .zero
            return x != y ? x > y : a.ref.id.uuidString < b.ref.id.uuidString
        }
    }
}

/// A deleted project, area, heading or note in the Trash.
public struct TrashedList: Hashable, Sendable, Identifiable {
    public var ref: RecordRef
    public var title: String
    /// A folder of notes, which is an area as records go.
    public var isFolder = false
    public var id: UUID { ref.id }
}
