#if !canImport(Darwin)
import Foundation

/// Foundation has no `UndoManager` on Linux, where the CLI runs and has nothing to undo with: this one forgets.
public final class UndoManager {
    public init() {}
    public func registerUndo<T: AnyObject>(withTarget target: T, handler: @escaping (T) -> Void) {}
    public func setActionName(_ name: String) {}
    public func beginUndoGrouping() {}
    public func endUndoGrouping() {}
    public func removeAllActions() {}
    public func removeAllActions(withTarget target: Any) {}
    public var isUndoing: Bool { false }
    public var isRedoing: Bool { false }
}

/// The little of `NSHashTable` that `Library` uses to know which notes are open.
final class NSHashTable<T: AnyObject> {
    private struct Weak { weak var object: T? }
    private var held: [Weak] = []
    static func weakObjects() -> NSHashTable<T> { NSHashTable() }
    var allObjects: [T] { held.compactMap(\.object) }
    func add(_ object: T) { held = held.filter { $0.object != nil && $0.object !== object } + [Weak(object: object)] }
}
#endif
