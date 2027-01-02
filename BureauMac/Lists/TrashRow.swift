import BureauCore
import BureauKit
import SwiftUI

/// The Trash's rows. What was deleted along with something is folded into its row, and under it when that's opened.
struct TrashRows: View {
    let items: [TrashItem]
    let model: WindowModel
    let inset: CGFloat
    let trail: CGFloat

    var body: some View {
        ForEach(items) { item in
            row(item, isInside: false)
            if model.openedTrash.contains(item.id) { ForEach(item.inside) { row($0, isInside: true) } }
        }
    }

    private func row(_ item: TrashItem, isInside: Bool) -> some View {
        TrashRow(item: item, isInside: isInside, model: model)
            .listRowInsets(EdgeInsets(top: 0, leading: inset - 8 + (isInside ? 28 : 0), bottom: 0, trailing: trail))
            .listRowSeparator(.hidden)
    }
}

/// One thing in the Trash: what it was, enough of it to know it by, when it was deleted, and its way back.
private struct TrashRow: View {
    let item: TrashItem
    /// It's shown under what it was deleted with, which puts it back too. On its own it's put back from its menu.
    let isInside: Bool
    let model: WindowModel
    @Environment(Library.self) private var library

    private var isOpened: Bool { model.openedTrash.contains(item.id) }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let todo = item.todo { TodoCheckbox(state: todo.state) {}.disabled(true) } else {
                    Image(systemName: item.symbol).font(.system(size: 13)).foregroundStyle(Palette.metaIcon).frame(width: 18, height: 18)
                }
            }
            .padding(.top, 1)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.system(size: 14))
                    .strikethrough(item.todo?.state == .canceled)
                    .foregroundStyle(item.title.isEmpty ? Palette.muted : Palette.ink)
                    .lineLimit(isOpened ? 4 : 1)
                    .frame(minHeight: 20)
                    .accessibilityLabel(item.spokenName(isInside: isInside))
                if !item.lines.isEmpty {
                    Text(item.lines.joined(separator: isOpened ? "\n" : " ")).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(isOpened ? nil : isInside ? 1 : 2)
                }
                if !isInside || item.insideText != nil { meta }
            }
            Spacer(minLength: 8)
            if !isInside {
                Button("Put Back") { model.putBack([item.id]) }
                    .controlSize(.small)
                    .accessibilityLabel("Put Back \(item.name)")
            }
        }
        .padding(.vertical, isInside ? 3 : 7)
        .padding(.horizontal, 8)
        .modifier(RowHighlight(selected: model.selection.contains(item.id)))
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }

    private var meta: some View {
        HStack(spacing: 10) {
            if !isInside {
                Text(item.kindAndPlace).layoutPriority(-1)
                Text(item.deletedText(in: library))
            }
            if let inside = item.insideText, isInside { Text("With \(inside)") } else if let inside = item.insideText {
                Button { model.toggleTrash(item.id) } label: {
                    HStack(spacing: 4) {
                        Text("With \(inside)")
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(isOpened ? 90 : 0)).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isOpened ? "Hide what was deleted with it" : "Show what was deleted with it")
                .accessibilityValue(isOpened ? "Expanded" : "Collapsed")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Palette.muted)
        .lineLimit(1)
    }
}
