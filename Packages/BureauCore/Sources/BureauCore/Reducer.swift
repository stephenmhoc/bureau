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

    /// Deleted for good: only a tombstone is left, and no op changes it again.
    public var purged: Bool { clocks[Schema.purged] != nil }

    /// When it was deleted, from the clock of the op that deleted it. nil when it isn't deleted.
    public var deletedAt: Date? {
        guard deleted, let clock = clocks[Schema.deleted] else { return nil }
        return Date(timeIntervalSince1970: Double(clock.millis) / 1000)
    }

    /// What's left of a record purged by `clock`: no fields, deleted, and the purge's clock. Who made it stays, since
    /// it's not content and the server checks it; so do the sequence number and the deletion's clock.
    public func purging(clock: HLC, by actor: Actor) -> RecordState {
        var clocks: [String: HLC] = [Schema.purged: max(clock, self.clocks[Schema.purged] ?? .zero)]
        clocks[Schema.deleted] = self.clocks[Schema.deleted]
        return RecordState(ref: ref, fields: [:], clocks: clocks, deleted: true, createdBy: createdBy, updatedBy: actor, seq: seq)
    }
}

extension Op.Kind {
    public var isCreate: Bool { if case .create = self { true } else { false } }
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

        public init(state: RecordState, before: Fields = [:], conflicts: Int = 0, restored: Bool = false) {
            (self.state, self.before, self.conflicts, self.restored) = (state, before, conflicts, restored)
        }
    }

    /// - Parameter bodyAt: the note body at a server revision, for three-way merges.
    public static func reduce(_ op: Op, _ existing: RecordState?, bodyAt: (Int64) -> String?) throws(OpError) -> Outcome {
        var out = try apply(op, existing, bodyAt: bodyAt)
        // `discarded` hides a deleted record even from the Trash. A note with words in its text or title is never hidden, whichever of
        // throwing it away and writing in it came first; it's an ordinary deletion then.
        if out.state.ref.type == .note, !out.state.purged, out.state.fields[Schema.discarded] == true,
           [Schema.body, "title"].contains(where: { out.state.fields[$0]?.string?.contains { !$0.isWhitespace } == true }) { bringBack(&out, op) }
        return out
    }

    /// Takes `discarded` off, as part of an op that didn't name it.
    private static func bringBack(_ out: inout Outcome, _ op: Op) {
        guard let was = out.state.fields.removeValue(forKey: Schema.discarded) else { return }
        out.state.clocks[Schema.discarded] = max(op.clock, out.state.clocks[Schema.discarded] ?? .zero)
        // Set by this very op, nothing has changed.
        if out.before.removeValue(forKey: Schema.discarded) == nil { out.before[Schema.discarded] = was }
    }

    private static func apply(_ op: Op, _ existing: RecordState?, bodyAt: (Int64) -> String?) throws(OpError) -> Outcome {
        // A purged record absorbs everything: whatever its clock, no op writes to it again, so a late edit from an
        // offline device can't bring any of it back. Recreating it is still refused below, like any existing id.
        if let existing, existing.purged, !op.kind.isCreate {
            return Outcome(state: existing, before: [:], conflicts: 0, restored: false)
        }
        switch op.kind {
        case .create(let fields):
            // A retried create is answered from the server's record of results and never gets here. Anything else
            // creating an existing id would overwrite it, bypassing the rules for changing records.
            guard existing == nil else { throw .invalid("that record already exists") }
            var clocks: [String: HLC] = [Schema.deleted: op.clock]
            for key in fields.keys { clocks[key] = op.clock }
            let state = RecordState(ref: op.record, fields: fields, clocks: clocks, deleted: false,
                                    createdBy: op.actor, updatedBy: op.actor, seq: 0)
            return Outcome(state: state, before: fields.mapValues { _ in .null }, conflicts: 0, restored: false)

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
            var out = Outcome(state: state, before: before, conflicts: 0, restored: false)
            if !wantDeleted, before[Schema.deleted] != nil, op.clock > (state.clocks[Schema.discarded] ?? .zero) { bringBack(&out, op) }
            return out

        case .purge:
            guard let state = existing else { throw .notFound }
            // Only from the Trash. A restore that reached this replica first wins over a purge sent without seeing it.
            guard state.deleted else { return Outcome(state: state, before: [:], conflicts: 0, restored: false) }
            // `before` is kept in the op log, so it records only that the record was purged, never what it held.
            return Outcome(state: state.purging(clock: op.clock, by: op.actor), before: [Schema.purged: false],
                           conflicts: 0, restored: false)

        case .noteEdit(let base, let incoming, let sentBase):
            guard var state = existing else { throw .notFound }
            let current = state.fields[Schema.body]?.string ?? ""
            let merged: TextMerge.Result
            if let baseBody = sentBase ?? (base == state.revision ? current : bodyAt(base)) {
                merged = baseBody.isExactly(current)
                    ? TextMerge.Result(text: incoming, conflicts: 0)
                    : TextMerge.merge(base: baseBody, current: current, incoming: incoming)
            } else {
                // The base is unknown, so nothing can be merged safely. Keep the current text; the caller keeps the incoming
                // text as a conflict revision.
                merged = TextMerge.Result(text: current, conflicts: 1)
            }
            var before: Fields = [:]
            var restored = false
            // Sending back what the server lost isn't writing in it: that says for itself whether it was deleted.
            if state.deleted, !op.isRecovered {
                // Writing in a note that was deleted elsewhere brings it back. Text never disappears.
                before[Schema.deleted] = true
                state.deleted = false
                state.clocks[Schema.deleted] = max(op.clock, state.clocks[Schema.deleted] ?? .zero)
                restored = true
            }
            if !merged.text.isExactly(current) {
                before[Schema.body] = .string(current)
                state.fields[Schema.body] = .string(merged.text)
            }
            state.clocks[Schema.body] = max(op.clock, state.clocks[Schema.body] ?? .zero)
            if !before.isEmpty || merged.conflicts > 0 { state.updatedBy = op.actor }
            var out = Outcome(state: state, before: before, conflicts: merged.conflicts, restored: restored)
            if !op.isRecovered { bringBack(&out, op) }
            return out

        case .review(let revision, let decision):
            guard var state = existing else { throw .notFound }
            // Keeping changes no text; the server marks the revision. A device doesn't have the revisions, so its undo
            // shows once the server has done it.
            guard decision == .undo, let after = bodyAt(revision), let earlier = bodyAt(revision - 1) else {
                return Outcome(state: state, before: [:], conflicts: 0, restored: false)
            }
            // The edit in reverse, merged into the text as it is now. All of it or, where I've since changed the same
            // lines, none: the caller keeps the earlier text as a conflict copy.
            let current = state.fields[Schema.body]?.string ?? ""
            let merged = current == after ? TextMerge.Result(text: earlier, conflicts: 0)
                : TextMerge.merge(base: after, current: current, incoming: earlier)
            var before: Fields = [:]
            if merged.isClean, merged.text != current {
                before[Schema.body] = .string(current)
                state.fields[Schema.body] = .string(merged.text)
                state.clocks[Schema.body] = max(op.clock, state.clocks[Schema.body] ?? .zero)
                state.updatedBy = op.actor
            }
            return Outcome(state: state, before: before, conflicts: merged.conflicts, restored: false)

        case .undoSession:
            // The server undoes the session's changes, each with an op of its own, and says how it went here.
            guard var state = existing else { throw .notFound }
            guard op.clock > (state.clocks["undoneAt"] ?? .zero) else { return Outcome(state: state, before: [:], conflicts: 0, restored: false) }
            let before: Fields = ["undoneAt": state.fields["undoneAt"] ?? .null]
            state.fields["undoneAt"] = .string(op.clock.date.ISO8601Format())
            state.clocks["undoneAt"] = op.clock
            state.updatedBy = op.actor
            return Outcome(state: state, before: before, conflicts: 0, restored: false)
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
