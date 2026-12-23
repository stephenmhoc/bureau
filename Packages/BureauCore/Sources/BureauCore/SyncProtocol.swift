import Foundation

/// What the server decided about one op.
public enum OpResult: Codable, Sendable, Equatable {
    /// Applied, and recorded at `seq`.
    case applied(seq: Int64)
    /// A note edit merged into newer text. `conflicts` regions kept the current text; the incoming text is kept as a conflict revision.
    case merged(seq: Int64, conflicts: Int)
    /// Everything it would have written was already overwritten by a later change. Recorded in History, nothing changed.
    case superseded(seq: Int64)
    case rejected(code: String, reason: String)

    public var seq: Int64? {
        switch self {
        case .applied(let s), .merged(let s, _), .superseded(let s): s
        case .rejected: nil
        }
    }
}

public struct PushRequest: Codable, Sendable {
    public var ops: [Op]
    /// The newest sequence number the device has heard from the server, so one that lost what came with it, restored from
    /// a backup, can say so before it takes any changes. nil from apps that don't know what to do about it.
    public var seen: Int64?
    public init(ops: [Op], seen: Int64? = nil) { self.ops = ops; self.seen = seen }
}

public struct PushResponse: Codable, Sendable {
    public var results: [UUID: OpResult]
    /// The server was restored, and took none of the ops: see `LostHistory`.
    public var lost: LostHistory?
    public init(results: [UUID: OpResult], lost: LostHistory? = nil) { self.results = results; self.lost = lost }
}

/// The server's answer to a device that has seen more than it has: it was restored from a backup from before that. The
/// device pulls everything again, then sends back what the server lost. See "After a restore" in ARCHITECTURE.md.
public struct LostHistory: Codable, Sendable, Equatable {
    /// Which restore cut off the history the device was following. nil when the server can't tell.
    public var restore: Int64?
    /// With `restore`: the last sequence number the backup had.
    public var after: Int64?
    public init(restore: Int64? = nil, after: Int64? = nil) { (self.restore, self.after) = (restore, after) }
}

public struct PullRequest: Codable, Sendable {
    public var since: Int64
    public var limit: Int
    /// On the later pages of a pull that began from zero: the `head` its first page gave. Whatever hasn't changed since
    /// then, the device can't have been sent, so the server doesn't name it as hidden.
    public var startedAt: Int64?
    /// As in `PushRequest`.
    public var seen: Int64?
    public init(since: Int64, limit: Int = 500, startedAt: Int64? = nil, seen: Int64? = nil) {
        (self.since, self.limit, self.startedAt, self.seen) = (since, limit, startedAt, seen)
    }
}

public struct PullResponse: Codable, Sendable {
    /// Records changed after `since`, in sequence order, as the server has them now.
    public var records: [RecordState]
    /// Records that changed but that the caller can no longer see, such as a to-do moved to an area outside a
    /// device's scope. The device drops them. Only ids, never content.
    public var hidden: [RecordRef]
    public var cursor: Int64
    public var more: Bool
    /// The cursor is older than the oldest kept tombstone: fetch everything again from zero.
    public var resyncRequired: Bool
    /// What the calling device may see and change, so it can file new things where they'll sync. nil for agents, and
    /// from servers that don't send it.
    public var scope: Scope?
    /// Those of `hidden` that were deleted for good, so a device drops its unsent changes to them too instead of keeping
    /// them to show. nil from servers that don't send it.
    public var purged: [RecordRef]?
    /// On a pull from zero, the newest sequence number when it began; see `PullRequest.startedAt`.
    public var head: Int64?
    /// The server was restored, and this page is empty: see `LostHistory`.
    public var lost: LostHistory?

    public init(records: [RecordState], hidden: [RecordRef] = [], cursor: Int64, more: Bool, resyncRequired: Bool = false,
                scope: Scope? = nil, purged: [RecordRef]? = nil, head: Int64? = nil, lost: LostHistory? = nil) {
        self.records = records
        self.hidden = hidden
        self.cursor = cursor
        self.more = more
        self.resyncRequired = resyncRequired
        self.scope = scope
        self.purged = purged
        self.head = head
        self.lost = lost
    }
}
