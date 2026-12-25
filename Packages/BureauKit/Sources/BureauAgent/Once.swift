import Synchronization

/// Lets exactly one of several racing tasks resume a continuation.
public final class Once: Sendable {
    public init() {}
    private let done = Mutex(false)
    public func claim() -> Bool { done.withLock { d in defer { d = true }; return !d } }
}
