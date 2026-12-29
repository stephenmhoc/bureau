import BureauCore
import BureauKit
import SwiftUI

/// A place notes and folders can be filed in, as the Move pickers and menus list them.
struct FilingPlace: Identifiable, Hashable {
    var place: NotePlace
    var title: String
    var symbol: String
    /// How far in it is: a project in its area, a folder in what it's in.
    var level = 0
    /// Where a folder is, for when the rows above it aren't shown: "Work › Clients".
    var inside: String?
    var id: NotePlace { place }

    var tint: Color { place.folder != nil ? Palette.note : place.project != nil || place.isInbox ? Palette.blue : Palette.metaIcon }
}

extension LibrarySnapshot {
    /// Every open project and area with the folders in them, laid out as the sidebar has them. Without the Inbox, which is for notes.
    /// - Parameter folder: one that's to be moved, which can't go in itself.
    func filingPlaces(moving folder: UUID? = nil) -> [FilingPlace] {
        func folders(in place: NotePlace, _ level: Int) -> [FilingPlace] {
            folderTree(in: place).map { f, depth in
                FilingPlace(place: NotePlace(folder: f.id), title: f.name, symbol: "folder", level: level + depth, inside: inside(f))
            }
        }
        func project(_ p: Project, _ level: Int) -> [FilingPlace] {
            let place = NotePlace(project: p.id)
            return [FilingPlace(place: place, title: p.title.isEmpty ? "New Project" : p.title, symbol: "circle", level: level)] + folders(in: place, level + 1)
        }
        let all = projects.filter { $0.isOpen && area($0.area) == nil }.flatMap { project($0, 0) } + folders(in: NotePlace(), 0)
            + areas.flatMap { a in
                let place = NotePlace(area: a.id)
                return [FilingPlace(place: place, title: a.title.isEmpty ? "New Area" : a.title, symbol: areaSymbol(a.title))]
                    + folders(in: place, 1) + projects.filter { $0.isOpen && $0.area == a.id }.flatMap { project($0, 1) }
            }
        return folder.map { f in all.filter { canMove(folder: f, to: $0.place) } } ?? all
    }

    /// The names of what a folder is in, the outermost first, or nil when it's on its own.
    func inside(_ f: Folder) -> String? {
        let path = path(of: f.id), home = path.first?.place ?? f.place
        let project = project(home.project)
        let names = [area(home.area ?? project?.area)?.title, project?.title].compactMap(\.self) + path.dropLast().map(\.name)
        return names.isEmpty ? nil : names.joined(separator: " › ")
    }

    /// The list that has a note's row in it: its folder, its area's notes, the Inbox or the journal.
    func page(of n: Note) -> ListID {
        if n.kind == .journal { return .journal }
        return n.folder.map { .folder($0) } ?? areaID(of: n).map(ListID.areaNotes) ?? (n.inInbox ? .inbox : .notes)
    }
}

/// What can be done with a folder, in its menus.
struct FolderMenu: View {
    let folder: Folder
    let library: Library
    let undo: UndoManager?
    let addFolder: (NotePlace) -> Void
    let rename: () -> Void
    let delete: () -> Void

    var body: some View {
        let s = library.snapshot
        Button("New Folder Inside", systemImage: "folder.badge.plus") { addFolder(NotePlace(folder: folder.id)) }
        Button("Rename", systemImage: "pencil", action: rename)
        Menu("Move to", systemImage: "arrow.right") {
            // On a device limited to some lists it would be gone from here.
            if library.syncsInbox {
                Button("No Area", systemImage: "folder") { library.moveFolder(folder.id, to: NotePlace(), undo: undo) }.disabled(folder.place.isInbox)
                Divider()
            }
            ForEach(s.filingPlaces(moving: folder.id)) { d in
                Button { library.moveFolder(folder.id, to: d.place, undo: undo) } label: {
                    // A menu shows no indent, so a folder says where it is.
                    Label { Text(d.title); if let inside = d.inside { Text(inside) } } icon: { Image(systemName: d.symbol) }
                }
                .disabled(d.place == folder.place)
            }
        }
        Divider()
        Button("Delete Folder", systemImage: "trash", role: .destructive, action: delete)
    }
}
