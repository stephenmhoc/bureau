import BureauCore
import BureauKit
import SwiftUI

/// Agents' to-dos waiting at the bottom of Today. They never reorder my list: Add puts one at the end, ✕ dismisses it.
struct SuggestionsTray: View {
    let todos: [Todo]
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                avatars
                Text("\(todos.count) from agents").fontWeight(.semibold)
                Text("won’t reorder your list").foregroundStyle(.secondary)
                Spacer()
                Button("Add All") { model.acceptAllSuggestions() }
                    .buttonStyle(.borderless)
                    .fontWeight(.medium)
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 6)
            .padding(.top, 2)

            ForEach(todos) { t in
                SuggestionCard(todo: t)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quinary))
    }

    private var avatars: some View {
        let names = Array(Set(todos.compactMap(\.agentName))).sorted().prefix(3)
        return HStack(spacing: -5) {
            ForEach(Array(names), id: \.self) { name in
                AgentAvatar(name: name, size: 18)
                    .overlay(Circle().strokeBorder(Color(nsColor: .textBackgroundColor), lineWidth: 1.5))
            }
        }
    }
}

private struct SuggestionCard: View {
    let todo: Todo
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            TodoCheckbox(state: .suggested, tint: todo.agentName.map(AgentStyle.color) ?? .secondary) {
                library.accept(todo.id, undo: undoManager)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(todo.title).font(.system(size: 14)).lineLimit(2)
                TodoMeta(todo: todo, list: .today)
            }
            Spacer(minLength: 8)
            Button {
                library.dismiss(todo.id, undo: undoManager)
            } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Not Now")
            Button("Add") { library.accept(todo.id, undo: undoManager) }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .help("Add to Today")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
        .shadow(color: .black.opacity(0.04), radius: 1, y: 0.5)
    }
}
