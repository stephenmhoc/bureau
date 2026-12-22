import BureauCore
import Foundation
import GRDB

/// A note's revisions: listing them, reviewing an agent's changes, undoing a whole session, and compacting my own.
extension ServerStore {
    // MARK: Reading

    /// Throws `OpError.outOfScope` for a note that doesn't exist or that the caller can't read, exactly alike.
    public func revisions(_ request: RevisionsRequest, as principal: Principal) throws -> RevisionsResponse {
        let limit = max(1, min(request.limit, 200))
        return try db.read { db in
            let floor = try readableNote(request.note, as: principal, db)
            let rows = try Row.fetchCursor(db, sql: Self.revisionColumns + " WHERE r.note_id = ? AND r.id < ? ORDER BY r.id DESC",
                                           arguments: [request.note.uuidString, request.before ?? .max])
            var out: [(row: Int64, revision: Revision)] = []
            while out.count <= limit, let row = try rows.next() {
                if let r = try Self.revision(row, floor) { out.append((row["id"], r)) }
            }
            let more = out.count > limit
            if more { out.removeLast() }
            return RevisionsResponse(revisions: out.map(\.revision), next: more ? out.last?.row : nil)
        }
    }

    public func revision(_ request: RevisionRequest, as principal: Principal) throws -> RevisionResponse {
        try db.read { db in
            let floor = try readableNote(request.note, as: principal, db)
            let note = request.note.uuidString
            guard let row = try Self.revisionRow(note: note, id: request.id, db), let r = try Self.revision(row, floor) else { throw OpError.outOfScope }
            let before = try Row.fetchOne(db, sql: Self.revisionColumns + " WHERE r.note_id = ? AND r.id < ? AND r.kind = 'edit' ORDER BY r.id DESC LIMIT 1",
                                          arguments: [note, row["id"] as Int64])
            let visible = try before.flatMap { try Self.revision($0, floor) } != nil
            return RevisionResponse(revision: r, body: row["body"], previous: visible ? before?["body"] : nil)
        }
    }

    private static let revisionColumns = """
        SELECT r.*, o.at, json_extract(o.op, '$.clock') AS clock FROM revision r LEFT JOIN oplog o ON o.seq = r.seq
        """

    private static func revisionRow(note: String, id: Int64, _ db: Database) throws -> Row? {
        try id >= 0 ? Row.fetchOne(db, sql: revisionColumns + " WHERE r.note_id = ? AND r.rev = ?", arguments: [note, id])
            : Row.fetchOne(db, sql: revisionColumns + " WHERE r.note_id = ? AND r.id = ? AND r.rev IS NULL", arguments: [note, id == .min ? 0 : -id])
    }

    /// nil for one from before the caller could see the note.
    private static func revision(_ row: Row, _ floor: HistoryFloor) throws -> Revision? {
        guard let actor = Actor(row["actor"] as String), let kind = Revision.Kind(rawValue: row["kind"]) else { throw OpError.invalid("corrupt revision row") }
        let clock = (row["clock"] as String?).flatMap(HLC.init) ?? .zero
        guard floor.shows(row["seq"], clock) else { return nil }
        let received = Date(timeIntervalSince1970: Double(row["at"] as Int64? ?? 0) / 1000)
        return Revision(id: row["rev"] as Int64? ?? -(row["id"] as Int64), kind: kind, actor: actor, made: clock == .zero ? received : clock.date,
                        received: received, review: (row["review"] as String?).flatMap(Revision.Review.init), bytes: (row["body"] as String).utf8.count)
    }

    /// Checks the caller may read the note, and says since when.
    private func readableNote(_ id: UUID, as principal: Principal, _ db: Database) throws -> HistoryFloor {
        if case .agent(let policy, _) = principal {
            if policy.revoked { throw PullError.revoked }
            if policy.paused { throw PullError.agentPaused }
        }
        let ref = RecordRef(.note, id), scope = principal.scope, lookup = { (ref: RecordRef) in self.current(ref, db) }
        guard let note = lookup(ref), principal.mayRead(note, lookup: lookup),
              Placing.placements(of: ref, fields: note.fields, lookup: { lookup($0)?.fields }).allSatisfy(scope.contains)
        else { throw OpError.outOfScope }
        return scope.everything ? HistoryFloor() : try historyFloor(ref, scope: scope, db)
    }

    // MARK: Review

