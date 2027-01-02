import BureauCore
import BureauKit
import SwiftUI

/// One thing in the Trash: what it was, enough of it to know it by, when it was deleted, and its way back. Tapping it shows more
/// of it, and what was deleted with it.
struct TrashRow: View {
    let item: TrashItem
    let model: ScreenModel
    @State private var isOpen = false
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var textSize

    /// The most of what's inside that an open row lists.
    private static let most = 12

    var body: some View {
        let isBig = textSize.isAccessibilitySize
        let layout = isBig ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            HStack(alignment: .top, spacing: 14) {
                TrashMark(item: item, size: 23)
                words(isBig: isBig)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(item.canOpen ? .isButton : [])
            .accessibilityAction(.default, toggle)
            .accessibilityValue(!item.canOpen ? "" : isOpen ? "Expanded" : "Collapsed")
            Button("Put Back") { ScreenModel.animated { library.putBack([item.id], undo: model.undo) } }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                .accessibilityLabel("Put Back \(item.name)")
        }
        .padding(10)
    }

    private func words(isBig: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.name)
                .strikethrough(item.todo?.state == .canceled)
                .foregroundStyle(item.title.isEmpty ? Palette.muted : Palette.ink)
                .lineLimit(isOpen || isBig ? 6 : 2)
                .accessibilityLabel(item.spokenName(isInside: false))
            if !item.lines.isEmpty {
                Text(item.lines.joined(separator: isOpen ? "\n" : " ")).type(15).foregroundStyle(Palette.muted).lineLimit(isOpen ? nil : 2)
            }
            FlowLayout(spacing: 12, lineSpacing: 2, minLineHeight: 19) {
                Text(item.kindAndPlace)
                Text(item.deletedText(in: library))
                if let inside = item.insideText {
                    HStack(spacing: 4) {
                        Text("With \(inside)")
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
                    }
                }
            }
            .type(14)
            .foregroundStyle(Palette.muted)
            .lineLimit(isBig ? 3 : 1)
            if isOpen, !item.inside.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(item.inside.prefix(Self.most)) { inner in
                        HStack(alignment: .top, spacing: 8) {
                            TrashMark(item: inner, size: 15)
                            Text(inner.name).foregroundStyle(Palette.ink).lineLimit(1).accessibilityLabel(inner.spokenName(isInside: true))
                        }
                    }
                    if item.inside.count > Self.most { Text("And \(item.inside.count - Self.most) more").foregroundStyle(Palette.muted) }
                }
                .type(15)
                .padding(.top, 6)
                .transition(.opacity)
            }
        }
    }

    private func toggle() { if item.canOpen { ScreenModel.animated { isOpen.toggle() } } }
}

/// The checkbox a to-do had, or the icon of anything else.
private struct TrashMark: View {
    let item: TrashItem
    let size: CGFloat

    var body: some View {
        Group {
            if let todo = item.todo { TodoCheckbox(state: todo.state, size: size) {}.disabled(true) } else {
                Glyph(item.symbol, size: size * 0.9).foregroundStyle(Palette.metaIcon).frame(width: size)
            }
        }
        .accessibilityHidden(true)
    }
}
