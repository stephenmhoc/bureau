import BureauKit
import SwiftUI

/// Agents' to-dos waiting at the end of Today. They never reorder my list: Add puts one at the end, ✕ dismisses it.
struct SuggestionsTray: View {
    let todos: [Todo]
    let model: ScreenModel
    @Environment(Library.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(todos.count) from agents").fontWeight(.semibold)
                Spacer()
                Button("Add All") { ScreenModel.animated { for t in todos { library.accept(t.id, undo: model.undo) } } }.fontWeight(.semibold)
            }
            .font(.subheadline)
            .padding(.horizontal, 8).padding(.vertical, 6)
            ForEach(todos) { t in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t.title).foregroundStyle(Palette.ink)
                        TodoMeta(todo: t, list: .today)
                    }
                    Spacer(minLength: 0)
                    Button { ScreenModel.animated { library.dismiss(t.id, undo: model.undo) } } label: {
                        Image(systemName: "xmark").foregroundStyle(Palette.muted).frame(width: 40, height: 44)
                    }
                    .accessibilityLabel("Not Now")
                    Button { ScreenModel.animated { library.accept(t.id, undo: model.undo) } } label: {
                        Text("Add").fontWeight(.semibold).foregroundStyle(Palette.ink).padding(.horizontal, 14).frame(height: 34)
                            .background(Capsule().fill(Palette.pill))
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.trayRow))
            }
        }
        .buttonStyle(.borderless)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Palette.tray))
        .padding(.top, 20)
    }
}
