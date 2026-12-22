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
    public init(ops: [Op]) { self.ops = ops }
}

public struct PushResponse: Codable, Sendable {
    public var results: [UUID: OpResult]
    public init(results: [UUID: OpResult]) { self.results = results }
}

public struct PullRequest: Codable, Sendable {
    public var since: Int64
    public var limit: Int
    /// On the later pages of a pull that began from zero: the `head` its first page gave. Whatever hasn't changed since
    /// then, the device can't have been sent, so the server doesn't name it as hidden.
    public var startedAt: Int64?
    public init(since: Int64, limit: Int = 500, startedAt: Int64? = nil) { self.since = since; self.limit = limit; self.startedAt = startedAt }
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

    public init(records: [RecordState], hidden: [RecordRef] = [], cursor: Int64, more: Bool, resyncRequired: Bool = false,
                scope: Scope? = nil, purged: [RecordRef]? = nil, head: Int64? = nil) {
        self.records = records
        self.hidden = hidden
        self.cursor = cursor
        self.more = more
        self.resyncRequired = resyncRequired
        self.scope = scope
        self.purged = purged
        self.head = head
    }
}
