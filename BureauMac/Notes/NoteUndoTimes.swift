import Foundation

/// When each step of an undo manager was made. A note has three of them, its text's own, its title's and its window's, and ⌘Z
/// takes back whatever was done last.
@MainActor
final class UndoTimes: NSObject {
    private static let shared = UndoTimes()
    private static let key = UndoManager.UserInfoKey(rawValue: "bureau.time")
    /// The managers, with when the step each is making, or made last, was begun.
    private let followed = NSMapTable<UndoManager, NSNumber>.weakToStrongObjects()
    /// And when each step it can redo was taken back, the last of them last.
    private let undone = NSMapTable<UndoManager, NSArray>.weakToStrongObjects()

    /// Marks its steps with the time from now on. Any it has already count as older than everything.
    static func follow(_ manager: UndoManager?) {
        guard let manager, shared.followed.object(forKey: manager) == nil else { return }
        shared.followed.setObject(0, forKey: manager)
        NotificationCenter.default.addObserver(shared, selector: #selector(opened(_:)), name: .NSUndoManagerDidOpenUndoGroup, object: manager)
        NotificationCenter.default.addObserver(shared, selector: #selector(didUndo(_:)), name: .NSUndoManagerDidUndoChange, object: manager)
        NotificationCenter.default.addObserver(shared, selector: #selector(didRedo(_:)), name: .NSUndoManagerDidRedoChange, object: manager)
        NotificationCenter.default.addObserver(shared, selector: #selector(closing(_:)), name: .NSUndoManagerWillCloseUndoGroup, object: manager)
    }

    @objc private func opened(_ notification: Notification) {
        guard let manager = notification.object as? UndoManager, manager.groupingLevel == 1, !manager.isUndoing, !manager.isRedoing else { return }
        followed.setObject(NSNumber(value: NoteHistory.now()), forKey: manager)
        undone.removeObject(forKey: manager)
    }

    private func times(_ manager: UndoManager) -> [NSNumber] { undone.object(forKey: manager) as? [NSNumber] ?? [] }

    @objc private func didUndo(_ notification: Notification) {
        guard let manager = notification.object as? UndoManager else { return }
        undone.setObject((times(manager) + [NSNumber(value: NoteHistory.now())]) as NSArray, forKey: manager)
    }

    @objc private func didRedo(_ notification: Notification) {
        guard let manager = notification.object as? UndoManager else { return }
        undone.setObject(times(manager).dropLast() as NSArray, forKey: manager)
    }

    /// The time stays with a step as it's undone and redone.
    @objc private func closing(_ notification: Notification) {
        guard let manager = notification.object as? UndoManager, manager.groupingLevel == 1, !manager.isUndoing, !manager.isRedoing else { return }
        manager.setActionUserInfoValue(followed.object(forKey: manager)?.uint64Value ?? 0, forKey: Self.key)
    }

    static func undo(_ manager: UndoManager) -> UInt64 {
        // One that's still being made isn't marked yet.
        manager.undoActionUserInfoValue(forKey: key) as? UInt64 ?? (manager.groupingLevel > 0 ? shared.followed.object(forKey: manager)?.uint64Value ?? 0 : 0)
    }

    static func redo(_ manager: UndoManager) -> UInt64 { manager.redoActionUserInfoValue(forKey: key) as? UInt64 ?? 0 }

    /// When the step that Redo would do again was taken back.
    static func undone(_ manager: UndoManager) -> UInt64 { shared.times(manager).last?.uint64Value ?? 0 }

    /// When something new was last begun, whether or not it's been taken back since.
    static func made(_ manager: UndoManager?) -> UInt64 { manager.flatMap { shared.followed.object(forKey: $0)?.uint64Value } ?? 0 }

    /// When the last step that can be undone was made, or 0.
    static func last(_ manager: UndoManager?) -> UInt64 { manager.flatMap { $0.canUndo ? undo($0) : nil } ?? 0 }
}
