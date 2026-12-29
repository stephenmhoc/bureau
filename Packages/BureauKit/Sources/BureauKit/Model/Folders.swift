import BureauCore
import Foundation

/// A folder of notes, and of other folders. It's in an area, a project or a folder, or on its own beside the areas, and what's
/// in it is wherever it is: moving it moves everything in it.
public struct Folder: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var sortKey: String
    public var area: UUID?
    public var project: UUID?
    /// The folder it's in.
    public var folder: UUID?

    public var ref: RecordRef { RecordRef(.folder, id) }
    /// What it's shown as: a new one has no title yet.
    public var name: String { title.isEmpty ? "New Folder" : title }
    public var place: NotePlace { NotePlace(area: area, project: project, folder: folder) }

    public init?(_ s: RecordState) {
        guard s.ref.type == .folder, !s.deleted else { return nil }
        func id(_ key: String) -> UUID? { s.fields[key]?.string.flatMap(UUID.init(uuidString:)) }
        self.id = s.ref.id
        title = s.fields["title"]?.string ?? ""
        sortKey = s.fields["sortKey"]?.string ?? ""
        (area, project, folder) = (id("area"), id("project"), id(Schema.folder))
    }

    /// Each in one place that's there: the folder it names, or else the project, or else the area.
    static func settled(_ folders: [Folder], in s: LibrarySnapshot) -> [Folder] {
        let all = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        /// Whether it's the one to come out of a circle of folders, each inside the next. The server lets none be made, but a move it
        /// hasn't seen yet can make one here with a move from another device.
        func leadsACircle(_ f: Folder) -> Bool {
            var seen: Set<UUID> = [f.id], at = f
            while let up = at.folder.flatMap({ all[$0] }) {
                if up.id == f.id { return seen.allSatisfy { f.id.uuidString <= $0.uuidString } }
                guard seen.insert(up.id).inserted else { return false }
                at = up
            }
            return false
        }
        return folders.map { f in
            var f = f
            if f.folder.map({ all[$0] == nil }) ?? false || f.folder != nil && leadsACircle(f) { f.folder = nil }
            (f.area, f.project) = f.folder != nil ? (nil, nil) : s.project(f.project) != nil ? (nil, f.project) : (s.area(f.area)?.id, nil)
            return f
        }
    }
}

/// Where a note or a folder is, or goes: a folder, a project or an area. With none of them a note is in the Inbox, and a folder is
/// on its own beside the areas.
public struct NotePlace: Hashable, Sendable {
    public var area: UUID?
    public var project: UUID?
    public var folder: UUID?

    /// Only one counts: the folder, or else the project.
    public init(area: UUID? = nil, project: UUID? = nil, folder: UUID? = nil) {
        self.folder = folder
        self.project = folder == nil ? project : nil
        self.area = folder == nil && project == nil ? area : nil
    }

    /// The place a list stands for: an area, a project or a folder, or else the Inbox.
    public init(_ list: ListID) {
        switch list {
        case .project(let id): self.init(project: id)
        case .folder(let id): self.init(folder: id)
        default: self.init(area: list.area)
        }
    }

    public var isInbox: Bool { self == NotePlace() }

    /// The list that shows what's there.
    public var list: ListID { folder.map { .folder($0) } ?? project.map { .project($0) } ?? area.map { .area($0) } ?? .inbox }

    /// What files something here. All three, since only then does the last of two moves win whole.
    var fields: Fields {
        ["area": area.map { .ref($0) } ?? .null, "project": project.map { .ref($0) } ?? .null, Schema.folder: folder.map { .ref($0) } ?? .null]
    }
}

public extension LibrarySnapshot {
    /// The folders right in a place, in their order. Asked for the Inbox, those on their own.
    func folders(in place: NotePlace) -> [Folder] { foldersByPlace[place] ?? [] }

    /// The folders a list shows as rows, above the notes that are in none of them.
    func folders(in list: ListID) -> [Folder] {
        switch list {
        case .area, .areaNotes, .project, .folder: folders(in: NotePlace(list))
        default: []
        }
    }

    /// A folder and those it's in, the outermost first.
    func path(of folder: UUID?) -> [Folder] { folder.flatMap { pathsByFolder[$0] } ?? [] }

