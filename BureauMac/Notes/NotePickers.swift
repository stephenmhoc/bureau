import BureauCore
import BureauKit
import SwiftUI

/// Moves notes to an area or project, or out of either. Type to filter.
struct NotePlacePicker: View {
    let ids: [UUID]
    let library: Library
    let undo: UndoManager?
    let done: () -> Void
    @State private var query = ""
    @State private var highlighted: Int?
    @FocusState private var focused: Bool

    struct Destination: Identifiable {
        var id: String { "\(place)" }
        var title: String
        var symbol: String
        var indent: CGFloat
        var place: NotePlace
    }

    static func destinations(_ s: LibrarySnapshot) -> [Destination] {
        func project(_ p: Project, _ indent: CGFloat) -> Destination {
            Destination(title: p.title.isEmpty ? "New Project" : p.title, symbol: "circle", indent: indent, place: NotePlace(project: p.id))
        }
        var out = [Destination(title: "No List", symbol: "note.text", indent: 0, place: NotePlace())]
        out += s.folders.map { Destination(title: $0.title.isEmpty ? "New Folder" : $0.title, symbol: "folder", indent: 0, place: NotePlace(area: $0.id)) }
        out += s.projects.filter { $0.area == nil && $0.isOpen }.map { project($0, 0) }
        for a in s.areas {
            out.append(Destination(title: a.title.isEmpty ? "New Area" : a.title, symbol: areaSymbol(a.title), indent: 0, place: NotePlace(area: a.id)))
            out += s.projects.filter { $0.area == a.id && $0.isOpen }.map { project($0, 16) }
        }
        return out
    }

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let list = Self.destinations(library.snapshot).filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) }
        FilteredPicker(prompt: "Move to…", nothing: "No list matches “\(query)”", query: $query, highlighted: $highlighted, focused: $focused, count: list.count) { i in
            library.moveNotes(ids, to: list[i].place, undo: undo)
            done()
        } row: { i, highlighted, choose in
            PickerRow(title: list[i].title, symbol: list[i].symbol, highlighted: highlighted, action: choose).padding(.leading, q.isEmpty ? list[i].indent : 0)
        }
    }
}

/// Links a to-do to a note, or a note to a to-do: the ones that match what's typed, or a new one by that name.
struct LinkPicker: View {
    let from: RecordRef
    let to: RecordType
    let library: Library
    let undo: UndoManager?
    let done: () -> Void
    @State private var query = ""
    @State private var highlighted: Int?
    @FocusState private var focused: Bool

    private struct Choice { var title: String, symbol: String, detail: String?, ref: RecordRef? }

    private var choices: [Choice] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines), s = library.snapshot
        var out: [Choice]
        if to == .note {
            let linked = Set(s.linkedNotes(of: from).map(\.id))
            let notes = q.isEmpty ? s.notes(in: .notes) : library.searchNotes(q, limit: 30).filter { $0.kind == .note || $0.kind == .handwritten }
            out = notes.filter { !linked.contains($0.id) }.prefix(12).map { Choice(title: $0.displayTitle, symbol: "note.text", detail: s.place(of: $0)?.name, ref: $0.ref) }
        } else {
            let linked = Set(s.linkedTodos(of: from).map(\.id))
            let todos = q.isEmpty ? library.list(.today).allTodos : library.search(q, limit: 30)
            out = todos.filter { !linked.contains($0.id) && ($0.isOpen || $0.isDone) }.prefix(12).map { t in
                Choice(title: t.title.isEmpty ? "New To-Do" : t.title, symbol: t.isDone ? "checkmark.square" : "square",
                       detail: s.project(s.projectID(of: t))?.title ?? s.area(t.area)?.title, ref: t.ref)
            }
        }
        if !q.isEmpty { out.append(Choice(title: "New \(to == .note ? "Note" : "To-Do") “\(q)”", symbol: "plus", detail: nil, ref: nil)) }
        return out
    }

    var body: some View {
        let list = choices
        FilteredPicker(prompt: to == .note ? "Link to a note…" : "Link a to-do…", nothing: to == .note ? "Type to find or make a note." : "Type to find or make a to-do.",
                       query: $query, highlighted: $highlighted, focused: $focused, count: list.count) { i in
            take(list[i])
        } row: { i, highlighted, choose in
            PickerRow(title: list[i].title, symbol: list[i].symbol, detail: list[i].detail, highlighted: highlighted, action: choose).lineLimit(1)
        }
    }

    private func take(_ choice: Choice) {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Link"); done() }
        let s = library.snapshot
        // A new one goes in the same list as what it's linked from.
        let made: RecordRef? = if let ref = choice.ref { ref } else if to == .note {
            library.addNote(name, in: s.todo(from.id).map { t in
                s.projectID(of: t).map { NotePlace(project: $0) } ?? NotePlace(area: t.area)
            } ?? NotePlace(), undo: undo).map { RecordRef(.note, $0) }
        } else {
            library.addTodo(name, at: s.note(from.id).flatMap { n in n.project.map { .project($0) } ?? n.area.map { .area($0) } } ?? .inbox, undo: undo).map { RecordRef(.todo, $0) }
        }
        guard let made else { return }
        if to == .note { library.link(from, to: made, undo: undo) } else { library.link(made, to: from, undo: undo) }
    }
}

/// A field that filters rows below it, by keyboard or pointer, as the to-do pickers work.
private struct FilteredPicker<Row: View>: View {
    let prompt: String
    let nothing: String
    @Binding var query: String
    @Binding var highlighted: Int?
    var focused: FocusState<Bool>.Binding
    let count: Int
    let choose: (Int) -> Void
    @ViewBuilder let row: (Int, Bool, @escaping () -> Void) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(prompt, text: $query)
                .textFieldStyle(.roundedBorder)
                .focused(focused)
                .modifier(PickerKeys(highlighted: $highlighted, count: count))
                .onSubmit { if let i = highlighted, i < count { choose(i) } }
                .onChange(of: query) { _, q in highlighted = q.trimmingCharacters(in: .whitespaces).isEmpty ? nil : 0 }
            if count == 0 { Text(nothing).foregroundStyle(.secondary).padding(8) }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(0..<count, id: \.self) { i in row(i, i == highlighted) { choose(i) }.id(i) }
                    }
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: highlighted) { _, i in if let i { proxy.scrollTo(i) } }
            }
        }
        .padding(10)
        .frame(width: 290)
        .onAppear { focused.wrappedValue = true }
    }
}
