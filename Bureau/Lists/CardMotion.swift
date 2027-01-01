import BureauKit
import SwiftUI

/// The raised card behind an open to-do (.card). It's always there behind a row, invisible, so opening one lifts and
/// grows it rather than swapping it in.
struct CardSurface: View {
    let isRaised: Bool
    /// Passing over other rows, which mustn't show through it.
    var isMoving = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isRaised ? 18 : 12, style: .continuous)
        shape
            .fill(Palette.trayRow)
            .overlay { shape.strokeBorder(Palette.rim, lineWidth: 0.5) }
            .shadow(color: .black.opacity(isRaised ? 0.16 : 0), radius: isRaised ? 15 : 2, y: isRaised ? 10 : 1)
            .opacity(isRaised || isMoving ? 1 : 0)
    }
}

/// A to-do in the list: its row, or its open card. The checkbox and title sit in the same place in both, so as the
/// card grows they only settle a little lower while the rest is uncovered beneath them.
struct TodoItem: View {
    let todo: Todo
    let model: ScreenModel
    /// This row, as opposed to the same to-do's in the section or list it's moving to.
    @State private var place = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isOpen = model.openTodo == todo.id, isMoving = model.moving.contains(todo.id)
        ZStack(alignment: .top) {
            // One takes over from the other in a single frame, at the same spot, and then moves: crossfading them showed
            // the title twice.
            if isOpen {
                TodoCard(todo: todo, model: model).transition(settling(from: -6))
            } else {
                TodoRow(todo: todo, model: model).transition(settling(from: 6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: isOpen ? 18 : 12, style: .continuous))
        .background { CardSurface(isRaised: isOpen, isMoving: isMoving) }
        .modifier(SwipeRow(isEnabled: !model.isSelecting && !model.isEditing && model.session.list != .trash,
                           when: { model.edit(.when, [todo.id]) }, select: { model.select(todo.id) }))
        .padding(.horizontal, isOpen ? -6 : 0)
        .padding(.vertical, isOpen ? 8 : 0)
        .opacity(model.lifted.contains(todo.id) ? 0.3 : 1)
        .offset(y: parting)
        .animation(Motion.release(reduce: reduceMotion), value: parting)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.setFrame($0, of: todo.id, from: place) }
        .onDisappear { model.removeFrame(of: todo.id, from: place) }
        .zIndex(isOpen || isMoving ? 1 : 0)
    }

    private func settling(from y: CGFloat) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .modifier(active: Settle(y: y), identity: Settle(y: 0)), removal: .identity)
    }

    /// Rows either side of where something will land make room for the line.
    private var parting: CGFloat {
        guard let i = model.insertion else { return 0 }
        return i.above == todo.id ? -5 : i.below == todo.id ? 5 : 0
    }
}

/// The contents starting where the other's were, 6pt higher or lower.
private struct Settle: ViewModifier, Animatable {
    var y: CGFloat
    var animatableData: CGFloat {
        get { y }
        set { y = newValue }
    }

    func body(content: Content) -> some View { content.offset(y: y) }
}

/// The new to-do's card. The add button turns into it, from wherever that was tapped or let go. It runs its own
/// progress rather than a transition's, which the lazy stack can skip.
struct DraftItem: View {
    let model: ScreenModel
    /// Where the button was when this appeared.
    @State private var button: CGRect = .zero
    @State private var progress: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        DraftCard(model: model)
            .modifier(Unfold(progress: progress, button: button))
            .padding(.horizontal, -6)
            .padding(.vertical, 8)
            .zIndex(2)
            .onAppear {
                button = reduceMotion ? .zero : model.addButtonFrame
                // The next one may come from the keyboard.
                model.addButtonFrame = .zero
                withAnimation(Motion.card(reduce: reduceMotion)) { progress = 1 }
            }
            .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.12))))
            .id(DraftCard.scrollID)
    }
}

/// Draws the card somewhere between the round blue button and itself. The shape is interpolated, not scaled, so its
/// corners stay round all the way.
private struct Unfold: ViewModifier, Animatable {
    var progress: Double
    let button: CGRect
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        // It rises ahead of its growing, to stay in front of the keyboard coming up behind it.
        let p = progress, up = p < 1 ? 1 - pow(1 - p, 3) : p
        content
            .opacity(button == .zero ? p : min(1, max(0, p * 2 - 0.7)))
            // The words ride on the card.
            .visualEffect { [button] words, geo in
                let f = geo.frame(in: .global), l = button == .zero ? 0 : 1 - p
                return words.offset(x: (button.minX - f.minX) * l, y: (button.midY - f.midY) * (button == .zero ? 0 : 1 - up))
            }
            .background {
                if p == 1 || button == .zero {
                    CardSurface(isRaised: true).opacity(min(1, p))
                } else {
                    GeometryReader { geo in
                        let f = geo.frame(in: .global), l = 1 - p
                        let width = f.width * p + button.width * l, height = f.height * p + button.height * l
                        let shape = RoundedRectangle(cornerRadius: min(18 * p + 31 * l, height / 2), style: .continuous)
                        shape.fill(Palette.trayRow)
                            .overlay { shape.fill(Palette.blue).opacity(min(1, max(0, l * 1.7 - 0.4))) }
                            .overlay { Glyph("plus", size: 30).foregroundStyle(.white).opacity(max(0, 1 - p * 4)).rotationEffect(.degrees(p * 90)) }
                            .overlay { shape.strokeBorder(Palette.rim, lineWidth: 0.5).opacity(min(1, max(0, p))) }
                            .shadow(color: .black.opacity(0.16), radius: 15, y: 10)
                            .frame(width: max(1, width), height: max(1, height))
                            .position(x: (f.midX * p + button.midX * l) - f.minX, y: (f.midY * up + button.midY * (1 - up)) - f.minY)
                    }
                }
            }
    }
}
