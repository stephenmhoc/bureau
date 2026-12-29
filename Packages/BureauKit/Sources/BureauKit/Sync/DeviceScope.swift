import BureauCore
import Foundation

/// A device can be limited to some lists. The server refuses anything it files elsewhere, so new things go where
/// they'll sync.
public extension Library {
    /// Where new things with no list go on a device that doesn't sync the Inbox: the first area it syncs, or else the
    /// first project. nil when it does sync it (or no server has said), and things can go where they were put.
    var unfiledHome: ListID? {
        _ = snapshot
        guard let scope = try? store.scope(), !scope.everything, !scope.unfiled else { return nil }
        if let area = snapshot.areas.first(where: { scope.areas.contains($0.id) }) { return .area(area.id) }
        return snapshot.projects.first { $0.isOpen && scope.projects.contains($0.id) }.map { .project($0.id) }
    }

    /// The folder a new note goes in on a device that syncs no other list.
    private var folderHome: UUID? {
        guard unfiledHome == nil, let scope = try? store.scope(), !scope.everything, !scope.unfiled else { return nil }
        return snapshot.folders.first { scope.areas.contains($0.id) }?.id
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
        guard ["area", "project", "heading"].allSatisfy({ (fields[$0] ?? .null).isNull }) else { return [:] }
        if type == .note, let id = folderHome { return ["area": .ref(id)] }
        switch unfiledHome {
        case .area(let id): return ["area": .ref(id)]
        case .project(let id) where type != .project: return ["project": .ref(id)]
        default: return [:]
        }
    }

    /// The lists a record of `type` can move to and sync, in the sidebar's order: folders for a note, areas, then open projects.
    func syncedLists(for type: RecordType = .todo) -> [(title: String, placement: TodoPlacement)] {
        guard [.todo, .note, .project].contains(type) else { return [] }
        let scope = (try? store.scope()) ?? .all
        let areas = (type == .note ? snapshot.folders.filter { scope.contains(.init(area: $0.id)) }.map { (title: $0.title, placement: TodoPlacement.area($0.id)) } : [])
            + snapshot.areas.filter { scope.contains(.init(area: $0.id)) }.map { (title: $0.title, placement: TodoPlacement.area($0.id)) }
        if type == .project { return areas }
        return areas + snapshot.projects.filter { $0.isOpen && scope.contains(.init(area: $0.area, project: $0.id)) }
            .map { (title: $0.title, placement: TodoPlacement.project($0.id)) }
    }

    /// Moves a to-do, note or project to one of its `syncedLists`.
    func refile(_ ref: RecordRef, to placement: TodoPlacement) {
        if ref.type == .todo { return move([ref.id], to: placement) }
        switch placement {
        case .area(let id): set(ref, ref.type == .project ? ["area": .ref(id)] : ["area": .ref(id), "project": .null])
        case .project(let id, _): set(ref, ["area": .null, "project": .ref(id)])
        default: break
        }
    }
}
