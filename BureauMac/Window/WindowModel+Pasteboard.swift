import AppKit
import BureauCore
import BureauKit

/// Copy, cut and paste of to-dos, the Finder's way, which Things follows: ⌘C copies, ⌘V pastes copies here, and
/// Edit › Move Here (⌥⌘V) moves the copied to-dos here instead. ⌘X then ⌘V moves them too, as a spreadsheet's cut
/// does, so nothing is deleted on the way. Other apps get the to-dos as plain text, and plain text pasted from
/// elsewhere becomes one to-do per line.
extension WindowModel {
    /// Bureau's own record of what was copied: the to-dos' ids, so a paste can copy every field and Move Here can move
    /// the originals. Only Bureau reads it; other apps take the text.
    static let todoIDsType = NSPasteboard.PasteboardType("com.merimerimeri.bureau.todo-ids")
    /// Marks a cut: the next paste moves the to-dos rather than copying them.
    static let cutType = NSPasteboard.PasteboardType("com.merimerimeri.bureau.todo-cut")

    /// ⌘C on the list: the selected to-dos as text, titles first and their notes and checklist indented below.
    func copyTodos() { writeTodos(cut: false) }

    /// ⌘X: copies, marked so the next paste moves the to-dos instead. They stay where they are until then.
    func cutTodos() {
        guard list != .trash, list != .logbook else { return }
        writeTodos(cut: true)
    }

    private func writeTodos(cut: Bool) {
        let todos = targets.compactMap(library.snapshot.todo)
        guard !todos.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(Self.text(of: todos), forType: .string)
        pb.setString(todos.map(\.id.uuidString).joined(separator: "\n"), forType: Self.todoIDsType)
        if cut { pb.setString("1", forType: Self.cutType) }
    }

    /// ⌘V on the list: copies of to-dos copied in Bureau, with every field, or one to-do per line of other text. They
    /// go below the selection, or where ⌘N would put them.
    func pasteTodos() {
        guard canPasteTodos else { return }
        if draft != nil { commitDraft() }
        let copied = copiedTodos
        if !copied.isEmpty, NSPasteboard.general.availableType(from: [Self.cutType]) != nil {
            moveCopiedTodosHere()
            // Moved once; pasting again copies, as after a spreadsheet's cut and paste.
            let pb = NSPasteboard.general
            let text = pb.string(forType: .string), ids = pb.string(forType: Self.todoIDsType)
            pb.clearContents()
            if let text { pb.setString(text, forType: .string) }
            if let ids { pb.setString(ids, forType: Self.todoIDsType) }
            return
        }
        if !copied.isEmpty, let place = pastePlacement {
            var made: [UUID] = []
            groupUndo(copied.count == 1 ? "Paste To-Do" : "Paste To-Dos") {
                made = Self.animated {
                    let copies = session.duplicate(copied)
                    library.move(copies, to: session.placementForExisting(place.placement), undo: undo)
                    return copies
                }
            }
            expanded = nil
            selection = Set(made)
            return
        }
        let lines = (NSPasteboard.general.string(forType: .string) ?? "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .map(Self.strippingListMarker)
            .filter { !$0.isEmpty }
        guard !lines.isEmpty, let place = pastePlacement else { return }
        let made = Self.animated { session.add(lines, at: place.placement, after: place.after, section: place.section) }
        expanded = nil
        selection = Set(made)
    }

    /// Edit › Move Here (⌥⌘V): the to-dos copied in Bureau move into this list.
    func moveCopiedTodosHere() {
        guard canMoveHere, let place = pastePlacement else { return }
        let ids = copiedTodos
        Self.animated { library.move(ids, to: session.placementForExisting(place.placement), undo: undo) }
        expanded = nil
        selection = Set(ids)
    }

    var canPasteTodos: Bool {
        guard !isSearching, pastePlacement != nil, list != .trash, list != .logbook else { return false }
        let pb = NSPasteboard.general
        return pb.availableType(from: [Self.todoIDsType, .string]) != nil
    }

    var canMoveHere: Bool {
        guard canPasteTodos else { return false }
        return !copiedTodos.isEmpty
    }

    /// The open to-dos copied in Bureau that still exist. Deleted ones (cut, or trashed since) are left out.
    private var copiedTodos: [UUID] {
        guard let text = NSPasteboard.general.string(forType: Self.todoIDsType) else { return [] }
        let s = library.snapshot
        return text.split(whereSeparator: \.isNewline).compactMap { UUID(uuidString: String($0)) }.filter { s.todo($0) != nil }
    }

    /// Below the last selected to-do, in its group, or where ⌘N puts a new to-do.
    private var pastePlacement: (placement: TodoPlacement, after: UUID?, section: ListSection.Kind)? {
        if let last = orderedSelection.last, let t = library.snapshot.todo(last) {
            let p = placement(beside: t)
            return (p.placement, last, p.section)
        }
        guard let d = defaultPlacement else { return nil }
        return (d.placement, nil, d.section)
    }

    /// The text other apps get: each title, then its notes and checklist indented by a tab, as a plain outline.
    static func text(of todos: [Todo]) -> String {
        todos.map { t in
            var lines = [t.title]
            lines += t.notes.split(whereSeparator: \.isNewline).map { "\t" + $0 }
            lines += t.checklist.map { "\t- " + $0.title }
            return lines.joined(separator: "\n")
        }
        .joined(separator: "\n")
    }

    /// "- milk", "* milk", "- [ ] milk" and "1. milk" paste as "milk".
    static func strippingListMarker(_ line: String) -> String {
        var s = Substring(line)
        for marker in ["- [ ] ", "- [x] ", "* [ ] ", "- ", "* ", "• "] where s.hasPrefix(marker) {
            s = s.dropFirst(marker.count)
            break
        }
        if let dot = s.firstIndex(of: "."), dot != s.startIndex, s[..<dot].allSatisfy(\.isNumber),
           s.index(after: dot) < s.endIndex, s[s.index(after: dot)] == " " {
            s = s[s.index(dot, offsetBy: 2)...]
        }
        return s.trimmingCharacters(in: .whitespaces)
    }
}
