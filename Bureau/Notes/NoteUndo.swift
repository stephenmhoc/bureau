import UIKit

/// What shaking, three fingers, ⌘Z and the keyboard's buttons find for a note's text: `NoteHistory`'s steps, in place of the text
/// view's own, which would take back what other devices and agents wrote too.
final class NoteUndo: UndoManager {
    weak var editor: NoteEditor?

    override init() {
        super.init()
        // The text view still tries to add its own.
        disableUndoRegistration()
    }

    /// The window's, when only a handwritten note's page shows and what was done last was there, such as adding a to-do on it.
    private func window(_ can: (UndoManager) -> Bool, _ time: (UndoManager) -> UInt64, _ mine: UInt64?) -> UndoManager? {
        guard let editor, editor.view.hidesText, let window = editor.page.next?.undoManager, can(window) else { return nil }
        return mine.map { time(window) > $0 } ?? true ? window : nil
    }
    private var windowUndo: UndoManager? { window(\.canUndo, UndoTimes.undo, editor?.steps.undos.last?.at) }
    private var windowRedo: UndoManager? { window(\.canRedo, UndoTimes.undone, editor?.steps.redos.last?.undone) }

    override var canUndo: Bool { editor?.steps.canUndo ?? false || windowUndo != nil }
    override var canRedo: Bool { editor?.steps.canRedo ?? false || windowRedo != nil }
    override var undoActionName: String { windowUndo?.undoActionName ?? editor?.steps.undos.last?.name ?? "" }
    override var redoActionName: String { windowRedo?.redoActionName ?? editor?.steps.redos.last?.name ?? "" }
    override var undoMenuItemTitle: String { undoMenuTitle(forUndoActionName: undoActionName) }
    override var redoMenuItemTitle: String { redoMenuTitle(forUndoActionName: redoActionName) }

    override func undo() {
        guard canUndo else { return }
        if let window = windowUndo { window.undo() } else { editor?.undo() }
        NotificationCenter.default.post(name: .NSUndoManagerDidUndoChange, object: self)
    }

    override func undoNestedGroup() { undo() }

    override func redo() {
        guard canRedo else { return }
        if let window = windowRedo { window.redo() } else { editor?.redo() }
        NotificationCenter.default.post(name: .NSUndoManagerDidRedoChange, object: self)
    }

    /// There's something new to undo, for buttons that show whether there is.
    func changed() { NotificationCenter.default.post(name: .NSUndoManagerCheckpoint, object: self) }
}