    /// Keeps or undoes one change to a note's text. Undoing merges the change in reverse into the text as it is now; where
    /// later changes overlap, the text stays as it is and the earlier version becomes a conflict copy.
    /// - Parameter floor: where the caller's view of the note's history begins. Undoing puts back earlier text, so that
    ///   must be text the caller may see too.
    func review(_ op: Op, _ note: RecordState, floor: HistoryFloor = HistoryFloor(), now: Date, _ db: Database) throws -> OpResult {
        let unchanged = Reducer.Outcome(state: note)
        guard !note.purged, case .review(let id, let decision) = op.kind else { return try commit(op, unchanged, isNew: false, now: now, db).result }
        let noteID = op.record.id.uuidString
        guard let row = try Self.revisionRow(note: noteID, id: id, db), try Self.revision(row, floor) != nil else { throw OpError.invalid("no such revision") }
        let isCopy = row["kind"] == Revision.Kind.conflict.rawValue
        guard let was = (row["review"] as String?).flatMap(Revision.Review.init) else { throw OpError.invalid("there's nothing to review in that revision") }

        var outcome = unchanged, becomes = was
        switch decision {
        case .keep:
            if was != .undone { becomes = .kept }
        case .undo:
            guard !isCopy else { throw OpError.invalid("a conflict copy can't be undone") }
            if was != .undone {
                func body(_ rev: Int64) throws -> String? {
                    try String.fetchOne(db, sql: "SELECT body FROM revision WHERE note_id = ? AND rev = ?", arguments: [noteID, rev])
                }
                guard let after = try body(id), let earlier = try body(id - 1),
                      try Self.revisionRow(note: noteID, id: id - 1, db).flatMap({ try Self.revision($0, floor) }) != nil else { throw OpError.invalid("the text before that change is gone") }
                outcome = try Reducer.reduce(op, note) { $0 == id ? after : $0 == id - 1 ? earlier : nil }
                becomes = outcome.conflicts > 0 ? .conflict : .undone
                if was == .conflict, becomes == .conflict { outcome = unchanged }   // that copy is there already
            }
        }
        if becomes != was {
            try db.execute(sql: "UPDATE revision SET review = ? WHERE id = ?", arguments: [becomes.rawValue, row["id"] as Int64])
            outcome.before["_review"] = .string(was.rawValue)
        }
        let conflictText = outcome.conflicts > 0 ? try String.fetchOne(db, sql: "SELECT body FROM revision WHERE note_id = ? AND rev = ?", arguments: [noteID, id - 1]) : nil
        return try commit(op, outcome, isNew: false, conflictText: conflictText, now: now, db).result
    }

    /// Puts how much is waiting for me on the note itself, so a list can show it.
    func countWaiting(_ note: inout RecordState, _ db: Database) throws {
        for (field, kind) in [(Schema.unreviewed, "edit"), (Schema.conflicts, "conflict")] {
            let n = try Int64.fetchOne(db, sql: "SELECT COUNT(*) FROM revision WHERE note_id = ? AND kind = ? AND review = 'unreviewed'",
                                       arguments: [note.ref.id.uuidString, kind]) ?? 0
            note.fields[field] = n > 0 ? .int(n) : nil
        }
    }

    // MARK: Sessions

    /// Makes the record of an agent's session when its first change arrives, so my devices can list and undo it.
    func noteSession(of actor: Actor, now: Date, _ db: Database) throws {
        guard case .agent(let agent, let session) = actor else { return }
        let ref = RecordRef.session(session, of: agent)
        guard try load(ref, db) == nil else { return }
        let fields: Fields = ["agent": .string(agent), "session": .string(session), "startedAt": .string(now.ISO8601Format())]
        let op = Op(actor: .system(job: "sessions"), record: ref, kind: .create(fields), clock: HLC(millis: UInt64(max(0, Self.millis(now))), counter: 0, node: "server"))
        _ = try commit(op, Reducer.reduce(op, nil) { _ in nil }, isNew: true, now: now, db)
    }

