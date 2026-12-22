import BureauKit
import SwiftUI

/// A card's checklist: small circles, Return adds the next item, Backspace in an empty one removes it, and the handles
/// that show while it's being edited move items.
struct ChecklistEditor: View {
    let card: any CardEditing
    var accessory: UIView?
    @State private var drag: ItemDrag?
    /// Goes back to false even when the system takes the drag away, which has no other notice.
    @GestureState private var isDragging = false
    @State private var heights: [UUID: CGFloat] = [:]
    /// The text's first line, which the circle and handle sit level with.
    @ScaledMetric(relativeTo: .callout) private var line: CGFloat = 22

    /// An item being moved. The rows keep their places in the layout until it has landed and only their offsets change,
    /// so nothing pulls the item away from the finger when it passes another.
    private struct ItemDrag: Equatable {
        var id: UUID
        /// The rows as they were laid out when it was picked up.
        var order: [UUID]
        var from: Int
        var to: Int
        var offset: CGFloat = 0
        var isLifted = true
        /// Tells a drag that has landed from one that began while it was landing.
        var token = UUID()
    }

    /// The items in the order they're laid out in: for a moment after a drop, not yet the new one.
    private var laidOut: [ChecklistItem] {
        let items = card.checklist
        guard let drag, drag.order.count == items.count else { return items }
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let kept = drag.order.compactMap { byID[$0] }
        return kept.count == items.count ? kept : items
    }

    private func height(_ id: UUID) -> CGFloat { heights[id] ?? 38 }

    /// How far a row is from its place in the layout.
    private func offset(_ id: UUID) -> CGFloat {
        guard let drag, let i = drag.order.firstIndex(of: id), laidOut.map(\.id) == drag.order else { return 0 }
        if id == drag.id { return drag.offset }
        if i > drag.from, i <= drag.to { return -height(drag.id) }
        if i < drag.from, i >= drag.to { return height(drag.id) }
        return 0
    }

    var body: some View {
        // Read here, not in the rows' closure, which doesn't run again when only the cursor moves.
        let items = laidOut, focus = card.focus
        let isEditing = if case .item = focus { true } else { drag != nil }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                row(item, isFocused: focus == .item(item.id), movesOn: focus != nil, hasHandle: isEditing && items.count > 1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[item.id] = $0 }
                    .offset(y: offset(item.id))
                    .zIndex(drag?.id == item.id ? 1 : 0)
                    .transition(EditMotion.arrival)
            }
        }
        .onChange(of: isDragging) { _, on in if !on, drag?.isLifted == true { drop() } }
        .sensoryFeedback(.selection, trigger: drag?.to)
        .sensoryFeedback(.impact(weight: .light), trigger: card.checklist.count(where: \.done))
    }

    private func row(_ item: ChecklistItem, isFocused: Bool, movesOn: Bool, hasHandle: Bool) -> some View {
        let lifted = drag?.id == item.id && drag?.isLifted == true
        return HStack(alignment: .top, spacing: 12) {
            Button { card.toggleItem(item.id) } label: { ItemCircle(done: item.done, line: line) }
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
                    .frame(width: 32, height: line)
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

    /// The item follows the finger while the others make room, then settles into the gap.
    private func reorder(_ id: UUID) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($isDragging) { _, on, _ in on = true }
            .onChanged { g in
                if drag?.id != id || drag?.isLifted != true {
                    let order = card.checklist.map(\.id)
                    guard let from = order.firstIndex(of: id) else { return }
                    withAnimation(EditMotion.check) { drag = ItemDrag(id: id, order: order, from: from, to: from) }
                }
                drag?.offset = g.translation.height
                guard let d = drag else { return }
                let to = place(d).to
                if to != d.to { withAnimation(EditMotion.rows) { drag?.to = to } }
            }
            .onEnded { _ in if drag?.id == id { drop() } }
    }

    private func drop() {
        guard let d = drag, d.isLifted else { return }
        card.moveItem(d.id, to: d.to)
        card.settled()
        withAnimation(EditMotion.rows) {
            drag?.isLifted = false
            drag?.offset = place(d).offset
        } completion: {
            // The layout takes the new order as the offsets go, which looks the same.
            if drag?.token == d.token { drag = nil }
        }
    }

    /// Where an item would land: past every row it covers more than half of. And how far that is from where it was.
    private func place(_ d: ItemDrag) -> (to: Int, offset: CGFloat) {
        let by = d.offset > 0 ? 1 : -1
        var to = d.from, sum: CGFloat = 0
        while d.order.indices.contains(to + by), abs(d.offset) > sum + height(d.order[to + by]) / 2 {
            to += by
            sum += height(d.order[to])
        }
        return (to, sum * CGFloat(by))
    }
}

/// An item's circle, filled when it's done.
private struct ItemCircle: View {
    let done: Bool
    let line: CGFloat
    @ScaledMetric(relativeTo: .callout) private var size: CGFloat = 16

    var body: some View {
        ZStack {
            Circle().strokeBorder(Palette.blue, lineWidth: 1.7)
            Circle().fill(Palette.blue).scaleEffect(done ? 1 : 0.2).opacity(done ? 1 : 0)
        }
        .frame(width: size, height: size)
        .keyframeAnimator(initialValue: 1.0, trigger: done) { view, scale in view.scaleEffect(scale) } keyframes: { _ in
            let pop = done && !UIAccessibility.isReduceMotionEnabled
            CubicKeyframe(pop ? 1.25 : 1, duration: 0.09)
            SpringKeyframe(1, duration: 0.25, spring: .snappy)
        }
        .frame(height: line)
        // 45pt wide, and as tall as the row.
        .contentShape(Rectangle().scale(x: 2.8, y: 1.75))
        .animation(EditMotion.check, value: done)
    }
}
