import BureauCore
import Foundation

public extension Library {
    /// What to ask before deleting an area, project or folder: nil when it's empty. Everything in it goes to the Trash with it.
    func questionBeforeDeleting(_ ref: RecordRef) -> (title: String, message: String)? {
        let s = snapshot, isArea = ref.type == .area, isFolder = ref.type == .folder
        let projects = isArea ? Set(s.projects.filter { $0.area == ref.id }.map(\.id)) : [ref.id]
        func count(_ n: Int, _ one: String) -> String? { n == 0 ? nil : n == 1 ? "1 \(one)" : "\(n) \(one)s" }
        let todos = s.todos.filter { t in s.projectID(of: t).map(projects.contains) ?? (isArea && t.area == ref.id) }
        func isIn(_ place: NotePlace) -> Bool {
            isFolder ? s.isFolder(place.folder, within: ref.id) : isArea ? s.area(of: place) == ref.id : s.project(of: place) == ref.id
        }
        let notes = s.notes.count { isIn($0.place) }, folders = s.folders.count { isIn($0.place) }
        let open = todos.count { $0.isOpen }, suggested = todos.count { $0.state == .suggested }
        let parts = [isArea ? count(projects.count, "project") : nil, count(open, "open to-do"), count(suggested, "suggestion"), count(folders, "folder"), count(notes, "note")].compactMap(\.self)
        guard !parts.isEmpty else { return nil }
        let what = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and \(parts.last!)"
        let goes = parts.count == 1 && what.hasPrefix("1 ") ? "goes" : "go"
        let name = (isArea ? s.area(ref.id)?.title : isFolder ? s.folder(ref.id)?.title : s.project(ref.id)?.title) ?? ""
        return (name.isEmpty ? "Delete this \(isArea ? "area" : isFolder ? "folder" : "project")?" : "Delete “\(name)”?",
                "\(what) \(goes) to the Trash with it. You can put it all back from there.")
    }
}
