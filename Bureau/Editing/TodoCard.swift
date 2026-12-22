import BureauCore
import BureauKit
import SwiftUI

/// A to-do opened where it sits in the list: title, notes, and what else can be set along the bottom.
struct TodoCard: View {
    let todo: Todo
    let model: ScreenModel
    @Environment(Library.self) private var library
    @State private var title = ""
    @State private var notes = ""

    var body: some View {
        CardFrame {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                TodoCheckbox(state: todo.state, size: 23) { model.toggleDone(todo.id) }
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
                TextField("New To-Do", text: $title, axis: .vertical).fontWeight(.semibold)
            }
            TextField("Notes", text: $notes, axis: .vertical).padding(.leading, 37)
            HStack {
                Spacer()
                ForEach([(EditorRequest.Kind.when, "calendar"), (.tags, "tag"), (.deadline, "flag"), (.move, "arrow.right")], id: \.0) { kind, symbol in
                    Button { model.edit(kind, [todo.id]) } label: { Image(systemName: symbol).frame(width: 44, height: 36) }
                }
            }
            .buttonStyle(.borderless)
        }
        .onAppear { (title, notes) = (todo.title, todo.notes) }
        .onDisappear(perform: save)
    }

    private func save() {
        var f: Fields = [:]
        if title != todo.title { f["title"] = .string(title) }
        if notes != todo.notes { f["notes"] = .string(notes) }
        if !f.isEmpty { library.set(todo.ref, f, undo: model.undo, action: "Edit To-Do") }
    }
}

/// A new to-do being typed, where it will go.
struct DraftCard: View {
    static let scrollID = "draft"
    let model: ScreenModel
    @FocusState private var focused: Bool

    var body: some View {
        CardFrame {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                TodoCheckbox(state: .open, size: 23) {}.disabled(true)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
                TextField("New To-Do", text: Binding(get: { model.draft?.title ?? "" }, set: { t in model.updateDraft { $0.title = t } }))
                    .focused($focused)
                    .onSubmit { model.close() }
            }
        }
        .onAppear { focused = true }
    }
}

/// The raised card behind an open or new to-do.
struct CardFrame<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.card)
                    .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
            }
    }
}
