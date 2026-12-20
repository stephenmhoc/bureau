import Foundation

/// A record as stored: its fields, the clock that last wrote each field, and who made and last changed it.
public struct RecordState: Codable, Sendable, Equatable {
    public var ref: RecordRef
    public var fields: Fields
    public var clocks: [String: HLC]
    public var deleted: Bool
    public var createdBy: Actor
    public var updatedBy: Actor
    /// The server sequence number of the last change. Zero for a record that exists only on a device so far.
    public var seq: Int64

    public init(ref: RecordRef, fields: Fields, clocks: [String: HLC], deleted: Bool, createdBy: Actor, updatedBy: Actor, seq: Int64) {
        self.ref = ref
        self.fields = fields
        self.clocks = clocks
        self.deleted = deleted
        self.createdBy = createdBy
        self.updatedBy = updatedBy
        self.seq = seq
    }

    /// The note body revision this record is at.
    public var revision: Int64 { fields[Schema.revision]?.int ?? 0 }
}

/// Applies one op to one record. The server and every device run this same function, which is what makes
/// a device's optimistic view match what the server will decide.
public enum Reducer {
    public struct Outcome: Sendable, Equatable {
        public var state: RecordState
        /// Fields this op changed, with their values before it. `_deleted` and `body` appear here too.
        public var before: Fields
        /// For a note edit: regions where the merge kept the current text over the incoming one.
        public var conflicts: Int
        /// A note edit brought back a deleted note.
        public var restored: Bool
        public var changed: Bool { !before.isEmpty }
    }

    /// - Parameter bodyAt: the note body at a server revision, for three-way merges.
    public static func reduce(_ op: Op, _ existing: RecordState?, bodyAt: (Int64) -> String?) throws(OpError) -> Outcome {
        switch op.kind {
        case .create(let fields):
            guard var state = existing else {
                var clocks: [String: HLC] = [Schema.deleted: op.clock]
                for key in fields.keys { clocks[key] = op.clock }
                let state = RecordState(ref: op.record, fields: fields, clocks: clocks, deleted: false,
                                        createdBy: op.actor, updatedBy: op.actor, seq: 0)
                return Outcome(state: state, before: fields.mapValues { _ in .null }, conflicts: 0, restored: false)
            }
            // The same id created twice can only be a retry or a replay: merge it like a set.
            var before: Fields = [:]
            writeFields(fields, clock: op.clock, actor: op.actor, into: &state, before: &before)
            return Outcome(state: state, before: before, conflicts: 0, restored: false)

        case .set(let fields):
            guard var state = existing else { throw .notFound }
            var before: Fields = [:]
            writeFields(fields, clock: op.clock, actor: op.actor, into: &state, before: &before)
            return Outcome(state: state, before: before, conflicts: 0, restored: false)

        case .delete, .restore:
            guard var state = existing else { throw .notFound }
            let wantDeleted = op.kind == .delete
            var before: Fields = [:]
            if op.clock > (state.clocks[Schema.deleted] ?? .zero) {
                state.clocks[Schema.deleted] = op.clock
                if state.deleted != wantDeleted {
                    before[Schema.deleted] = .bool(state.deleted)
                    state.deleted = wantDeleted
                    state.updatedBy = op.actor
                }
            }
            return Outcome(state: state, before: before, conflicts: 0, restored: false)

        case .noteEdit(let base, let incoming, let sentBase):
            guard var state = existing else { throw .notFound }
            let current = state.fields[Schema.body]?.string ?? ""
            let merged: TextMerge.Result
            if let baseBody = sentBase ?? (base == state.revision ? current : bodyAt(base)) {
                merged = baseBody == current
                    ? TextMerge.Result(text: incoming, conflicts: 0)
                    : TextMerge.merge(base: baseBody, current: current, incoming: incoming)
            } else {
                // The base is unknown, so nothing can be merged safely. Keep the current text; the caller keeps the incoming
                // text as a conflict revision.
                merged = TextMerge.Result(text: current, conflicts: 1)
            }
            var before: Fields = [:]
            var restored = false
            if state.deleted {
                // Writing in a note that was deleted elsewhere brings it back. Text never disappears.
                before[Schema.deleted] = true
                state.deleted = false
                state.clocks[Schema.deleted] = max(op.clock, state.clocks[Schema.deleted] ?? .zero)
                restored = true
            }
            if merged.text != current {
                before[Schema.body] = .string(current)
                state.fields[Schema.body] = .string(merged.text)
            }
            state.clocks[Schema.body] = max(op.clock, state.clocks[Schema.body] ?? .zero)
            if !before.isEmpty || merged.conflicts > 0 { state.updatedBy = op.actor }
            return Outcome(state: state, before: before, conflicts: merged.conflicts, restored: restored)

        case .review, .undoSession:
            throw .invalid("not supported yet")
        }
    }

    /// Last writer wins per field, by hybrid logical clock.
    static func writeFields(_ fields: Fields, clock: HLC, actor: Actor, into state: inout RecordState, before: inout Fields) {
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            guard clock > (state.clocks[key] ?? .zero) else { continue }
            state.clocks[key] = clock
            let old = state.fields[key] ?? .null
            if old != value {
                before[key] = old
                if value == .null { state.fields.removeValue(forKey: key) } else { state.fields[key] = value }
            }
        }
        if !before.isEmpty { state.updatedBy = actor }
    }
}
