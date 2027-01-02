import BureauCore
import Foundation

/// One thing that was deleted, with what went to the Trash along with it: a to-do, note, project, area, folder or heading. A
/// project's to-dos are in its item rather than items of their own, as they come back with it.
public struct TrashItem: Identifiable, Sendable, Equatable {
    public var ref: RecordRef
    /// A note without one goes by its first words, as in its list. Empty when it has none.
    public var title: String
    /// How its notes or its text starts, without Markdown, and then a to-do's checklist.
    public var lines: [String]
    /// What it was in, outermost first. Empty for the Inbox and for an area.
    public var place: [String]
    public var deletedAt: Date
    /// Only for a to-do.
    public var todo: Todo?
    public var isJournal = false
    /// Everything that was deleted with it, in that order, however deep.
    public var inside: [TrashItem] = []

    public var id: UUID { ref.id }

    /// "5 to-dos, 1 folder and 2 notes": nil when nothing was deleted with it. Headings aren't counted.
    public var insideText: String? {
        func count(_ type: RecordType, _ one: String) -> String? {
            let n = inside.count { $0.ref.type == type }
            return n == 0 ? nil : n == 1 ? "1 \(one)" : "\(n) \(one)s"
        }
        let parts = [count(.project, "project"), count(.todo, "to-do"), count(.folder, "folder"), count(.note, "note")].compactMap(\.self)
        guard let last = parts.last else { return nil }
        return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and \(last)"
    }
}

public extension Library {
    /// What's in the Trash, newest deletion first, one item for each thing that was deleted. It's everything `emptyTrash()`
    /// deletes and `trashCount` counts, when what's inside each is counted too.
    func trashItems() -> [TrashItem] {
        _ = loadedVersion
        let trash = TrashContents(self), trashed = Dictionary(trash.states.map { ($0.ref, $0) }) { a, _ in a }
        var items: [RecordRef: TrashItem] = [:], nested: Set<RecordRef> = []
        // Newest first, so what's inside something is there before it.
        for state in trash.states.reversed() {
            var item = item(state, trashed)
            item.inside = trash.deleted(with: state).compactMap { items[$0.ref] }
            nested.formUnion(item.inside.map(\.ref))
            items[state.ref] = item
        }
        return trash.states.reversed().filter { !nested.contains($0.ref) }.compactMap { items[$0.ref] }
    }

    /// Which record in the Trash has this id.
    func trashedRef(_ id: UUID) -> RecordRef? { TrashContents(self).states.first { $0.ref.id == id }?.ref }

    private func item(_ s: RecordState, _ trashed: [RecordRef: RecordState]) -> TrashItem {
        var there = s
        there.deleted = false
        let todo = Todo(there), note = Note(there)
        var lines = Note.plainLines(todo?.notes ?? note?.body ?? "", limit: 12)
        // Its first words are its title.
        if let note, note.title.allSatisfy(\.isWhitespace) { lines = Array(lines.dropFirst()) }
        if let todo { lines += todo.checklist.map(\.title) }
        return TrashItem(ref: s.ref, title: note?.displayTitle ?? s.fields["title"]?.string ?? "", lines: lines, place: place(of: s, trashed),
                         deletedAt: Date(timeIntervalSince1970: Double(s.deletion.millis) / 1000), todo: todo, isJournal: note?.kind == .journal)
    }

    /// The names of what it was in, whether that's in the Trash too or not.
    private func place(of s: RecordState, _ trashed: [RecordRef: RecordState]) -> [String] {
        let here = snapshot
        func id(_ type: RecordType, in s: RecordState?) -> UUID? { s?.fields[type.rawValue]?.string.flatMap(UUID.init(uuidString:)) }
        func name(_ type: RecordType, _ id: UUID?, _ live: String?) -> String? {
            (live ?? id.flatMap { trashed[RecordRef(type, $0)]?.fields["title"]?.string }).flatMap { $0.isEmpty ? nil : $0 }
        }
        let headingID = id(.heading, in: s), folder = id(.folder, in: s), area = id(.area, in: s)
        // An agent may have named only the heading.
        let project = id(.project, in: s) ?? here.heading(headingID)?.project ?? headingID.flatMap { id(.project, in: trashed[RecordRef(.heading, $0)]) }
        let heading = name(.heading, headingID, here.heading(headingID)?.title)
        // A project says where it is well enough, and so does a folder.
        if let list = name(.project, project, here.project(project)?.title) ?? name(.folder, folder, here.folder(folder)?.title) { return [list, heading].compactMap(\.self) }
        return [name(.area, area, here.area(area)?.title)].compactMap(\.self)
    }
}

/// The Trash's records, and which were deleted in one go.
struct TrashContents {
    /// In the order they were deleted.
    let states: [RecordState]

    @MainActor init(_ library: Library) {
        states = [RecordType.area, .project, .folder, .heading, .todo, .note].flatMap { library.trashedStates($0) }
            .sorted { ($0.deletion, $0.ref.id.uuidString) < ($1.deletion, $1.ref.id.uuidString) }
    }

    /// What was in a project, area or folder and went with it, however deep, in the order it was deleted. Nothing for anything else.
    ///
    /// `deleteList` deletes the list, then what's in it, in one go: the same device's next deletions of things in it, up to a
    /// pause. After one, something put back on its own was deleted again on its own.
    func deleted(with list: RecordState) -> ArraySlice<RecordState> {
        guard [.project, .area, .folder].contains(list.ref.type) else { return [] }
        var last = list.deletion.millis, within: Set<RecordRef> = [list.ref]
        return states.drop { $0.deletion <= list.deletion }.filter { $0.deletion.node == list.deletion.node }
            .filter { s in
                // Each is deleted before what's in it.
                guard s.containers.contains(where: within.contains) else { return false }
                within.insert(s.ref)
                return true
            }
            .prefix { s in
                defer { last = s.deletion.millis }
                return s.deletion.millis - last <= 2000
            }
    }
}

extension RecordState {
    /// When it was deleted.
    var deletion: HLC { clocks[Schema.deleted] ?? .zero }

    /// The project, heading, folder and area it names as the ones it's in.
    var containers: [RecordRef] {
        [RecordType.project, .heading, .folder, .area].compactMap { type in
            fields[type.rawValue]?.string.flatMap(UUID.init(uuidString:)).map { RecordRef(type, $0) }
        }
    }
}
