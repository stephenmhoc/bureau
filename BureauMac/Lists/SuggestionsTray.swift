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
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                avatars
                // Those from a handwritten page have no agent.
                Text(todos.contains { $0.agentName == nil } ? "\(todos.count) suggested" : "\(todos.count) from agents").fontWeight(.semibold).foregroundStyle(Palette.ink)
                Text("won’t reorder your list").foregroundStyle(Palette.muted)
                Spacer()
                Button { model.acceptAllSuggestions() } label: {
                    Text("Add All").fontWeight(.semibold).foregroundStyle(Palette.textButton).padding(.horizontal, 6)
                }
                .buttonStyle(.plain)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 6)
            .padding(.vertical, 4)

            ForEach(todos) { t in
                SuggestionCard(todo: t)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.tray))
    }

    /// Overlapping 20pt avatars, ringed in the tray's colour.
    private var avatars: some View {
        var names: [String] = []
        for n in todos.compactMap(\.agentName) where !names.contains(n) { names.append(n) }
        names = Array(names.prefix(3))
        return HStack(spacing: -6) {
            ForEach(names, id: \.self) { name in
                AgentAvatar(name: name, size: 20)
                    .padding(2)
                    .background(Circle().fill(Palette.tray))
                    .padding(-2)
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
            TodoCheckbox(state: .suggested, tint: todo.agentName.map(AgentStyle.color) ?? Palette.muted) {
                WindowModel.animated { library.accept(todo.id, undo: undoManager) }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(todo.title).font(.system(size: 14)).foregroundStyle(Palette.ink).lineLimit(2)
                TodoMeta(todo: todo, list: .today, showsContext: true)
            }
            Spacer(minLength: 8)
            Button {
                WindowModel.animated { library.dismiss(todo.id, undo: undoManager) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Not Now")
            .accessibilityLabel("Not Now")
            Button { WindowModel.animated { library.accept(todo.id, undo: undoManager) } } label: {
                Text("Add")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Capsule().fill(Palette.pill))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Add to Today")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.trayRow))
    }
}
