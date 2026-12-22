import Foundation

/// Tracks the server's latest sequence number and wakes long polls when it moves.
public actor SeqNotifier {
    public private(set) var seq: Int64
    private var waiters: [UUID: (after: Int64, continuation: CheckedContinuation<Int64?, Never>, timer: Task<Void, Never>)] = [:]

    public init(seq: Int64) { self.seq = seq }

    /// Called after a successful push. Wakes every waiter whose cursor is now behind.
    public func advance(to newSeq: Int64) {
        guard newSeq > seq else { return }
        seq = newSeq
        for (id, w) in waiters where w.after < newSeq { finish(id, newSeq) }
    }

    /// Returns the new sequence number as soon as it passes `after`, or nil after `timeout` or on cancellation.
    public func wait(after: Int64, timeout: Duration) async -> Int64? {
        if seq > after { return seq }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let timer = Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    await self?.finish(id, nil)
                }
                waiters[id] = (after, continuation, timer)
            }
        } onCancel: {
            Task { await self.finish(id, nil) }
        }
    }

    public var waiting: Int { waiters.count }

    private func finish(_ id: UUID, _ value: Int64?) {
        guard let w = waiters.removeValue(forKey: id) else { return }
        w.timer.cancel()
        w.continuation.resume(returning: value)
    }
}

/// Refuses sealed requests replayed by anyone who captured one: each must carry a fresh request id and a time within
/// the window. Ids are remembered for twice the window, so one can't come back once it's old enough to be forgotten.
public actor ReplayGuard {
    let window: TimeInterval
    /// Holds this many ids at most, for requests anyone can send: past that it answers `.full` until old ones go.
    let limit: Int
    private var seen: [String: Date] = [:]
    private var lastPrune = Date.distantPast

    public init(window: TimeInterval, limit: Int = .max) { self.window = window; self.limit = limit }

    public enum Verdict: Sendable { case ok, stale, replayed, full }

    public func check(id: String, time: Date, now: Date = Date()) -> Verdict {
        guard abs(now.timeIntervalSince(time)) <= window else { return .stale }
        if now.timeIntervalSince(lastPrune) > window / 4 {
            seen = seen.filter { now.timeIntervalSince($0.value) <= 2 * window }
            lastPrune = now
        }
        guard seen[id] == nil else { return .replayed }
        guard seen.count < limit else { return .full }
        seen[id] = now
        return .ok
    }
}
