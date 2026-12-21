import BureauKit
import SwiftUI

/// The glass bar that floats at the bottom of a list while to-dos are selected: When, Move, Tags and Deadline, which
/// Things keeps in a permanent toolbar there. It goes when nothing is selected or a card is open, since the card has
/// its own buttons. Each button opens the same popover, on the same row, as its menu command.
struct SelectionBar: View {
    let model: WindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How much room the end of a list leaves, so its last rows can scroll clear of the bar.
    static let clearance: CGFloat = 76

    private var isShown: Bool { model.showsSelectionBar }

    var body: some View {
        GeometryReader { geo in
            // Centred on the list's column, not the whole pane.
            bar.padding(.leading, TodoListView.leading - 8)
                .padding(.trailing, TodoListView.trailing(width: geo.size.width))
                .frame(width: geo.size.width)
        }
        .frame(height: 56)
    }

    private var bar: some View {
        ZStack {
            if isShown {
                HStack(spacing: 2) {
                    button("When", "calendar", "When (⌘S)", .when)
                    button("Move", "arrow.right", "Move (⇧⌘M)", .move)
                    button("Tags", "tag", "Tags (⇧⌘T)", .tags)
                    button("Deadline", "flag", "Deadline (⇧⌘D)", .deadline)
                }
                .padding(.horizontal, 4)
                .frame(height: 40)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 16)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Selected to-dos")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.popover(reduce: reduceMotion), value: isShown)
    }

    private func button(_ title: String, _ symbol: String, _ help: String, _ kind: EditorPopover.Kind) -> some View {
        Button { model.show(kind) } label: { Label(title, systemImage: symbol) }
            .buttonStyle(SelectionBarButton())
            .focusable(false)   // the list keeps the keyboard
            .help(help)
    }
}

private struct SelectionBarButton: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.titleAndIcon)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Capsule().fill(Palette.pill).opacity(configuration.isPressed ? 1 : hovering ? 0.7 : 0))
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}
