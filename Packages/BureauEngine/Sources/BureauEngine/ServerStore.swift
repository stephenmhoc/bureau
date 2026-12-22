import BureauCore
import Foundation
import GRDB

/// Who is calling the server. Fixed by the key that sealed the request, never by anything in the request body.
public enum Principal: Sendable {
    case device(name: String, scope: Scope)
    case agent(AgentPolicy, session: String)
    case system(job: String)

    var scope: Scope {
        switch self {
        case .device(_, let scope): scope
        case .agent(let policy, _): policy.scope
        case .system: .all
        }
    }

    var actor: Actor {
        switch self {
        case .device(let name, _): .user(device: name)
        case .agent(let policy, let session): .agent(agent: policy.name, session: session)
        case .system(let job): .system(job: job)
        }
    }

    func owns(_ actor: Actor) -> Bool { self.actor == actor }

    /// Whether the caller may see a record at all, before scope. An attachment or a link needs what it belongs to.
    /// - Parameter lookup: another record as it is now, or nil if it's missing or purged.
    func mayRead(_ state: RecordState, lookup: (RecordRef) -> RecordState?, depth: Int = 0) -> Bool {
        let wholeLibrary = Placing.wholeLibraryTypes.contains(state.ref.type)
        switch self {
        case .system:
            return true
        case .device(_, let scope):
            return !wholeLibrary || scope.everything
        case .agent(let policy, _):
            if wholeLibrary { return false }
            let p = policy.permissions
            switch state.ref.type {
            case .area, .project, .heading, .todo:
                return p.contains(.readTodos)
            case .note:
                // Whether a purged note was in the journal is gone.
                if state.purged { return p.contains(.readJournal) && p.contains(.readNotes) }
                let journal = [NoteKind.journal.rawValue, NoteKind.nightlyNote.rawValue].contains(state.fields["kind"]?.string ?? "")
                return p.contains(journal ? .readJournal : .readNotes)
            default:
                let keys = state.ref.type == .link ? ["from", "to"] : ["owner"]
                return depth < 4 && keys.allSatisfy { key in
                    state.fields[key]?.string.flatMap(Schema.parseRef).flatMap(lookup)
                        .map { mayRead($0, lookup: lookup, depth: depth + 1) } ?? false
                }
            }
        }
    }

    /// Whether the caller may ever have been sent a record of this type, and so could need to be told to drop one.
    func mayHold(_ type: RecordType) -> Bool {
        let wholeLibrary = Placing.wholeLibraryTypes.contains(type)
        switch self {
        case .system: return true
        case .device(_, let scope): return !wholeLibrary || scope.everything
        case .agent(let policy, _):
            let p = policy.permissions, notes = p.contains(.readNotes) || p.contains(.readJournal)
            switch type {
            case .area, .project, .heading, .todo: return p.contains(.readTodos)
            case .note: return notes
            default: return !wholeLibrary && (notes || p.contains(.readTodos))
            }
        }
    }
}

public enum PullError: Error, Equatable {
    case agentPaused
    case revoked
}

/// The server's database: the record of truth, the op log, and every note revision.
public final class ServerStore: Sendable {
    public let db: DatabaseQueue
    /// Whose day it is while Settings names no time zone.
    let fallbackZone: TimeZone?

    public init(path: String? = nil, timeZone: TimeZone? = nil) throws {
        fallbackZone = timeZone
        var config = Configuration()
        config.foreignKeysEnabled = true
        // `BureauServer admin …` and the backup job open the same file from other processes; wait for their locks.
        config.busyMode = .timeout(10)
        db = if let path { try DatabaseQueue(path: path, configuration: config) } else { try DatabaseQueue(configuration: config) }
        try Self.migrator.migrate(db)
        try catchUp()
    }

    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE record (
                    type TEXT NOT NULL,
                    id TEXT NOT NULL,
                    fields TEXT NOT NULL,
                    clocks TEXT NOT NULL,
                    deleted INTEGER NOT NULL DEFAULT 0,
                    created_by TEXT NOT NULL,
                    updated_by TEXT NOT NULL,
                    seq INTEGER NOT NULL,
                    PRIMARY KEY (type, id)
                ) WITHOUT ROWID;
                CREATE INDEX record_seq ON record(seq, type, id);