    /// Undoes everything an agent's session changed, newest first: each field only if it still has the value the
    /// session gave it, each thing it made unless I've made it mine, each edit of a note as `review` does. Every change
    /// is an op of mine in the log. What was left alone, and why, goes on the session's record.
    func undoSession(_ op: Op, _ record: RecordState, now: Date, _ db: Database) throws -> OpResult {
        guard case .undoSession(let session) = op.kind, let agent = record.fields["agent"]?.string,
              record.fields["session"]?.string == session, op.record == .session(session, of: agent) else { throw OpError.invalid("that isn't the session's record") }
        let theirs = Actor.agent(agent: agent, session: session).description
        let last = try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM oplog") ?? 0
        var undone: Int64 = 0, skipped: [String] = []
        func skip(_ ref: RecordRef, _ why: String) {
            let line = "\(ref) \(why)"
            if !skipped.contains(line) { skipped.append(line) }
        }
        /// Newer than whatever the record has, so it takes effect.
        func perform(_ kind: Op.Kind, on state: RecordState) throws {
            let top = max(op.clock, state.clocks.values.max() ?? .zero)
            let mine = Op(actor: op.actor, record: state.ref, kind: kind, clock: HLC(millis: top.millis, counter: top.counter &+ 1, node: op.clock.node))
            _ = try commit(mine, Reducer.reduce(mine, state) { _ in nil }, isNew: false, now: now, db)
            undone += 1
        }

        // Undone before, perhaps from another device at the same moment: only what the session did since is left to undo.
        var from: Int64 = 0
        for row in try Row.fetchAll(db, sql: "SELECT seq, op FROM oplog WHERE record_type = 'session' AND record_id = ? ORDER BY seq", arguments: [op.record.id.uuidString]) {
            if case .undoSession = try JSON.decode(Op.self, row["op"]).kind { from = row["seq"] }
        }
        let rows = try Row.fetchAll(db, sql: "SELECT seq, record_type, record_id, op, before FROM oplog WHERE session = ? AND actor = ? AND seq > ? AND seq <= ? ORDER BY seq DESC",
                                    arguments: [session, theirs, from, last])
        if rows.isEmpty, from > 0 { return try commit(op, Reducer.Outcome(state: record), isNew: false, now: now, db).result }
        for row in rows {
            let done = try JSON.decode(Op.self, row["op"]), before = try JSON.decode(Fields.self, row["before"]), seq: Int64 = row["seq"]
            guard let state = try load(done.record, db), !state.purged else { continue }   // gone for good: nothing to undo
            switch done.kind {
            case .create:
                guard !state.deleted else { continue }
                if try isMine(state, notBy: theirs, after: seq, upTo: last, db) { skip(done.record, "changed since") } else { try perform(.delete, on: state) }
            case .set(let fields):
                let still = before.filter { key, _ in (state.fields[key] ?? .null) == (fields[key] ?? .null) }
                if still.count < before.count { skip(done.record, "changed since") }
                if !still.isEmpty { try perform(.set(still), on: state) }
            case .delete:
                guard before[Schema.deleted] != nil, state.deleted else { continue }
                try perform(.restore, on: state)
            case .noteEdit:
                // Its version set aside, when it clashed: with the session undone, there's nothing left to deal with.
                func dropCopy() throws {
                    guard let copy = try Int64.fetchOne(db, sql: "SELECT id FROM revision WHERE seq = ? AND note_id = ? AND kind = 'conflict' AND review = 'unreviewed'",
                                                        arguments: [seq, done.record.id.uuidString]), let note = try load(done.record, db) else { return }
                    let drop = Op(actor: op.actor, record: done.record, kind: .review(revision: -copy, decision: .keep), clock: op.clock)
                    _ = try review(drop, note, now: now, db)
                }
                try dropCopy()
                guard let state = try load(done.record, db), let rev = try Row.fetchOne(db, sql: "SELECT rev, review FROM revision WHERE seq = ? AND note_id = ? AND kind = 'edit'",
                                                 arguments: [seq, done.record.id.uuidString]) else { continue }
                switch (rev["review"] as String?).flatMap(Revision.Review.init) {
                case .unreviewed:
                    let undo = Op(actor: op.actor, record: done.record, kind: .review(revision: rev["rev"], decision: .undo), clock: op.clock)
                    if case .merged = try review(undo, state, now: now, db) { skip(done.record, "conflicts with later changes") } else { undone += 1 }
                case .kept: skip(done.record, "kept")
                case .conflict: skip(done.record, "conflicts with later changes")
                case .undone, nil: continue
                }
            default: continue
            }
        }

        var outcome = try Reducer.reduce(op, record) { _ in nil }
        outcome.state.fields["undone"] = .int(undone)
        outcome.state.fields["skipped"] = skipped.isEmpty ? nil : .array(skipped.prefix(200).map { .string($0) })
        return try commit(op, outcome, isNew: false, now: now, db).result
    }

