import BureauCore
import Foundation

/// Small additions for the apps' views.
public extension Library {
    /// The Trash: deleted to-dos, which the snapshot leaves out. Deleting keeps a tombstone with the record's fields,
    /// so they're read from the store; reading `snapshot` first makes views that call this update with every change.
    func trash() -> ListContent {
        _ = snapshot
        let states = (try? store.records(.todo, includeDeleted: true)) ?? []
        let todos = states.filter(\.deleted).compactMap { s -> Todo? in
            var s = s
            s.deleted = false
            return Todo(s)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return ListContent(sections: [ListSection(kind: .plain, title: nil, todos: todos)], suggested: [], projects: [])
    }
}
