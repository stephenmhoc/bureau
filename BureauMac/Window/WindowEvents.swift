import AppKit
import BureauKit
import SwiftUI

/// The few keys and clicks Things handles that SwiftUI can't see reliably, because a text field or the table has them
/// first: Esc closes the open card, Space with a selection starts a to-do below it, Return opens the selected to-do,
/// typing with no text field focused starts Quick Find, and a click outside the open card closes it.
struct WindowEvents: ViewModifier {
    let model: WindowModel
    let quickFind: QuickFind
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .background(ViewProbe { [model] in model.window = $0.window })
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [model, quickFind] event in
                    if quickFind.handle(event, in: model) { return nil }
                    // Quick Find's field has the keys while it's open.
                    if quickFind.isPresented, event.type == .keyDown { return event }
                    return model.handle(event) ? nil : event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

extension WindowModel {
    /// What has the keyboard. Text fields in a window share one editor, so it's the field that counts.
    private var keyboardOwner: AnyObject? {
        (window?.firstResponder as? NSTextView)?.delegate ?? window?.firstResponder
    }

    /// Returns true when the event was used up.
    func handle(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, window.attachedSheet == nil else { return false }
        if event.type == .leftMouseDown {
            clickClosedCard = false
            if isEditing, let card = cardView?.view, card.window === window {
                let frame = card.convert(card.bounds, to: nil)
                if !frame.contains(event.locationInWindow) {
                    let before = keyboardOwner
                    collapse(refocusingList: false)
                    clickClosedCard = true
                    // The list has the keyboard again, unless the click gave it to something else, such as the search field.
                    Task {
                        if keyboardOwner === before || window.firstResponder === window { listFocusRequest += 1 }
                    }
                }
            }
            return false
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let tableHasFocus = window.firstResponder is NSTableView
        switch event.keyCode {
        case 53 where isEditing && popover == nil:          // Esc
            // While an input method is composing (Japanese, Chinese, …), Esc cancels the composition, not the card.
            if let client = window.firstResponder as? NSTextInputClient, client.hasMarkedText() { return false }
            collapse()
            return true
        case 49 where mods.isEmpty && !isEditing && tableHasFocus && !isSearching:   // Space
            guard let last = orderedSelection.last else { return false }
            newTodo(below: last)
            return true
        case 36 where mods.isEmpty && !isEditing && tableHasFocus,   // Return, or the keypad's Enter
             76 where mods.isEmpty && !isEditing && tableHasFocus:
            if list.isNotes, !isSearching {
                guard noteSelection.count == 1, let noteEditor else { return false }
                noteEditor.focusText()
                return true
            }
            if isSearching, selection.count == 1, let id = selection.first, library.snapshot.note(id) != nil {
                revealNote(id, finding: SearchWords(searchText))
                return true
            }
            if list == .trash, !isSearching {
                guard selection.count == 1, let id = selection.first else { return false }
                toggleTrash(id)
                return true
            }
            guard orderedSelection.count == 1, let id = orderedSelection.first else { return false }
            if isSearching { reveal(id) } else { open(id) }
            return true
        default:
            return false
        }
    }
}
