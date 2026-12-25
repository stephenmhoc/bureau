import BureauKit
import SwiftUI

/// Where the cursor is in a card.
enum CardField: Hashable {
    case title, notes, item(UUID)
    /// What I'm answering an agent.
    case reply
}

/// What an open to-do and a new one have in common: a checklist, and a cursor that commands can move.
protocol CardEditing: AnyObject {
    var checklist: [ChecklistItem] { get set }
    var focus: CardField? { get set }
    /// Where the cursor was when a picker took the keyboard, to put it back afterwards.
    var focusAfterPicker: CardField? { get set }
    /// An item was checked, moved, added or removed, or a field was left: a good moment to save.
    func settled()
}

extension CardEditing {
    /// A field took or lost the keyboard.
    func fieldFocused(_ field: CardField, _ on: Bool) {
        if on {
            if focus != field { focus = field }
        } else {
            if focus == field { focus = nil }
            dropBlankItems()
            settled()
        }
    }

    func addItem() {
        if let blank = checklist.last, blank.isBlank { focus = .item(blank.id); return }
        let new = ChecklistItem(title: "")
        // The cursor moves in the same update as the row arrives, or the row can miss it.
        withAnimation(EditMotion.rows) {
            checklist.append(new)
            focus = .item(new.id)
        }
    }

    /// Return: a new item below, or the end of the checklist when this one is still empty.
    func returnPressed(in id: UUID) {
        guard let i = index(id) else { return }
        if checklist[i].isBlank {
            remove(id, focus: nil)
        } else {
            let new = ChecklistItem(title: "")
            withAnimation(EditMotion.rows) {
                checklist.insert(new, at: i + 1)
                focus = .item(new.id)
            }
        }
        settled()
    }

    /// Backspace in an empty item removes it and goes back to the end of the one above.
    func deletePressed(inEmpty id: UUID) {
        guard let i = index(id) else { return }
        remove(id, focus: i > 0 ? .item(checklist[i - 1].id) : .notes)
        settled()
    }

    /// Several pasted lines become several items.
    func paste(_ lines: [String], into id: UUID) {
        guard let i = index(id), !lines.isEmpty else { return }
        var new = lines.map { ChecklistItem(title: $0) }
        withAnimation(EditMotion.rows) {
            if checklist[i].isBlank { checklist[i].title = new.removeFirst().title }
            checklist.insert(contentsOf: new, at: i + 1)
            focus = .item(new.last?.id ?? id)
        }
        settled()
    }

    func toggleItem(_ id: UUID) {
        guard let i = index(id) else { return }
        withAnimation(EditMotion.check) { checklist[i].done.toggle() }
        settled()
    }

    func deleteItem(_ id: UUID) {
        remove(id, focus: focus == .item(id) ? nil : focus)
        settled()
    }

    /// Moves an item to `place` among the others. The caller settles once the drag ends.
    func moveItem(_ id: UUID, to place: Int) {
        guard let i = index(id) else { return }
        let to = min(max(place, 0), checklist.count - 1)
        guard to != i else { return }
        withAnimation(EditMotion.rows) { checklist.insert(checklist.remove(at: i), at: to) }
    }

    /// By id: moving the cursor away can already have taken an empty item with it.
    private func remove(_ id: UUID, focus next: CardField?) {
        withAnimation(EditMotion.rows) {
            focus = next
            checklist.removeAll { $0.id == id }
        }
    }

    private func index(_ id: UUID) -> Int? { checklist.firstIndex { $0.id == id } }

    /// Items left empty go, except the one being typed in, or that will be once a picker closes.
    private func dropBlankItems() {
        func goes(_ i: ChecklistItem) -> Bool { i.isBlank && focus != .item(i.id) && focusAfterPicker != .item(i.id) }
        guard checklist.contains(where: goes) else { return }
        withAnimation(EditMotion.rows) { checklist.removeAll(where: goes) }
    }
}

extension ChecklistItem {
    var isBlank: Bool { title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// The card's own motion: springs that can be interrupted, and a plain quick fade for Reduce Motion.
enum EditMotion {
    private static func motion(_ a: Animation) -> Animation {
        UIAccessibility.isReduceMotionEnabled ? .easeOut(duration: 0.15) : a
    }

    /// Checklist rows arriving, leaving and changing places.
    static var rows: Animation { motion(.spring(duration: 0.34, bounce: 0.18)) }
    static var check: Animation { motion(.spring(duration: 0.26, bounce: 0.35)) }
    /// A chip taking a new value.
    static var chip: Animation { motion(.spring(duration: 0.38, bounce: 0.28)) }

    /// How something small arrives in a card.
    static var arrival: AnyTransition {
        UIAccessibility.isReduceMotionEnabled ? .opacity : .scale(scale: 0.85, anchor: .leading).combined(with: .opacity)
    }
}