                -- Every applied op, in order. `before` holds the values it replaced, which is what undo restores.
                CREATE TABLE oplog (
                    seq INTEGER PRIMARY KEY,
                    op_id TEXT NOT NULL UNIQUE,
                    actor TEXT NOT NULL,
                    session TEXT,
                    record_type TEXT NOT NULL,
                    record_id TEXT NOT NULL,
                    op TEXT NOT NULL,
                    before TEXT NOT NULL,
                    result TEXT NOT NULL,
                    at INTEGER NOT NULL
                );
                CREATE INDEX oplog_record ON oplog(record_type, record_id);
                CREATE INDEX oplog_session ON oplog(session) WHERE session IS NOT NULL;

                -- Outcomes of ops, so a retried op gets the same answer. Only its sender can see it.
                CREATE TABLE op_result (op_id TEXT PRIMARY KEY, actor TEXT NOT NULL, result TEXT NOT NULL) WITHOUT ROWID;

                -- Full note bodies. `rev` is null for a conflict copy: the incoming text kept whole when a merge couldn't use it.
                CREATE TABLE revision (
                    id INTEGER PRIMARY KEY,
                    note_id TEXT NOT NULL,
                    rev INTEGER,
                    kind TEXT NOT NULL CHECK (kind IN ('edit', 'conflict')),
                    body TEXT NOT NULL,
                    actor TEXT NOT NULL,
                    seq INTEGER NOT NULL
                );
                CREATE UNIQUE INDEX revision_note_rev ON revision(note_id, rev) WHERE rev IS NOT NULL;
                """)
        }
        m.registerMigration("v2 blobs") { db in
            try db.execute(sql: """
                -- Encrypted images and files: the bytes are in files named by id. `unused_since` is when the daily tidy
                -- first found no attachment naming it. `removed_at` tells the backups to drop their copy too.
                CREATE TABLE blob (
                    id TEXT PRIMARY KEY,
                    bytes INTEGER NOT NULL,
                    stored_at INTEGER NOT NULL,
                    unused_since INTEGER,
                    removed_at INTEGER
                ) WITHOUT ROWID;
                -- Attachments that nothing written mentions, and since when.
                CREATE TABLE unused_attachment (id TEXT PRIMARY KEY, since INTEGER NOT NULL) WITHOUT ROWID;
                """)
        }
        m.registerMigration("v3 review") { db in
            try db.execute(sql: """
                -- What I made of an agent's change or a conflict copy: unreviewed, kept, undone or conflict. Null for mine.
                ALTER TABLE revision ADD COLUMN review TEXT;
                UPDATE revision SET review = 'unreviewed' WHERE kind = 'conflict' OR (actor LIKE 'agent/%' AND rev > 0);
                CREATE INDEX revision_seq ON revision(seq);
                CREATE INDEX revision_note ON revision(note_id, id);
                """)
        }
        m.registerMigration("v4 limits") { db in
            // How much each agent has used of its daily limits, and how often it was refused. Counts only.
            try db.execute(sql: """
                CREATE TABLE agent_usage (
                    agent TEXT NOT NULL,
                    day TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    used INTEGER NOT NULL DEFAULT 0,
                    blocked INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (agent, day, kind)
                ) WITHOUT ROWID;
                """)
        }
        m.registerMigration("v5 references") { db in
            // What each record refers to, for finding what refers to one. Without these, every new record reads them all.
            for key in Self.referenceKeys {
                try db.execute(sql: "CREATE INDEX record_\(key) ON record(\(Self.reference(key))) WHERE \(Self.reference(key)) IS NOT NULL")
            }
            // What agents and the server's own jobs did lately, which every note I ever wrote would otherwise be read for.
            try db.execute(sql: "CREATE INDEX oplog_agents ON oplog(at) WHERE actor LIKE 'agent/%'")
            try db.execute(sql: "CREATE INDEX oplog_nightly ON oplog(at) WHERE actor = 'system/nightly-check'")
        }
        m.registerMigration("v6 mentions") { db in
            // Which attachments each kept version of a note shows, or none of them could be found without reading every text.
            try db.execute(sql: """
                CREATE TABLE mention (
                    attachment TEXT NOT NULL,
                    revision INTEGER NOT NULL REFERENCES revision(id) ON DELETE CASCADE,
                    PRIMARY KEY (attachment, revision)
                ) WITHOUT ROWID;
                CREATE INDEX mention_revision ON mention(revision);
                -- What's waiting for me, which every change to a note counts.
                CREATE INDEX revision_waiting ON revision(note_id, kind) WHERE review = 'unreviewed';
                """)
            // Normally empty: what an older server left without a review.
            try db.execute(sql: "CREATE INDEX revision_missed ON revision(id) WHERE \(Self.isMissed)")
            for row in try Self.unnoted(db) { try Self.noteMentions(in: row["body"], revision: row["id"], db) }
            try Self.countWhatWasWaiting(db)
        }
        return m
    }

    /// An agent's change, or a conflict copy, that an older server wrote without marking it for review.
    private static let isMissed = "review IS NULL AND (kind = 'conflict' OR (actor LIKE 'agent/%' AND rev > 0))"

    /// Revisions that show attachments, from after the last one noted.
    private static func unnoted(_ db: Database) throws -> [Row] {
        try Row.fetchAll(db, sql: """
            SELECT id, body FROM revision WHERE id > (SELECT COALESCE(MAX(revision), 0) FROM mention) AND body LIKE '%\(AttachmentLink.prefix)%'
            """)
    }

    /// After a rollback, an older server may have written to the database for a while, and it knows nothing of what later
    /// migrations added. They won't run again, so what it left out is made up here, at every start; mostly nothing.
    private func catchUp() throws {
        let missed = "SELECT EXISTS (SELECT 1 FROM revision WHERE \(Self.isMissed))"
        guard try db.read({ try !Self.unnoted($0).isEmpty || Bool.fetchOne($0, sql: missed) ?? false }) else { return }
        try db.write { db in
            for row in try Self.unnoted(db) { try Self.noteMentions(in: row["body"], revision: row["id"], db) }
            try db.execute(sql: "UPDATE revision SET review = 'unreviewed' WHERE \(Self.isMissed)")
            if db.changesCount > 0 { try Self.countWhatWasWaiting(db) }
        }
    }

    /// Notes whose revisions were there before `unreviewed` and `conflicts` were: each gets its counts, as a change of
    /// the server's own, so that it has a seq devices haven't seen.
    private static func countWhatWasWaiting(_ db: Database) throws {
        let notes = try String.fetchAll(db, sql: "SELECT DISTINCT note_id FROM revision WHERE review = 'unreviewed' ORDER BY note_id")
        var seq = try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM oplog") ?? 0
        let now = Date()
        for id in notes {
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM record WHERE type = 'note' AND id = ?", arguments: [id]) else { continue }
            var note = try state(row)
            let had = note.fields
            guard !note.purged else { continue }
            try countWaiting(&note, db)
            guard note.fields != had else { continue }
            seq += 1
            let op = Op(actor: .system(job: "upgrade"), record: note.ref, kind: .set([:]), clock: HLC(millis: UInt64(millis(now)), counter: 0, node: "server"))
            try db.execute(sql: """
                INSERT INTO oplog (seq, op_id, actor, record_type, record_id, op, before, result, at) VALUES (?, ?, ?, 'note', ?, ?, '{}', ?, ?)
                """, arguments: [seq, op.id.uuidString, op.actor.description, id, JSON.encode(op), JSON.encode(OpResult.applied(seq: seq)), millis(now)])
            try db.execute(sql: "UPDATE record SET fields = ?, seq = ? WHERE type = 'note' AND id = ?", arguments: [JSON.encode(note.fields), seq, id])
        }
    }

    static func noteMentions(in body: String, revision: Int64, _ db: Database) throws {
        for id in AttachmentLink.ids(in: body) {
            try db.execute(sql: "INSERT OR IGNORE INTO mention (attachment, revision) VALUES (?, ?)", arguments: [id.uuidString, revision])
        }
    }

    static let referenceKeys = ["project", "heading", "owner", "from", "to"]
    /// A reference as it's indexed: written in lowercase, compared that way whatever wrote it. A query finds the index
    /// only by the same expression.
    static func reference(_ key: String) -> String { "lower(json_extract(fields, '$.\(key)'))" }
    /// Records that refer to one, for a WHERE clause; give it `referenceArguments`.
    static let refersTo = "(" + referenceKeys.map { "\(reference($0)) = ?" }.joined(separator: " OR ") + ")"
    static func referenceArguments(_ ref: RecordRef) -> StatementArguments {
        let id = ref.id.uuidString.lowercased(), text = ref.description.lowercased()
        return [id, id, text, text, text]
    }

    /// Rejections that may succeed later, so they aren't remembered against the op id.
    static let temporaryCodes: Set<String> = ["agent_paused", "limit_reached"]

    // MARK: Push

    public func push(_ ops: [Op], as principal: Principal, now: Date = Date()) throws -> [UUID: OpResult] {
        try db.write { db in
            var results: [UUID: OpResult] = [:], sessionNoted = false
            let caller = try currentSession(of: principal, now: now, db)
            for signed in ops {
                let op = principal.owns(signed.actor) ? signed.signed(by: caller.actor) : signed
                if let row = try Row.fetchOne(db, sql: "SELECT actor, result FROM op_result WHERE op_id = ?", arguments: [op.id.uuidString]) {
                    results[op.id] = row["actor"] == signed.actor.description && principal.owns(signed.actor)
                        ? try JSON.decode(OpResult.self, row["result"])
                        : .rejected(code: "invalid", reason: "invalid: op id already used")
                    continue
                }
                let result: OpResult
                do {
                    // An op of several steps, such as undoing a session, happens whole or not at all.
                    var applied: OpResult?
                    try db.inSavepoint {
                        applied = try apply(op, as: caller, now: now, db)
                        return .commit
                    }
                    result = applied!
                } catch let error as OpError {
                    if case .limitReached(let what) = error, let agent = op.actor.agentName, let kind = AgentLimits.Kind(rawValue: what) {
                        try count(agent, kind, blocked: true, now: now, db)
                    }
                    result = .rejected(code: error.code, reason: error.description)
                }
                if result.seq != nil, !sessionNoted {
                    try noteSession(of: op.actor, now: now, db)
                    sessionNoted = true
                }
                if case .rejected(let code, _) = result, Self.temporaryCodes.contains(code) {} else {
                    try db.execute(sql: "INSERT INTO op_result (op_id, actor, result) VALUES (?, ?, ?)",
                                   arguments: [op.id.uuidString, signed.actor.description, JSON.encode(result)])
                }
                results[op.id] = result
            }
            return results
        }
    }

    private func apply(_ sent: Op, as principal: Principal, now: Date, _ db: Database) throws -> OpResult {
        try OpValidator.validate(sent)
        // What an agent read is what the server gave it, so it's looked up, not taken from the agent.
        let op = sent.actor.isAgent ? sent.withoutBaseBody : sent
        guard principal.owns(op.actor) else { throw OpError.forbidden("ops must be signed as yourself") }
        let nowMillis = UInt64(max(0, now.timeIntervalSince1970 * 1000))
        guard op.clock.millis <= nowMillis + HybridClock.maxSkewMillis, op.clock.counter < UInt32.max / 2 else {
            throw OpError.invalid(ReplicaStore.clockTooFarAhead)
        }
        guard op.clock.node.count <= 64 else { throw OpError.invalid("clock node too long") }

        let existing = try load(op.record, db)
        let scope = principal.scope
        let lookup = { (ref: RecordRef) in self.current(ref, db)?.fields }
        func inScope(_ fields: Fields) -> Bool {
            Placing.placements(of: op.record, fields: fields, lookup: lookup).allSatisfy(scope.contains)
        }

        if case .purge = op.kind {
            // Deleting for good can't be undone, so only my devices may, never an agent or a server job.
            guard case .device = principal else { throw OpError.forbidden("only my devices can delete things for good") }
        }
        if Placing.wholeLibraryTypes.contains(op.record.type), !scope.everything || principal.actor.isAgent {
            throw OpError.forbidden("only a device with the whole library can change this")
        }
        if let existing {
            // Nothing is left to say where a purged record was filed.
            guard principal.mayRead(existing, lookup: { self.current($0, db) }), existing.purged ? scope.everything : inScope(existing.fields)
            else { throw OpError.outOfScope }
        }

        // Where the record ends up must be in scope too, so nothing moves out of sight or in from elsewhere.
        var after = existing?.fields ?? [:]
        if case .create(let f) = op.kind { after.merge(f) { _, new in new } }
        if case .set(let f) = op.kind { after.merge(f) { _, new in new } }
        guard inScope(after) else { throw OpError.outOfScope }

        if case .agent(let policy, _) = principal {
            let current = try existing.map { ExistingRecord(fields: $0.fields, createdBy: $0.createdBy, deleted: $0.deleted,
                                                                  changedByOthers: try op.record.type == .note ? isWrittenInByMe(op.record, db) : changed(op.record, byOthersThan: policy.name, db)) }
            let placement = Placing.placements(of: op.record, fields: after, lookup: lookup).first ?? .init()
            try AccessCheck.check(op, agent: policy, existing: current, placement: placement)
        }

        try refuseRepeat(op, now: now, db)
        let limited = AgentLimits.kind(of: op, existing: existing?.fields)
        if let limited, case .agent(let policy, _) = principal {
            guard try usage(of: policy.name, now: now, db)[limited] < policy.limits[limited] else { throw OpError.limitReached(limited.rawValue) }
        }
        switch op.kind {
        case .review:
            guard let existing else { throw OpError.notFound }
            return try review(op, existing, floor: scope.everything ? HistoryFloor() : historyFloor(op.record, scope: scope, db), now: now, db)
        case .undoSession:
            guard let existing else { throw OpError.notFound }
            return try undoSession(op, existing, now: now, db)
        default: break
        }

        // A version from before the caller could see the note is as unknown to it as one that never was.
        var floor = HistoryFloor()
        if case .noteEdit(let base, _, nil) = op.kind, base != existing?.revision, !scope.everything { floor = try historyFloor(op.record, scope: scope, db) }
        let outcome = try Reducer.reduce(op, existing) { rev in
            guard rev >= 0, let row = try? Self.revisionRow(note: op.record.id.uuidString, id: rev, db), (try? Self.revision(row, floor)) != nil else { return nil }
            return row["body"]
        }
        if case .noteEdit = op.kind, op.actor.isAgent, !outcome.state.purged {
            try AccessCheck.checkMerged(outcome.state.fields[Schema.body]?.string ?? "", was: existing?.fields[Schema.body]?.string ?? "")
        }

        let committed = try commit(op, outcome, isNew: existing == nil, now: now, db)
        if let limited, limited != .needsYou || outcome.before["needsYou"] != nil, let agent = op.actor.agentName { try count(agent, limited, blocked: false, now: now, db) }
        if outcome.before[Schema.purged] != nil, let existing { try purgeAttachments(of: existing, clock: op.clock, now: now, db) }
        // Added on a device that hadn't heard its note was deleted for good.
        if case .create(let f) = op.kind, op.record.type == .attachment, let owner = f["owner"]?.string.flatMap(Schema.parseRef),
           try load(owner, db)?.purged == true {
            try purgeAttachment(committed.state, clock: op.clock, now: now, db)
        }
        return committed.result
    }

    /// Writes what the reducer made of an op: the record, its revision, and the op log entry.
    /// - Parameters:
    ///   - conflictText: what to keep as a conflict copy when it isn't the text of a note edit.
    ///   - undoing: the session this op of mine undoes a change of, noted in the log where an agent's op has its session.
    func commit(_ op: Op, _ reduced: Reducer.Outcome, isNew: Bool, conflictText: String? = nil, undoing: Actor? = nil, now: Date, _ db: Database) throws -> (state: RecordState, result: OpResult) {
        var outcome = reduced
        let seq = (try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM oplog") ?? 0) + 1
        outcome.state.seq = seq

        if op.record.type == .note {
            if case .create(let f) = op.kind {
                try insertRevision(op.record.id, rev: 0, kind: "edit", body: f[Schema.body]?.string ?? "", actor: op.actor, seq: seq, db)
            }
            else if let body = outcome.state.fields[Schema.body]?.string, outcome.before[Schema.body] != nil {
                let rev = outcome.state.revision + 1
                outcome.state.fields[Schema.revision] = .int(rev)
                try insertRevision(op.record.id, rev: rev, kind: "edit", body: body, actor: op.actor, seq: seq, db)
            }
            if outcome.conflicts > 0 {
                let incoming: String? = if case .noteEdit(_, let text, _) = op.kind { text } else { conflictText }
                if let incoming { try insertRevision(op.record.id, rev: nil, kind: "conflict", body: incoming, actor: op.actor, seq: seq, db) }
            }
            if !outcome.state.purged { try Self.countWaiting(&outcome.state, db) }
        }

        let result: OpResult = if outcome.conflicts > 0 { .merged(seq: seq, conflicts: outcome.conflicts) }
            else if outcome.changed || isNew { .applied(seq: seq) }
            else { .superseded(seq: seq) }

        try db.execute(sql: """
            INSERT INTO oplog (seq, op_id, actor, session, record_type, record_id, op, before, result, at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [seq, op.id.uuidString, op.actor.description, op.actor.sessionID ?? undoing.map { "undo/\($0)" }, op.record.type.rawValue,
                             // An op that arrives for a purged record changes nothing, and its content isn't kept.
                             op.record.id.uuidString, JSON.encode(outcome.state.purged ? op.redacted : op), JSON.encode(outcome.before), JSON.encode(result),
                             Int64(now.timeIntervalSince1970 * 1000)])
        try save(outcome.state, db)
        if outcome.before[Schema.purged] != nil { try forgetContent(of: op.record, db) }

