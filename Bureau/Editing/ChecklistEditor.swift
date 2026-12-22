import BureauKit
import SwiftUI

/// A card's checklist: small circles, Return adds the next item, Backspace in an empty one removes it, and the handles
/// that show while it's being edited move items.
struct ChecklistEditor: View {
    let card: any CardEditing
    var accessory: UIView?
    @State private var drag: ItemDrag?
    @State private var heights: [UUID: CGFloat] = [:]

    private struct ItemDrag: Equatable {
        var id: UUID
        var offset: CGFloat = 0
        /// How far its new place in the list has already moved it.
        var moved: CGFloat = 0
    }

    var body: some View {
        // Read here, not in the rows' closure, which doesn't run again when only the cursor moves.
        let items = card.checklist, focus = card.focus
        let isEditing = if case .item = focus { true } else { drag != nil }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                row(item, isFocused: focus == .item(item.id), movesOn: focus != nil, hasHandle: isEditing && items.count > 1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[item.id] = $0 }
                    .offset(y: drag?.id == item.id ? drag!.offset - drag!.moved : 0)
                    .zIndex(drag?.id == item.id ? 1 : 0)
                    .transition(EditMotion.arrival)
            }
        }
        .sensoryFeedback(.selection, trigger: drag.map { d in card.checklist.firstIndex { $0.id == d.id } })
        .sensoryFeedback(.impact(weight: .light), trigger: card.checklist.count(where: \.done))
    }

    private func row(_ item: ChecklistItem, isFocused: Bool, movesOn: Bool, hasHandle: Bool) -> some View {
        let lifted = drag?.id == item.id
        return HStack(alignment: .top, spacing: 12) {
            Button { card.toggleItem(item.id) } label: { ItemCircle(done: item.done) }
                .buttonStyle(.plain)
                .accessibilityLabel(item.done ? "Completed" : "Complete")
                .accessibilityValue(item.title)
            TextBox(text: Binding(get: { item.title }, set: { new in
                        if let i = card.checklist.firstIndex(where: { $0.id == item.id }) { card.checklist[i].title = new }
                    }),
                    placeholder: "New Item", label: "Checklist Item", style: .item(done: item.done),
                    isFocused: isFocused, movesOn: movesOn, focusChanged: { card.fieldFocused(.item(item.id), $0) },
                    accessory: accessory,
                    onReturn: { card.returnPressed(in: item.id) },
                    onDeleteEmpty: { card.deletePressed(inEmpty: item.id) },
                    onPasteLines: { card.paste($0, into: item.id) },
                    keys: [.escape, .up, .down], onKey: { key(key: $0, item.id) })
            if hasHandle {
                Image(systemName: "line.3.horizontal")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.metaIcon)
                    .frame(width: 32, height: 22)
                    .contentShape(Rectangle().inset(by: -8))
                    .gesture(reorder(item.id))
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 8)
        .background {
            if lifted {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.trayRow)
                    .shadow(color: .black.opacity(0.18), radius: 9, y: 4)
                    .padding(.horizontal, -8)
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(Palette.separator).frame(height: 0.5).opacity(lifted ? 0 : 1) }
        .scaleEffect(lifted ? 1.02 : 1)
        .contextMenu {
            Button("Delete", systemImage: "trash", role: .destructive) { card.deleteItem(item.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Move Up") { step(item.id, -1) }
        .accessibilityAction(named: "Move Down") { step(item.id, 1) }
        .accessibilityAction(named: "Delete") { card.deleteItem(item.id) }
    }

    private func key(key: EditKey, _ id: UUID) {
        guard let i = card.checklist.firstIndex(where: { $0.id == id }) else { return }
        switch key {
        case .up: card.focus = i > 0 ? .item(card.checklist[i - 1].id) : .notes
        case .down: if i + 1 < card.checklist.count { card.focus = .item(card.checklist[i + 1].id) }
        default: card.focus = nil
        }
    }

    private func step(_ id: UUID, _ by: Int) {
        guard let i = card.checklist.firstIndex(where: { $0.id == id }) else { return }
        card.moveItem(id, to: i + by)
        card.settled()
    }

    /// The item follows the finger while the others make room.
    private func reorder(_ id: UUID) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { g in
                guard let now = card.checklist.firstIndex(where: { $0.id == id }) else { return }
                if drag == nil { withAnimation(EditMotion.check) { drag = ItemDrag(id: id) } }
                drag?.offset = g.translation.height
                guard let d = drag else { return }
                let gap = d.offset - d.moved, by = gap > 0 ? 1 : -1
                guard card.checklist.indices.contains(now + by) else { return }
                let next = heights[card.checklist[now + by].id] ?? 38
                guard abs(gap) > next * 0.6 else { return }
                card.moveItem(id, to: now + by)
                // The row's own place moves by its neighbour's height, so it stays under the finger.
                withAnimation(EditMotion.rows) { drag?.moved += CGFloat(by) * next }
            }
            .onEnded { _ in
                withAnimation(EditMotion.rows) { drag = nil }
                card.settled()
            }
    }
}

/// An item's circle, filled when it's done.
private struct ItemCircle: View {
    let done: Bool

    var body: some View {
        ZStack {
            Circle().strokeBorder(Palette.blue, lineWidth: 1.7)
            Circle().fill(Palette.blue).scaleEffect(done ? 1 : 0.2).opacity(done ? 1 : 0)
        }
        .frame(width: 16, height: 16)
        .keyframeAnimator(initialValue: 1.0, trigger: done) { view, scale in view.scaleEffect(scale) } keyframes: { _ in
            let pop = done && !UIAccessibility.isReduceMotionEnabled
            CubicKeyframe(pop ? 1.25 : 1, duration: 0.09)
            SpringKeyframe(1, duration: 0.25, spring: .snappy)
        }
        .frame(height: 22)
        .contentShape(Rectangle().inset(by: -11))
        .animation(EditMotion.check, value: done)
    }
}
