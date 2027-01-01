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
            let visible = try before.map { try carried($0, floor, db) } ?? false
            return RevisionResponse(revision: r, body: row["body"], previous: visible ? before?["body"] : nil)
        }
    }

    private static let revisionColumns = """
        SELECT r.*, o.at, json_extract(o.op, '$.clock') AS clock FROM revision r LEFT JOIN oplog o ON o.seq = r.seq
        """

    static func revisionRow(note: String, id: Int64, _ db: Database) throws -> Row? {
        try id >= 0 ? Row.fetchOne(db, sql: revisionColumns + " WHERE r.note_id = ? AND r.rev = ?", arguments: [note, id])
            : Row.fetchOne(db, sql: revisionColumns + " WHERE r.note_id = ? AND r.id = ? AND r.rev IS NULL", arguments: [note, id == .min ? 0 : -id])
    }

    /// nil for one from before the caller could see the note.
    static func revision(_ row: Row, _ floor: HistoryFloor) throws -> Revision? {
        guard let actor = Actor(row["actor"] as String), let kind = Revision.Kind(rawValue: row["kind"]) else { throw OpError.invalid("corrupt revision row") }
        let clock = (row["clock"] as String?).flatMap(HLC.init) ?? .zero
        guard floor.shows(row["seq"], clock) else { return nil }
        let received = Date(timeIntervalSince1970: Double(row["at"] as Int64? ?? 0) / 1000)
        return Revision(id: row["rev"] as Int64? ?? -(row["id"] as Int64), kind: kind, actor: actor, made: clock == .zero ? received : clock.date,
                        received: received, review: (row["review"] as String?).flatMap(Revision.Review.init), bytes: (row["body"] as String).utf8.count)
    }

    /// Whether the caller could see an edit's text as the note's own, though maybe not who wrote it or when: the note had it
    /// when it came into view, or since.
    private func carried(_ row: Row, _ floor: HistoryFloor, _ db: Database) throws -> Bool {
        let seq: Int64 = row["seq"]
        // From the op log, which keeps that the text changed when the revision itself has been thinned out.
        return try seq >= floor.seq || !(Bool.fetchOne(db, sql: """
            SELECT EXISTS (SELECT 1 FROM oplog WHERE record_type = 'note' AND record_id = ? AND seq > ? AND seq < ? AND json_type(before, '$.body') IS NOT NULL)
            """, arguments: [row["note_id"] as String, seq, floor.seq]) ?? true)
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
    func review(_ op: Op, _ note: RecordState, floor: HistoryFloor = HistoryFloor(), undoing: Actor? = nil, now: Date, _ db: Database) throws -> OpResult {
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
                      try Self.revisionRow(note: noteID, id: id - 1, db).map({ try carried($0, floor, db) }) == true else { throw OpError.invalid("the text before that change is gone") }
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
        return try commit(op, outcome, isNew: false, conflictText: conflictText, undoing: undoing, now: now, db).result
    }

    /// Puts how much is waiting for me on the note itself, so a list can show it.
    static func countWaiting(_ note: inout RecordState, _ db: Database) throws {
        for (field, kind) in [(Schema.unreviewed, "edit"), (Schema.conflicts, "conflict")] {
            let n = try Int64.fetchOne(db, sql: "SELECT COUNT(*) FROM revision WHERE note_id = ? AND kind = ? AND review = 'unreviewed'",
                                       arguments: [note.ref.id.uuidString, kind]) ?? 0
            note.fields[field] = n > 0 ? .int(n) : nil
        }
    }

    // MARK: Sessions

    /// The session an agent that names none is given.
    public static let noSession = "default"
    /// How long an agent may be quiet before what it does next is another session.
    static let sessionIdle: TimeInterval = 30 * 60

    /// Who the caller's changes are recorded as. An agent that names no session goes on with the one it was given last,
    /// or after half an hour of changing nothing starts another, so that undoing one never undoes all it ever did.
    func currentSession(of principal: Principal, now: Date, _ db: Database) throws -> Principal {
        guard case .agent(let policy, Self.noSession) = principal else { return principal }
        let prefix = Actor.agent(agent: policy.name, session: Self.noSession + "-").description, at = Self.millis(now)
        let last = try String.fetchOne(db, sql: """
            SELECT session FROM oplog WHERE actor LIKE 'agent/%' AND at > ? AND at <= ? AND substr(actor, 1, length(?)) = ? ORDER BY at DESC, seq DESC LIMIT 1
            """, arguments: [at - Int64(Self.sessionIdle * 1000), at, prefix, prefix])
        // Once I've undone it, it's over.
        if let last, try load(.session(last, of: policy.name), db)?.fields["undoneAt"] == nil { return .agent(policy, session: last) }
        return .agent(policy, session: "\(Self.noSession)-\(at)")
    }

    /// Whether anyone but this agent and the server's own jobs has changed a record, which undoing its work would take along.
    private func changed(_ ref: RecordRef, byOthersThan agent: String, _ db: Database) throws -> Bool {
        let its = Actor.agent(agent: agent, session: "").description
        return try Bool.fetchOne(db, sql: """
            SELECT EXISTS (SELECT 1 FROM oplog WHERE record_type = ? AND record_id = ? AND before != '{}' AND actor NOT LIKE 'system/%' AND substr(actor, 1, length(?)) != ?)
            """, arguments: [ref.type.rawValue, ref.id.uuidString, its, its]) ?? false
    }

    /// Whether I've changed a record since it was made.
    func isChangedByMe(_ ref: RecordRef, _ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM oplog WHERE record_type = ? AND record_id = ? AND before != '{}' AND actor LIKE 'user/%')",
                          arguments: [ref.type.rawValue, ref.id.uuidString]) ?? false
    }

    /// Whether I've changed a note's title or text myself, or tried to and had mine kept as a conflict copy. Undoing what
    /// an agent did isn't writing in it.
    func isWrittenInByMe(_ note: RecordRef, _ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: """
            SELECT EXISTS (SELECT 1 FROM oplog o WHERE record_type = ? AND record_id = ? AND actor LIKE 'user/%' AND COALESCE(session, '') NOT LIKE 'undo/%'
                AND json_type(op, '$.kind.review') IS NULL
                AND (json_type(before, '$.title') IS NOT NULL OR json_type(before, '$.body') IS NOT NULL
                     OR EXISTS (SELECT 1 FROM revision r WHERE r.note_id = o.record_id AND r.seq = o.seq AND r.kind = 'conflict')))
            """, arguments: [note.type.rawValue, note.id.uuidString]) ?? false
    }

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
    ///
    /// Where a later session of the same agent went on from what this one did, that stays, whole: taking the first
    /// session's part out from under it would leave text nobody wrote. Undoing the later one first lets this one be
    /// undone after it, so nothing about it is settled here: its edits still wait for me, and no copy is made.
    func undoSession(_ op: Op, _ record: RecordState, now: Date, _ db: Database) throws -> OpResult {
        guard case .undoSession(let session) = op.kind, let agent = record.fields["agent"]?.string,
              record.fields["session"]?.string == session, op.record == .session(session, of: agent) else { throw OpError.invalid("that isn't the session's record") }
        let its = Actor.agent(agent: agent, session: session), theirs = its.description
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
            _ = try commit(mine, Reducer.reduce(mine, state) { _ in nil }, isNew: false, undoing: its, now: now, db)
            undone += 1
        }

        // Undone before, perhaps from another device at the same moment: what the session did since is left to undo, and
        // what a later session was in the way of.
        var from: Int64 = 0
        for row in try Row.fetchAll(db, sql: "SELECT seq, op FROM oplog WHERE record_type = 'session' AND record_id = ? ORDER BY seq", arguments: [op.record.id.uuidString]) {
            if case .undoSession = try JSON.decode(Op.self, row["op"]).kind { from = row["seq"] }
        }
        var waiting: Set<String> = []
        if from > 0, case .array(let lines)? = record.fields["skipped"] {
            waiting = Set(lines.compactMap(\.string).filter { $0.hasSuffix(" " + Self.builtOn) }.map { String($0.dropLast(Self.builtOn.count + 1)) })
        }
        let rows = try Row.fetchAll(db, sql: "SELECT seq, record_type, record_id, op, before FROM oplog WHERE session = ? AND actor = ? AND seq <= ? ORDER BY seq DESC",
                                    arguments: [session, theirs, last]).filter { row in
            guard row["seq"] <= from, !waiting.isEmpty else { return row["seq"] > from }
            return waiting.contains("\(row["record_type"] as String)/\((row["record_id"] as String).lowercased())")
        }
        if rows.isEmpty, from > 0 { return try commit(op, Reducer.Outcome(state: record), isNew: false, now: now, db).result }
        var textsDone: Set<RecordRef> = []
        for row in rows {
            let done = try JSON.decode(Op.self, row["op"]), before = try JSON.decode(Fields.self, row["before"]), seq: Int64 = row["seq"]
            guard let state = try load(done.record, db), !state.purged else { continue }   // gone for good: nothing to undo
            switch done.kind {
            // Brought back is as good as made: the next copy of a repeating to-do that was there before.
            case .create, .restore:
                guard !state.deleted, done.kind != .restore || before[Schema.deleted] != nil else { continue }
                switch try whoseNow(state, madeBy: its, at: seq, upTo: last, db) {
                case .theirs: try perform(.delete, on: state)
                case .builtOn: skip(done.record, Self.builtOn)
                case .mine: skip(done.record, "changed since")
                }
            case .set(let fields):
                // What's back already needs nothing.
                let changed = before.filter { key, old in (state.fields[key] ?? .null) != old }
                let still = try changed.filter { key, _ in
                    // The second time round, it may be I who wrote the same since.
                    try (state.fields[key] ?? .null) == (fields[key] ?? .null) && (seq > from || isAsLeft(key, of: done.record, after: from, upTo: last, by: its, db))
                }
                for key in changed.keys.sorted() where still[key] == nil {
                    let by = try wroteLast(key, of: done.record, after: seq, upTo: last, but: its, db)
                    skip(done.record, by?.agentName == agent ? Self.builtOn : "changed since")
                }
                if !still.isEmpty { try perform(.set(still), on: state) }
            case .delete:
                guard seq > from, before[Schema.deleted] != nil, state.deleted else { continue }
                // Put back since, and deleted again by someone else.
                guard try wroteLast(Schema.deleted, of: done.record, after: seq, upTo: last, but: its, db) == nil else { skip(done.record, "changed since"); continue }
                try perform(.restore, on: state)
            case .noteEdit:
                guard textsDone.insert(done.record).inserted else { continue }
                let edits = try rows.filter { $0["record_id"] == done.record.id.uuidString && $0["record_type"] == done.record.type.rawValue }
                    .filter { if case .noteEdit = try JSON.decode(Op.self, $0["op"]).kind { true } else { false } }.map { $0["seq"] as Int64 }
                let (count, why) = try undoEdits(edits, of: state, by: its, op, now: now, db)
                undone += count
                for w in why { skip(done.record, w) }
            default: continue
            }
        }

        var outcome = try Reducer.reduce(op, record) { _ in nil }
        outcome.state.fields["undone"] = .int(undone)
        outcome.state.fields["skipped"] = skipped.isEmpty ? nil : .array(skipped.prefix(200).map { .string($0) })
        return try commit(op, outcome, isNew: false, now: now, db).result
    }

    /// Why something is left when its session is undone: undo the later session first, then this one again.
    static let builtOn = "built on by a later session"

    /// Undoes a session's edits of one note's text, newest first. Returns how many, and why any were left.
    /// - Parameter seqs: the session's changes to the note, newest first.
    private func undoEdits(_ seqs: [Int64], of note: RecordState, by its: Actor, _ op: Op, now: Date, _ db: Database) throws -> (undone: Int64, why: [String]) {
        guard let first = seqs.last else { return (0, []) }
        // A later session's edits since this one first wrote here, which undoing that session would undo. One I kept, or
        // that can't be undone any more, is like a change of mine.
        let isBuiltOn = try Row.fetchAll(db, sql: """
            SELECT actor FROM revision WHERE note_id = ? AND seq > ? AND kind = 'edit' AND actor LIKE 'agent/%' AND review = 'unreviewed'
            """, arguments: [note.ref.id.uuidString, first]).contains {
                guard let actor = Actor($0["actor"] as String) else { return false }
                return actor.agentName == its.agentName && actor != its
            }
        var undone: Int64 = 0, why: [String] = [], conflicted = false
        try db.inSavepoint {
            for seq in seqs {
                // Its version set aside, when it clashed: with the session undone, there's nothing left to deal with.
                if let copy = try Int64.fetchOne(db, sql: "SELECT id FROM revision WHERE seq = ? AND note_id = ? AND kind = 'conflict' AND review = 'unreviewed'",
                                                 arguments: [seq, note.ref.id.uuidString]), let current = try load(note.ref, db) {
                    _ = try review(Op(actor: op.actor, record: note.ref, kind: .review(revision: -copy, decision: .keep), clock: op.clock), current, undoing: its, now: now, db)
                }
                guard let current = try load(note.ref, db), let rev = try Row.fetchOne(db, sql: "SELECT rev, review FROM revision WHERE seq = ? AND note_id = ? AND kind = 'edit'",
                                                                                   arguments: [seq, note.ref.id.uuidString]) else { continue }
                switch (rev["review"] as String?).flatMap(Revision.Review.init) {
                case .unreviewed:
                    let undo = Op(actor: op.actor, record: note.ref, kind: .review(revision: rev["rev"], decision: .undo), clock: op.clock)
                    if case .merged = try review(undo, current, undoing: its, now: now, db) {
                        conflicted = true
                        why.append("conflicts with later changes")
                    } else { undone += 1 }
                case .kept: why.append("kept")
                case .conflict: why.append("conflicts with later changes")
                case .undone, nil: continue
                }
            }
            return conflicted && isBuiltOn ? .rollback : .commit
        }
        return conflicted && isBuiltOn ? (0, [Self.builtOn]) : (undone, why)
    }

    /// Who else wrote a field last, after a change of a session's.
    private func wroteLast(_ key: String, of ref: RecordRef, after seq: Int64, upTo last: Int64, but its: Actor, _ db: Database) throws -> Actor? {
        try String.fetchOne(db, sql: """
            SELECT actor FROM oplog WHERE record_type = ? AND record_id = ? AND seq > ? AND seq <= ? AND json_type(before, ?) IS NOT NULL
                AND actor != ? AND COALESCE(session, '') NOT LIKE 'undo/%' ORDER BY seq DESC LIMIT 1
            """, arguments: [ref.type.rawValue, ref.id.uuidString, seq, last, "$.\"\(key)\"", its.description]).flatMap { Actor($0) }
    }

    /// Whether nobody else has written a field after a session was undone, or what they wrote has been undone too.
    private func isAsLeft(_ key: String, of ref: RecordRef, after seq: Int64, upTo last: Int64, by its: Actor, _ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: """
            SELECT COALESCE(session, '') LIKE 'undo/%' FROM oplog WHERE record_type = ? AND record_id = ? AND seq > ? AND seq <= ?
                AND json_type(before, ?) IS NOT NULL AND actor != ? ORDER BY seq DESC LIMIT 1
            """, arguments: [ref.type.rawValue, ref.id.uuidString, seq, last, "$.\"\(key)\"", its.description]) ?? true
    }

    private enum Whose { case theirs, builtOn, mine }

    /// Whether something a session made has been added, kept or changed by anyone else since, or holds something that
    /// isn't the session's own; and whether that was only the same agent, in a later session that hasn't been undone.
    private func whoseNow(_ state: RecordState, madeBy its: Actor, at seq: Int64, upTo last: Int64, _ db: Database) throws -> Whose {
        let ref = state.ref
        var isBuiltOn = false
        // Undoing one of its edits to it isn't making it mine, nor is undoing another session.
        let since = try Row.fetchCursor(db, sql: """
            SELECT seq, actor, op, before FROM oplog WHERE record_type = ? AND record_id = ? AND seq > ? AND seq <= ? AND actor != ? AND before != '{}'
                AND COALESCE(json_extract(op, '$.kind.review.decision'), '') != 'undo' AND COALESCE(session, '') NOT LIKE 'undo/%'
            """, arguments: [ref.type.rawValue, ref.id.uuidString, seq, last, its.description])
        while let row = try since.next() {
            guard Actor(row["actor"] as String)?.agentName == its.agentName else { return .mine }
            // Another session's, unless it was undone.
            switch try JSON.decode(Op.self, row["op"]).kind {
            case .set(let fields):
                let before = try JSON.decode(Fields.self, row["before"])
                if before.contains(where: { key, old in old != (fields[key] ?? .null) && (state.fields[key] ?? .null) == (fields[key] ?? .null) }) { isBuiltOn = true }
            case .noteEdit:
                let review = try String.fetchOne(db, sql: "SELECT review FROM revision WHERE seq = ? AND note_id = ? AND kind = 'edit'", arguments: [row["seq"] as Int64, ref.id.uuidString])
                switch review.flatMap(Revision.Review.init) {
                case .unreviewed: isBuiltOn = true
                case .kept, .conflict: return .mine
                case .undone, nil: break
                }
            default: break
            }
        }
        let holds = try String.fetchAll(db, sql: "SELECT DISTINCT created_by FROM record WHERE \(Self.refersTo) AND deleted = 0 AND created_by != ?",
                                        arguments: Self.referenceArguments(ref) + [its.description])
        if holds.contains(where: { Actor($0)?.agentName != its.agentName }) { return .mine }
        // What's left of its own, which goes before what it's in, was left for a reason: I've changed it, or a later session has.
        for row in try Row.fetchAll(db, sql: "SELECT type, id FROM record WHERE \(Self.refersTo) AND deleted = 0 AND created_by = ?",
                                    arguments: Self.referenceArguments(ref) + [its.description]) {
            guard let type = RecordType(rawValue: row["type"]), let id = UUID(uuidString: row["id"]), let agent = its.agentName else { continue }
            if try changed(RecordRef(type, id), byOthersThan: agent, db) { return .mine }
            isBuiltOn = true
        }
        return isBuiltOn || !holds.isEmpty ? .builtOn : .theirs
    }

    // MARK: Duplicates

    /// A model that times out tries again: the same to-do or note from the same session within ten minutes is the first one.
    func refuseRepeat(_ op: Op, now: Date, _ db: Database) throws {
        guard op.actor.isAgent, [.todo, .note, .project].contains(op.record.type), case .create(let fields) = op.kind else { return }
        let recent = try Row.fetchAll(db, sql: "SELECT record_id, op FROM oplog WHERE session = ? AND actor = ? AND record_type = ? AND at > ?",
                                      arguments: [op.actor.sessionID, op.actor.description, op.record.type.rawValue, Self.millis(now) - 600_000])
        for row in recent {
            guard case .create(var earlier) = try JSON.decode(Op.self, row["op"]).kind else { continue }
            earlier["sortKey"] = nil   // the server's: see placedLast
            if earlier == fields, let first = UUID(uuidString: row["record_id"]) { throw OpError.duplicate(first) }
        }
    }

    /// Two agents that heard the same thing at the same moment: neither had the other's to-do when it looked. The same
    /// title in the same list, still open, from another agent within ten minutes, is that one, if this agent may read it.
    func refuseSameFromAnother(_ op: Op, as principal: Principal, now: Date, _ db: Database) throws {
        guard case .agent(let policy, _) = principal, op.record.type == .todo, case .create(let f) = op.kind, let title = Self.plain(f["title"]) else { return }
        let recent = try String.fetchAll(db, sql: "SELECT record_id FROM oplog WHERE actor LIKE 'agent/%' AND at > ? AND record_type = 'todo' AND json_type(op, '$.kind.create') IS NOT NULL",
                                         arguments: [Self.millis(now) - 600_000])
        let lookup = { (ref: RecordRef) in self.current(ref, db)?.fields }, places = Set(Placing.placements(of: op.record, fields: f, lookup: lookup))
        for id in recent.compactMap(UUID.init(uuidString:)) {
            guard let there = try load(RecordRef(.todo, id), db), let other = there.createdBy.agentName, other != policy.name, !there.deleted,
                  ["open", "suggested"].contains(there.fields["state"]?.string), Self.plain(there.fields["title"]) == title,
                  // One that says more is another, or would lose what it says.
                  SameTodo.adds(f, to: there.fields).isEmpty,
                  // By a heading or not, it's the project that counts. `f` has been found to be in scope, and so is this then.
                  Set(Placing.placements(of: there.ref, fields: there.fields, lookup: lookup)) == places,
                  // Flagging it still tells me, unless the other did.
                  f["needsYou"] != true || there.fields["needsYou"] == true,
                  principal.mayRead(there, lookup: { self.current($0, db) }) else { continue }
            throw OpError.duplicate(id)
        }
    }

    private static func plain(_ title: Value?) -> String? {
        title?.string.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.flatMap { $0.isEmpty ? nil : $0 }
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
        var gone = 0, after = ""
        while true {
            // A note's first and latest always stay.
            let notes = try db.read { db in
                try String.fetchAll(db, sql: "SELECT note_id FROM revision WHERE note_id > ? GROUP BY note_id HAVING COUNT(*) > 2 ORDER BY note_id LIMIT 200", arguments: [after])
            }
            guard let last = notes.last else { return gone }
            after = last
            var rest = notes[...]
            while !rest.isEmpty {
                try db.write { db in
                    let start = ContinuousClock.now
                    func isTimeUp() -> Bool { ContinuousClock.now - start >= Self.stepTime }
                    repeat {
                        let (count, isDone) = try compact(rest.first!, now: now, isTimeUp: isTimeUp, db)
                        gone += count
                        if isDone { rest.removeFirst() }
                    } while !rest.isEmpty && !isTimeUp()
                }
            }
        }
    }

    /// Thins out one note's revisions, or some of them when time is up: what's left is found again.
    private func compact(_ note: String, now: Date, isTimeUp: () -> Bool, _ db: Database) throws -> (gone: Int, isDone: Bool) {
        let hour: Int64 = 3_600_000, day = 24 * hour, at = Self.millis(now)
        var gone = 0
        let rows = try Row.fetchAll(db, sql: """
            SELECT r.id, r.kind, r.review, r.actor, r.seq, o.at FROM revision r LEFT JOIN oplog o ON o.seq = r.seq WHERE r.note_id = ? ORDER BY r.id
            """, arguments: [note])
        let edits = rows.indices.filter { rows[$0]["kind"] == "edit" }
        // What a backup had when it was restored: a device that comes back later sends its text to be merged from that.
        let restored = try Set(Int64.fetchAll(db, sql: "SELECT after FROM restored").compactMap { after in
            edits.last { (rows[$0]["seq"] as Int64) <= after }.map { rows[$0]["id"] as Int64 }
        })
        for (n, i) in edits.enumerated().dropFirst().dropLast() {
            let row = rows[i]
            if restored.contains(row["id"]) { continue }
            guard (row["review"] as String?) == nil, !(row["actor"] as String).hasPrefix("agent/"), let made = row["at"] as Int64?, at - made > day else { continue }
            let next = rows[edits[n + 1]]
            // The next is an agent's, or a conflict copy came right after it.
            if (next["review"] as String?) != nil || (next["actor"] as String).hasPrefix("agent/") || edits[n + 1] != i + 1 { continue }
            let bucket = at - made > 30 * day ? day : hour
            guard let later = next["at"] as Int64?, later / bucket == made / bucket else { continue }   // the last of its hour or day
            if gone > 0, isTimeUp() { return (gone, false) }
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
        return (gone, true)
    }
}
