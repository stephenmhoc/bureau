import BureauCore
import Foundation

/// A device can be limited to some lists. The server refuses anything it files elsewhere, so new things go where
/// they'll sync.
public extension Library {
    /// Where new things with no list go on a device that doesn't sync the Inbox: the first area it syncs, or else the
    /// first project. nil when it does sync it (or no server has said), and things can go where they were put.
    var unfiledHome: ListID? {
        guard let scope, !scope.everything, !scope.unfiled else { return nil }
        if let area = snapshot.areas.first(where: { scope.areas.contains($0.id) }) { return .area(area.id) }
        return snapshot.projects.first { $0.isOpen && scope.projects.contains($0.id) }.map { .project($0.id) }
    }

    /// Whether things in no list sync here, so that there's an Inbox to show and to move things to.
    var syncsInbox: Bool {
        guard let scope else { return true }
        return scope.everything || scope.unfiled
    }

    /// Whether there's an Inbox to show. On a device that doesn't sync it, only while something here has lost its list.
    var hasInbox: Bool { syncsInbox || snapshot.badge(.inbox, today: today) > 0 }

    /// Whether this device has the whole library, and so may change the settings all of them share.
    var hasEverything: Bool {
        scope?.everything ?? true
    }

    /// Where the Inbox leads here: to itself, or on a device that doesn't sync it to where new things go instead.
    var inboxOrHome: ListID { unfiledHome ?? .inbox }

    /// Where a to-do with no list goes once it has a date: the area I chose in Settings, or else the first. nil when there's
    /// none here, and it stays in the Inbox.
    var defaultArea: UUID? {
        let scope = scope ?? .all, areas = snapshot.areas.filter { scope.contains(.init(area: $0.id)) }
        let chosen = chosenDefaultArea
        return (areas.first { $0.id == chosen } ?? firstArea)?.id
    }

    /// The first area this device syncs, in the order they were made.
    var firstArea: Area? {
        let scope = scope ?? .all, areas = snapshot.areas.filter { scope.contains(.init(area: $0.id)) }
        return areas.first { !$0.wasFolder } ?? areas.first
    }

    /// The one chosen, while it's there. nil goes by the areas' order.
    var chosenDefaultArea: UUID? { settingsArea(Schema.defaultArea) }
    /// Where new handwritten pages go. nil is the Inbox.
    var handwrittenArea: UUID? { settingsArea(Schema.handwrittenArea) }

    @discardableResult
    func setDefaultArea(_ id: UUID?) -> Bool { setSetting(Schema.defaultArea, id.map { .ref($0) } ?? .null) }
    @discardableResult
    func setHandwrittenArea(_ id: UUID?) -> Bool { setSetting(Schema.handwrittenArea, id.map { .ref($0) } ?? .null) }

    private func settingsArea(_ key: String) -> UUID? {
        _ = loadedVersion
        let id = (try? store.record(Schema.settings))?.fields[key]?.string.flatMap(UUID.init(uuidString:))
        return snapshot.area(id)?.id
    }

    /// Makes what were folders of notes ordinary areas, now that an area holds notes itself. The mark is cleared rather than
    /// left, since older apps show no to-dos in an area that has it. An empty one with the name
    /// of an ordinary area was that area's place for notes, and goes to the Trash rather than show twice.
    /// Call it when everything has synced, or one could look empty that isn't. Only a device with the whole library may.
    func retireFolders() {
        let s = snapshot, folders = s.areas.filter(\.wasFolder)
        guard !folders.isEmpty, scope?.everything == true else { return }
        _ = run {
            for f in folders {
                let isEmpty = !s.todos.contains { $0.area == f.id } && !s.projects.contains { $0.area == f.id } && !s.notes.contains { $0.area == f.id }
                    && s.folders(in: NotePlace(area: f.id)).isEmpty
                try store.perform(.set(["holds": .null]), on: f.ref)
                let isTwin = s.areas.contains { !$0.wasFolder && $0.title.localizedCaseInsensitiveCompare(f.title) == .orderedSame }
                if isEmpty, isTwin { try store.perform(.delete, on: f.ref) }
            }
        }
    }

    /// The name of `unfiledHome`, to say where a new to-do will go.
    var unfiledHomeTitle: String? {
        switch unfiledHome {
        case .area(let id): snapshot.areas.first { $0.id == id }?.title
        case .project(let id): snapshot.projects.first { $0.id == id }?.title
        default: nil
        }
    }

    /// The fields that file a new to-do or project with no list under `unfiledHome`.
    internal func homeFields(for type: RecordType, _ fields: Fields) -> Fields {
        guard ["area", "project", "heading", Schema.folder].allSatisfy({ (fields[$0] ?? .null).isNull }) else { return [:] }
        switch unfiledHome {
        case .area(let id): return ["area": .ref(id)]
        case .project(let id) where type != .project: return ["project": .ref(id)]
        default: return [:]
        }
    }

    /// The lists a record of `type` can move to and sync, areas, then open projects.
    func syncedLists(for type: RecordType = .todo) -> [(title: String, placement: TodoPlacement)] {
        guard [.todo, .note, .project, .folder].contains(type) else { return [] }
        let scope = scope ?? .all
        let areas = snapshot.areas.filter { scope.contains(.init(area: $0.id)) }.map { (title: $0.title, placement: TodoPlacement.area($0.id)) }
        if type == .project { return areas }
        return areas + snapshot.projects.filter { $0.isOpen && scope.contains(.init(area: $0.area, project: $0.id)) }
            .map { (title: $0.title, placement: TodoPlacement.project($0.id)) }
    }

    /// Moves a to-do, note or project to one of its `syncedLists`.
    func refile(_ ref: RecordRef, to placement: TodoPlacement) {
        if ref.type == .todo { return move([ref.id], to: placement) }
        switch placement {
        case .area(let id): set(ref, ref.type == .project ? ["area": .ref(id)] : NotePlace(area: id).fields)
        case .project(let id, _): set(ref, NotePlace(project: id).fields)
        default: break
        }
    }
}
