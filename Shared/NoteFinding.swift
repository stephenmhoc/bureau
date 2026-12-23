import BureauKit
import SwiftUI

extension MarkedText {
    /// The words with what was searched for picked out, in a note's yellow.
    var attributed: AttributedString {
        pieces.reduce(into: AttributedString()) { out, piece in
            var words = AttributedString(piece.text)
            if piece.isMatch {
                words.foregroundColor = Palette.ink
                words.backgroundColor = Palette.note.opacity(0.28)
            }
            out += words
        }
    }
}

/// How a list of notes is sorted, for its menu and the Mac's View menu. Each list keeps its own.
struct NoteOrderItems: View {
    let library: Library
    let list: ListID

    var body: some View {
        let order = library.notesHere.order(of: list)
        Picker("Sort Notes By", selection: Binding(get: { order.by }, set: { set(NoteOrder(by: $0, groups: order.groups)) })) {
            Text("Date Edited").tag(NoteOrder.Key.edited)
            Text(list == .handwritten ? "Date Written" : "Date Created").tag(NoteOrder.Key.created)
            Text("Title").tag(NoteOrder.Key.title)
            if list == .handwritten { Text("Notebook").tag(NoteOrder.Key.notebook) }
        }
        .pickerStyle(.menu)
        Toggle("Group Notes by Date", isOn: Binding(get: { order.isGrouped }, set: { set(NoteOrder(by: order.by, groups: $0)) }))
            .disabled(order.by == .title || order.by == .notebook)
    }

    private func set(_ order: NoteOrder) { withAnimation { library.notesHere.setOrder(order, of: list) } }
}