    /// The folders in a place and all those in them, each right after the one it's in, with how deep they are.
    func folderTree(in place: NotePlace) -> [(folder: Folder, depth: Int)] {
        func tree(_ place: NotePlace, _ depth: Int) -> [(folder: Folder, depth: Int)] {
            folders(in: place).flatMap { [($0, depth)] + tree(NotePlace(folder: $0.id), depth + 1) }
        }
        return tree(place, 0)
    }

    /// Whether `inner` is `outer`, or somewhere in it.
    func isFolder(_ inner: UUID?, within outer: UUID) -> Bool { path(of: inner).contains { $0.id == outer } }

    /// Whether a folder can go there: not into itself, nor deeper than folders may.
    func canMove(folder: UUID, to place: NotePlace) -> Bool {
        guard let into = place.folder else { return true }
        let deepest = folderTree(in: NotePlace(folder: folder)).map(\.depth).max().map { $0 + 2 } ?? 1
        return self.folder(into) != nil && !isFolder(into, within: folder) && path(of: into).count + deepest <= Schema.maxFolderDepth
    }

    /// The project or area a place is in, or is, through the folders around it.
    func project(of place: NotePlace) -> UUID? { place.folder == nil ? place.project : path(of: place.folder).first?.project }
    func area(of place: NotePlace) -> UUID? {
        let outer = path(of: place.folder).first?.place ?? place
        return outer.area ?? project(outer.project)?.area
    }
    func projectID(of n: Note) -> UUID? { project(of: n.place) }
    func areaID(of n: Note) -> UUID? { area(of: n.place) }

    /// What the folder, project or area a note is in is called.
    func homeTitle(of n: Note) -> String? { homeTitle(of: n.place) }
    func homeTitle(of place: NotePlace) -> String? { folder(place.folder)?.name ?? homeTitle(project: place.project, area: place.area) }

    /// A list's notes but for those in the folders it shows.
    func looseNotes(in list: ListID) -> [Note] {
        let all = notes(in: list)
        return switch list {
        case .area, .areaNotes: all.filter { $0.folder == nil || projectID(of: $0) != nil }
        case .project: all.filter { $0.folder == nil }
        case .folder(let id): all.filter { $0.folder == id }
        default: all
        }
    }
}

public extension Library {
    /// Makes a folder at the end of those in a place.
    @discardableResult
    func addFolder(_ title: String, in place: NotePlace, undo: UndoManager? = nil) -> UUID? {
        // Below the deepest it goes beside it.
        let deep = place.folder.map { snapshot.path(of: $0).count >= Schema.maxFolderDepth } ?? false
        let place = deep ? snapshot.folder(place.folder)?.place ?? place : place
        var f = place.fields.filter { !$0.value.isNull }
        f["title"] = .string(title)
        f["sortKey"] = .string(lastKey(ofFoldersIn: place))
        f.merge(homeFields(for: .folder, f)) { _, new in new }
        return create(.folder, f, undo: undo, action: "New Folder")
    }

    /// Moves a folder with everything in it. Not into itself.
    /// - Parameter next: the folder there that it goes before, or nil for the end.
    func moveFolder(_ id: UUID, to place: NotePlace, before next: UUID? = nil, undo: UndoManager? = nil) {
        guard let f = snapshot.folder(id), snapshot.canMove(folder: id, to: place) else { return }
        let others = snapshot.folders(in: place).filter { $0.id != id }
        guard let slot = next.flatMap({ next in others.firstIndex { $0.id == next } }) else {
            guard f.place != place || snapshot.folders(in: place).last?.id != id else { return }
            return set(f.ref, place.fields.merging(["sortKey": .string(lastKey(ofFoldersIn: place))]) { $1 }, undo: undo, action: "Move Folder")
        }
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Move Folder") }
        if f.place != place { set(f.ref, place.fields, undo: undo) }
        reorderRecord(f.ref, to: slot, among: others.map { ($0.ref, $0.sortKey) }, undo: undo)
    }

    private func lastKey(ofFoldersIn place: NotePlace) -> String {
        (try? SortKey.between(snapshot.folders(in: place).map(\.sortKey).filter { !$0.isEmpty }.max(), nil)) ?? "V"
    }
}
