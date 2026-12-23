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

    /// Nothing changes out of sight, while only a handwritten note's page shows.
    override var canUndo: Bool { editor.map { $0.steps.canUndo && !$0.view.hidesText } ?? false }
    override var canRedo: Bool { editor.map { $0.steps.canRedo && !$0.view.hidesText } ?? false }
    override var undoActionName: String { editor?.steps.undos.last?.name ?? "" }
    override var redoActionName: String { editor?.steps.redos.last?.name ?? "" }
    override var undoMenuItemTitle: String { undoMenuTitle(forUndoActionName: undoActionName) }
    override var redoMenuItemTitle: String { redoMenuTitle(forUndoActionName: redoActionName) }

    override func undo() {
        guard canUndo else { return }
        editor?.undo()
        NotificationCenter.default.post(name: .NSUndoManagerDidUndoChange, object: self)
    }

    override func undoNestedGroup() { undo() }

    override func redo() {
        guard canRedo else { return }
        editor?.redo()
        NotificationCenter.default.post(name: .NSUndoManagerDidRedoChange, object: self)
    }

    /// There's something new to undo, for buttons that show whether there is.
    func changed() { NotificationCenter.default.post(name: .NSUndoManagerCheckpoint, object: self) }
}
