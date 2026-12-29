import BureauCore
import BureauKit
import SwiftUI

/// Shows the picker a note asked for.
struct NotePresenter: ViewModifier {
    @Bindable var model: ScreenModel
    @Environment(AppModel.self) private var app
    /// The note whose History opens once the publish sheet is out of the way.
    @State private var review: UUID?

    func body(content: Content) -> some View {
        content.sheet(item: $model.noteRequest, onDismiss: showHistory) { request in
            Group {
                switch request.kind {
                case .move: NoteMovePicker(notes: request.notes, model: model)
                case .link: NoteLinkPicker(note: request.notes[0], model: model)
                case .tags: TagPicker(request: EditorRequest(kind: .tags, todos: request.notes), model: model, inPopover: false)
                case .publish: PublishSheet(note: request.notes[0], library: model.library) { review = request.notes[0]; model.noteRequest = nil }
                }
            }
            .environment(model.library)
        }
        .modifier(NoteSharer(model: model))
    }

    private func showHistory() {
        guard let id = review else { return }
        review = nil
        // Published from its row in the list.
        if model.noteID != id { model.reveal(note: id) }
        guard model.noteID == id else { return }
        model.note?.showHistory(model.library, app.revisionSource)
    }
}

/// Moves notes to an area, a project, or out of both.
private struct NoteMovePicker: View {
    let notes: [UUID]
    let model: ScreenModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlight: Int?

    private struct Destination: Identifiable {
        var title: String
        var symbol: String
        var tint: Color
        var level = 0
        var place: NotePlace
        var id: NotePlace { place }
    }

    private var all: [Destination] {
        let s = model.library.snapshot
        func project(_ p: Project, _ level: Int) -> Destination {
            Destination(title: p.title.isEmpty ? "New Project" : p.title, symbol: "circle", tint: Palette.blue, level: level, place: NotePlace(project: p.id))
        }
        return [Destination(title: "No List", symbol: "note.text", tint: Palette.note, place: NotePlace())]
            + s.folders.map { Destination(title: $0.title.isEmpty ? "New Folder" : $0.title, symbol: "folder", tint: Palette.note, place: NotePlace(area: $0.id)) }
            + s.projects.filter { $0.area == nil && $0.isOpen }.map { project($0, 0) }
            + s.areas.flatMap { a in
                [Destination(title: a.title.isEmpty ? "New Area" : a.title, symbol: areaSymbol(a.title), tint: Palette.metaIcon, place: NotePlace(area: a.id))]
                    + s.projects.filter { $0.area == a.id && $0.isOpen }.map { project($0, 1) }
            }
    }

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let list = q.isEmpty ? all : all.filter { $0.title.localizedStandardContains(q) }
        let places = Set(notes.compactMap(model.library.snapshot.note).map { NotePlace(area: $0.project == nil ? $0.area : nil, project: $0.project) })
        PickerFrame(title: notes.count == 1 ? "Move Note" : "Move Notes", prompt: "Search lists", query: $query, inPopover: false, isLong: true,
                    highlighted: highlight.flatMap { list.indices.contains($0) ? AnyHashable(list[$0].id) : nil }, onKey: { key in
            if key == .enter { if let highlight, list.indices.contains(highlight) { move(list[highlight].place) } } else { highlight = highlight.moved(key, of: list.count) }
        }) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, d in
                PickerRow(title: d.title, symbol: d.symbol, tint: d.tint, isOn: places == [d.place], isHighlighted: i == highlight) { move(d.place) }
                    .padding(.leading, q.isEmpty ? CGFloat(d.level) * 22 : 0)
                    .id(d.id)
            }
            if list.isEmpty { PickerNote(text: "No list matches “\(query)”") }
        }
        .onChange(of: query) { highlight = q.isEmpty ? nil : 0 }
    }

    private func move(_ place: NotePlace) {
        dismiss()
        model.move(notes, to: place)
    }
}

/// Links a note to a to-do, or takes the link away. It stays open for more.
private struct NoteLinkPicker: View {
    let note: UUID
    let model: ScreenModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlight: Int?
    @State private var changes = 0

    private var ref: RecordRef { RecordRef(.note, note) }

    var body: some View {
        let library = model.library, q = query.trimmingCharacters(in: .whitespaces)
        let linked = library.snapshot.linkedTodos(of: ref), on = Set(linked.map(\.id))
        let list = q.isEmpty ? linked + Array((library.list(.today).allTodos + library.list(.inbox).allTodos + library.list(.anytime).allTodos).filter { $0.isOpen && !on.contains($0.id) }.uniqued.prefix(40))
            : Array(library.search(q, limit: 40).filter { $0.state != .suggested })
        PickerFrame(title: "Link to To-Do", prompt: "Search to-dos", query: $query, inPopover: false, isLong: true,
                    highlighted: highlight.flatMap { list.indices.contains($0) ? AnyHashable(list[$0].id) : nil }, done: "Done", onKey: { key in
            if key != .enter { highlight = highlight.moved(key, of: list.count) }
            else if let highlight, list.indices.contains(highlight) { toggle(list[highlight], on) } else { dismiss() }
        }) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                PickerRow(title: t.title.isEmpty ? "New To-Do" : t.title, symbol: t.isDone ? "checkmark.square" : "square",
                          isOn: on.contains(t.id), isHighlighted: i == highlight) { toggle(t, on) }
                    .id(t.id)
            }
            if list.isEmpty { PickerNote(text: q.isEmpty ? "Search for a to-do to link to." : "No to-do matches “\(query)”") }
        }
        .sensoryFeedback(.selection, trigger: changes)
        .onChange(of: query) { highlight = q.isEmpty ? nil : 0 }
    }

    private func toggle(_ t: Todo, _ on: Set<UUID>) {
        withAnimation(EditMotion.chip) {
            if on.contains(t.id) { model.library.unlink(ref, t.ref, undo: model.undo) } else { model.library.link(ref, to: t.ref, undo: model.undo) }
        }
        changes += 1
    }
}

private extension [Todo] {
    /// The first of each: one can be in Today and Anytime.
    var uniqued: [Todo] {
        var seen: Set<UUID> = []
        return filter { seen.insert($0.id).inserted }
    }
}