    /// Whether something a session made has been added, kept or changed by anyone else since, or holds something that
    /// isn't the session's own.
    private func isMine(_ state: RecordState, notBy theirs: String, after seq: Int64, upTo last: Int64, _ db: Database) throws -> Bool {
        let ref = state.ref
        // Undoing one of its edits to it isn't making it mine.
        let touched = try Bool.fetchOne(db, sql: """
            SELECT EXISTS (SELECT 1 FROM oplog WHERE record_type = ? AND record_id = ? AND seq > ? AND seq <= ? AND actor != ? AND before != '{}'
                AND COALESCE(json_extract(op, '$.kind.review.decision'), '') != 'undo')
            """, arguments: [ref.type.rawValue, ref.id.uuidString, seq, last, theirs]) ?? false
        if touched { return true }
        let id = ref.id.uuidString.lowercased(), text = ref.description.lowercased()
        return try Bool.fetchOne(db, sql: """
            SELECT EXISTS (SELECT 1 FROM record WHERE deleted = 0 AND created_by != ? AND
                (lower(json_extract(fields, '$.project')) = ? OR lower(json_extract(fields, '$.heading')) = ? OR lower(json_extract(fields, '$.owner')) = ?
                 OR lower(json_extract(fields, '$.from')) = ? OR lower(json_extract(fields, '$.to')) = ?))
            """, arguments: [theirs, id, id, text, text, text]) ?? false
    }

    // MARK: Duplicates

    /// A model that times out tries again: the same suggestion from the same session within ten minutes is the first one.
    func refuseRepeat(_ op: Op, now: Date, _ db: Database) throws {
        guard op.actor.isAgent, op.record.type == .todo, case .create(let fields) = op.kind else { return }
        let recent = try Row.fetchAll(db, sql: "SELECT record_id, op FROM oplog WHERE session = ? AND actor = ? AND record_type = 'todo' AND at > ?",
                                      arguments: [op.actor.sessionID, op.actor.description, Self.millis(now) - 600_000])
        for row in recent {
            if case .create(fields) = try JSON.decode(Op.self, row["op"]).kind, let first = UUID(uuidString: row["record_id"]) { throw OpError.duplicate(first) }
        }
    }

    // MARK: Compacting

    /// Thins out my own old revisions: after a day the last of each hour stays, after 30 days the last of each day
    /// (UTC). Never an agent's revision or a conflict copy, nor the one just before either, which undoing and comparing
    /// need, nor a note's first and latest. The texts also leave the op log. Returns how many went.
    ///
    /// What's younger than a day is never touched, so an agent that read a note in that time can still name what it read as
    /// the base of its edit. Devices send the base's text itself.
    @discardableResult
    public func compactRevisions(now: Date = Date()) throws -> Int {
        let hour: Int64 = 3_600_000, day = 24 * hour, at = Self.millis(now)
        return try db.write { db in
            var gone = 0
            // Only the notes with something old enough to go.
            let notes = try String.fetchAll(db, sql: """
                SELECT DISTINCT r.note_id FROM revision r JOIN oplog o ON o.seq = r.seq
                WHERE r.kind = 'edit' AND r.rev > 0 AND r.review IS NULL AND r.actor NOT LIKE 'agent/%' AND o.at < ?
                """, arguments: [at - day])
            for note in notes {
                let rows = try Row.fetchAll(db, sql: """
                    SELECT r.id, r.rev, r.kind, r.review, r.actor, r.seq, o.at FROM revision r LEFT JOIN oplog o ON o.seq = r.seq WHERE r.note_id = ? ORDER BY r.id
                    """, arguments: [note])
                let edits = rows.indices.filter { rows[$0]["kind"] == "edit" }
                for (n, i) in edits.enumerated().dropFirst().dropLast() {
                    let row = rows[i]
                    guard (row["review"] as String?) == nil, !(row["actor"] as String).hasPrefix("agent/"), let made = row["at"] as Int64?, at - made > day else { continue }
                    let next = rows[edits[n + 1]]
                    // The next is an agent's, or a conflict copy came right after it.
                    if (next["review"] as String?) != nil || (next["actor"] as String).hasPrefix("agent/") || edits[n + 1] != i + 1 { continue }
                    let bucket = at - made > 30 * day ? day : hour
                    guard let later = next["at"] as Int64?, later / bucket == made / bucket else { continue }   // the last of its hour or day
                    try db.execute(sql: "DELETE FROM revision WHERE id = ?", arguments: [row["id"] as Int64])
                    let seq: Int64 = row["seq"]
                    if let logged = try Row.fetchOne(db, sql: "SELECT op, before FROM oplog WHERE seq = ?", arguments: [seq]) {
                        var before = try JSON.decode(Fields.self, logged["before"])
                        if before[Schema.body] != nil { before[Schema.body] = .null }
                        try db.execute(sql: "UPDATE oplog SET op = ?, before = ? WHERE seq = ?",
                                       arguments: [JSON.encode(JSON.decode(Op.self, logged["op"]).redacted), JSON.encode(before), seq])
                    }
                    gone += 1
                }
            }
            return gone
        }
    }
}
