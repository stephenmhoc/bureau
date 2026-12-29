import BureauCore
import Foundation

/// Bringing in a few changed records without building the whole snapshot again: what it ends as is exactly what
/// `LibrarySnapshot(_:)` makes of all of them, which `IncrementalSnapshotTests` checks.
extension LibrarySnapshot {
    /// Records that show differently now: nil for one that's gone.
    struct Changes {
        fileprivate(set) var todos: [(id: UUID, new: Todo?)] = []
        fileprivate(set) var notes: [(id: UUID, new: Note?)] = []
        fileprivate(set) var links: [(id: UUID, new: Link?)] = []
        var isEmpty: Bool { todos.isEmpty && notes.isEmpty && links.isEmpty }
    }

    /// What's different about `new` and `gone`, or nil when it's an area, project, folder or heading: those decide where everything
    /// else shows.
    func changes(from new: [RecordState], gone: [RecordRef]) -> Changes? {
        var out = Changes()
        for ref in gone {
            switch ref.type {
            case .todo: if todosByID[ref.id] != nil { out.todos.append((ref.id, nil)) }
            case .note: if notesByID[ref.id] != nil { out.notes.append((ref.id, nil)) }
            case .link: out.links.append((ref.id, nil))
            default: return nil
            }
        }
        for s in new {
            let id = s.ref.id
            switch s.ref.type {
            case .todo:
                let t = Todo(s).map(placed)
                if t != todosByID[id] { out.todos.append((id, t)) }
            case .note:
                let n = Note(s).map(placed)
                if n != notesByID[id] { out.notes.append((id, n)) }
            case .link:
                let l = Link(s)
                if l != links.first(where: { $0.id == id }) { out.links.append((id, l)) }
            case .area: if Area(s) != areasByID[id] { return nil }
            case .project:
                guard var p = Project(s) else { return nil }
                if area(p.area) == nil { p.area = nil }
                if p != projectsByID[id] { return nil }
            case .folder: if Folder(s) != foldersByID[id] { return nil }
            case .heading: if Heading(s) != headingsByID[id] { return nil }
            default: break
            }
        }
        return out
    }

    mutating func apply(_ changes: Changes) {
        for (id, new) in changes.todos { Self.replace(&todos, todosByID[id], new, by: Self.todoOrder) }
        for (id, new) in changes.notes { Self.replace(&notes, notesByID[id], new, by: Self.noteOrder) }
        for (id, new) in changes.links { Self.replace(&links, links.first { $0.id == id }, new, by: Self.linkOrder) }
        remember(changes)
    }

    private static func replace<T: Equatable>(_ all: inout [T], _ old: T?, _ new: T?, by order: (T, T) -> Bool) {
        /// How many come before it.
        func place(_ x: T) -> Int {
            var low = 0, high = all.count
            while low < high {
                let mid = (low + high) / 2
                if order(all[mid], x) { low = mid + 1 } else { high = mid }
            }
            return low
        }
        guard let old else { if let new { all.insert(new, at: place(new)) }; return }
        let i = place(old)
        // Most changes leave it where it is.
        if let new, i == 0 || order(all[i - 1], new), i + 1 == all.count || order(new, all[i + 1]) { all[i] = new; return }
        all.remove(at: i)
        if let new { all.insert(new, at: place(new)) }
    }
}
