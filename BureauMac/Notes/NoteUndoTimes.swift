import Foundation

/// When each step of an undo manager was made. A note has three of them, its text's own, its title's and its window's, and ⌘Z
/// takes back whatever was done last.
@MainActor
final class UndoTimes: NSObject {
    private static let shared = UndoTimes()
    private static let key = UndoManager.UserInfoKey(rawValue: "bureau.time")
    /// The managers, with when the step each is making, or made last, was begun.
    private let followed = NSMapTable<UndoManager, NSNumber>.weakToStrongObjects()

    /// Marks its steps with the time from now on. Any it has already count as older than everything.
    static func follow(_ manager: UndoManager?) {
        guard let manager, shared.followed.object(forKey: manager) == nil else { return }
        shared.followed.setObject(0, forKey: manager)
        NotificationCenter.default.addObserver(shared, selector: #selector(opened(_:)), name: .NSUndoManagerDidOpenUndoGroup, object: manager)
        NotificationCenter.default.addObserver(shared, selector: #selector(closing(_:)), name: .NSUndoManagerWillCloseUndoGroup, object: manager)
    }

    @objc private func opened(_ notification: Notification) {
        guard let manager = notification.object as? UndoManager, manager.groupingLevel == 1, !manager.isUndoing, !manager.isRedoing else { return }
        followed.setObject(NSNumber(value: NoteHistory.now()), forKey: manager)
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

    /// When the last step that can be undone was made, or 0.
    static func last(_ manager: UndoManager?) -> UInt64 { manager.flatMap { $0.canUndo ? undo($0) : nil } ?? 0 }
}