        // Moving a project, heading or note can carry other records in or out of a device's scope: send them again.
        if !Placing.placementKeys.isDisjoint(with: outcome.before.keys) || outcome.before[Schema.deleted] != nil
            || outcome.before[Schema.purged] != nil {
            try touchDependents(of: op.record, seq: seq, db)
        }
        return (outcome.state, result)
    }

    /// After a purge, takes the record's content out of the rest of the database too: its note revisions and conflict
    /// copies go, and its op log entries keep who changed which fields and when, but not the values.
    private func forgetContent(of ref: RecordRef, _ db: Database) throws {
        if ref.type == .note {
            try db.execute(sql: "DELETE FROM revision WHERE note_id = ?", arguments: [ref.id.uuidString])
        }
        let rows = try Row.fetchAll(db, sql: "SELECT seq, op, before FROM oplog WHERE record_type = ? AND record_id = ?",
                                    arguments: [ref.type.rawValue, ref.id.uuidString])
        for row in rows {
            let op = try JSON.decode(Op.self, row["op"])
            let before = try JSON.decode(Fields.self, row["before"]).mapValues { _ in Value.null }
            try db.execute(sql: "UPDATE oplog SET op = ?, before = ? WHERE seq = ?",
                           arguments: [JSON.encode(op.redacted), JSON.encode(before), row["seq"] as Int64])
        }
    }

    /// Gives every record whose placement follows `ref` the new sequence number, so pulls re-evaluate their scope.
    private func touchDependents(of ref: RecordRef, seq: Int64, _ db: Database) throws {
        var queue = [ref], seen: Set<RecordRef> = [ref]
        while let next = queue.popLast() {
            let rows = try Row.fetchAll(db, sql: "SELECT type, id FROM record WHERE \(Self.refersTo)", arguments: Self.referenceArguments(next))
            for row in rows {
                guard let type = RecordType(rawValue: row["type"]), let rid = UUID(uuidString: row["id"]) else { continue }
                let dep = RecordRef(type, rid)
                guard seen.insert(dep).inserted else { continue }
                try db.execute(sql: "UPDATE record SET seq = ? WHERE type = ? AND id = ?", arguments: [seq, type.rawValue, rid.uuidString])
                queue.append(dep)
            }
        }
    }

    private func insertRevision(_ note: UUID, rev: Int64?, kind: String, body: String, actor: Actor, seq: Int64, _ db: Database) throws {
        let review = kind == "conflict" || (actor.isAgent && rev != 0) ? Revision.Review.unreviewed.rawValue : nil
        try db.execute(sql: "INSERT INTO revision (note_id, rev, kind, body, actor, seq, review) VALUES (?, ?, ?, ?, ?, ?, ?)",
                       arguments: [note.uuidString, rev, kind, body, actor.description, seq, review])
        try Self.noteMentions(in: body, revision: db.lastInsertedRowID, db)
    }

    // MARK: Pull

    public func pull(_ request: PullRequest, as principal: Principal) throws -> PullResponse {
        if case .agent(let policy, _) = principal {
            if policy.revoked { throw PullError.revoked }
            if policy.paused { throw PullError.agentPaused }
        }
        return try db.read { db in
            let limit = max(1, min(request.limit, 1000))
            var rows = try Row.fetchAll(db, sql: "SELECT * FROM record WHERE seq > ? ORDER BY seq, type, id LIMIT ?",
                                        arguments: [request.since, limit + 1])
            var more = rows.count > limit
            if more {
                rows.removeLast()
                // Records can share a sequence number; a page never splits one, or the cursor would skip some.
                let last: Int64 = rows.last!["seq"]
                let page = Set(rows.map { "\($0["type"] as String)/\($0["id"] as String)" })
                let rest = try Row.fetchAll(db, sql: "SELECT * FROM record WHERE seq = ? ORDER BY type, id", arguments: [last])
                rows += rest.filter { !page.contains("\($0["type"] as String)/\($0["id"] as String)") }
                more = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM record WHERE seq > ?)", arguments: [last]) ?? false
            }
            let lookup = { (ref: RecordRef) in self.current(ref, db) }
            var visible: [RecordState] = [], hidden: [RecordRef] = [], purged: [RecordRef] = []
            for row in rows {
                let state = try Self.state(row)
                // Nothing is left to say where a purged record was filed, so a caller who doesn't see everything is only
                // told to drop it.
                let placed = state.purged ? principal.scope.everything
                    : Placing.placements(of: state.ref, fields: state.fields, lookup: { lookup($0)?.fields }).allSatisfy(principal.scope.contains)
                if placed && principal.mayRead(state, lookup: lookup) {
                    visible.append(state)
                } else if request.since > 0, state.seq > (request.startedAt ?? 0), principal.mayHold(state.ref.type) {
                    // A device starting from nothing has nothing to drop, so it learns nothing about records it can't see.
                    hidden.append(state.ref)
                    if state.purged { purged.append(state.ref) }
                }
            }
            let head = request.since == 0 ? try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM record") ?? 0 : nil
            let cursor = rows.last.map { $0["seq"] as Int64 } ?? request.since
            let scope: Scope? = if case .device(_, let scope) = principal { scope } else { nil }
            return PullResponse(records: visible, hidden: hidden, cursor: cursor, more: more, scope: scope, purged: purged, head: head)
        }
    }

    // MARK: Reading

    /// A record as it is now, for working out where others are filed and who may see them. nil when it's missing, or
    /// purged and so says nothing.
    func current(_ ref: RecordRef, _ db: Database) -> RecordState? {
        guard let state = try? load(ref, db), !state.purged else { return nil }
        return state
    }

    public func record(_ ref: RecordRef) throws -> RecordState? {
        try db.read { try load(ref, $0) }
    }

    public func conflictCopies(of note: UUID) throws -> [String] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT body FROM revision WHERE note_id = ? AND kind = 'conflict' ORDER BY id", arguments: [note.uuidString])
        }
    }

    public func allRecords() throws -> [RecordState] {
        try db.read { db in try Row.fetchAll(db, sql: "SELECT * FROM record ORDER BY seq").map(Self.state) }
    }

    /// Every note revision and conflict copy kept for a note.
    public func revisionCount(of note: UUID) throws -> Int {
        try db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM revision WHERE note_id = ?", arguments: [note.uuidString]) ?? 0 }
    }

    /// The op log's `before` images, oldest first, for one record.
    public func beforeImages(of ref: RecordRef) throws -> [Fields] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT before FROM oplog WHERE record_type = ? AND record_id = ? ORDER BY seq",
                                arguments: [ref.type.rawValue, ref.id.uuidString]).map { try JSON.decode(Fields.self, $0) }
        }
    }

    public func appliedOps() throws -> [Op] {
        try db.read { db in try String.fetchAll(db, sql: "SELECT op FROM oplog ORDER BY seq").map { try JSON.decode(Op.self, $0) } }
    }

    /// The highest sequence number so far, for long polls.
    public func currentSeq() throws -> Int64 {
        try db.read { try Int64.fetchOne($0, sql: "SELECT MAX(seq) FROM oplog") ?? 0 }
    }

    // MARK: Rows

    func load(_ ref: RecordRef, _ db: Database) throws -> RecordState? {
        try Row.fetchOne(db, sql: "SELECT * FROM record WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString]).map(Self.state)
    }

    private func save(_ s: RecordState, _ db: Database) throws {
        try db.execute(sql: """
            INSERT INTO record (type, id, fields, clocks, deleted, created_by, updated_by, seq) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (type, id) DO UPDATE SET fields = excluded.fields, clocks = excluded.clocks, deleted = excluded.deleted,
                updated_by = excluded.updated_by, seq = excluded.seq
            """, arguments: [s.ref.type.rawValue, s.ref.id.uuidString, JSON.encode(s.fields), JSON.encode(s.clocks), s.deleted,
                             s.createdBy.description, s.updatedBy.description, s.seq])
    }

    static func state(_ row: Row) throws -> RecordState {
        guard let type = RecordType(rawValue: row["type"]), let id = UUID(uuidString: row["id"]),
              let created = Actor(row["created_by"] as String), let updated = Actor(row["updated_by"] as String)
        else { throw OpError.invalid("corrupt record row") }
        return RecordState(ref: RecordRef(type, id), fields: try JSON.decode(Fields.self, row["fields"]),
                           clocks: try JSON.decode([String: HLC].self, row["clocks"]), deleted: row["deleted"],
                           createdBy: created, updatedBy: updated, seq: row["seq"])
    }
}
