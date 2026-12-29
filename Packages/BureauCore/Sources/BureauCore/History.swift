import Foundation

/// Asks for one record's history, newest change first.
public struct HistoryRequest: Codable, Sendable, Equatable {
    public var record: RecordRef
    /// Only changes before this sequence number: the last page's `next`. nil starts at the newest.
    public var before: Int64?
    public var limit: Int

    public init(record: RecordRef, before: Int64? = nil, limit: Int = 50) {
        self.record = record
        self.before = before
        self.limit = limit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(record: try c.decode(RecordRef.self, forKey: .record), before: try c.decodeIfPresent(Int64.self, forKey: .before),
                  limit: try c.decodeIfPresent(Int.self, forKey: .limit) ?? 50)
    }

    /// The types with a history to ask for. A note's is its revisions, which are read another way.
    public static let types: Set<RecordType> = [.area, .project, .folder, .heading, .todo]
    /// The sealed error for a record that doesn't exist or that the caller can't see; the two look the same.
    /// It differs from the answer of a server too old to know the route.
    public static let noRecord = "no such record"
}

/// Who wrote something, and when by their own clock.
public struct HistoryAuthor: Codable, Sendable, Hashable {
    public var actor: Actor
    public var made: Date
    public init(actor: Actor, made: Date) { self.actor = actor; self.made = made }
}

/// One field an op wrote, and what came of it.
public struct HistoryChange: Codable, Sendable, Hashable {
    public enum Outcome: String, Codable, Sendable {
        case applied
        /// The field already held this value.
        case unchanged
        /// A newer change to the same field was there first, so this one didn't take effect.
        case superseded
    }

    /// The field's name; `_deleted` for deleting and restoring, `_purged` for deleting for good.
    public var field: String
    /// What it replaced. Only for a change that was applied.
    public var from: Value?
    public var to: Value
    public var outcome: Outcome
    /// For a superseded change: who made the one that was kept.
    public var newer: HistoryAuthor?

    public init(field: String, from: Value? = nil, to: Value, outcome: Outcome = .applied, newer: HistoryAuthor? = nil) {
        self.field = field
        self.from = from
        self.to = to
        self.outcome = outcome
        self.newer = newer
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        field = try c.decode(String.self, forKey: .field)
        to = try c.decode(Value.self, forKey: .to)
        outcome = try c.decode(Outcome.self, forKey: .outcome)
        newer = try c.decodeIfPresent(HistoryAuthor.self, forKey: .newer)
        // In JSON, having replaced nothing (null) and not saying what it replaced look the same. An applied change
        // always replaced something, if only null.
        from = try c.decodeIfPresent(Value.self, forKey: .from)
        if from == nil, outcome == .applied { from = .some(.null) }
    }
}

/// One op in a record's history.
public struct HistoryEntry: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case create, set, delete, restore, purge }

    /// The op's id.
    public var id: UUID
    public var seq: Int64
    public var actor: Actor
    public var kind: Kind
    /// When it was made, by the clock of the device that made it.
    public var made: Date
    /// When the server got it, which is later for a change made offline.
    public var received: Date
    /// In field order, by name.
    public var changes: [HistoryChange]

    public init(id: UUID, seq: Int64, actor: Actor, kind: Kind, made: Date, received: Date, changes: [HistoryChange]) {
        self.id = id
        self.seq = seq
        self.actor = actor
        self.kind = kind
        self.made = made
        self.received = received
        self.changes = changes
    }
}

public struct HistoryResponse: Codable, Sendable, Equatable {
    /// Newest first, by sequence number: the order the server applied them in.
    public var entries: [HistoryEntry]
    /// Pass as the next request's `before` for older changes. nil when there are none.
    public var next: Int64?
    /// The record was deleted for good: entries say who changed which fields and when, but every value is null.
    public var purged: Bool

    public init(entries: [HistoryEntry], next: Int64? = nil, purged: Bool = false) {
        self.entries = entries
        self.next = next
        self.purged = purged
    }
}

public extension HLC {
    /// The wall-clock part, for showing.
    var date: Date { Date(timeIntervalSince1970: Double(millis) / 1000) }
}
