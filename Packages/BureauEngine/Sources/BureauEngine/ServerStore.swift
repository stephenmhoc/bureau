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

    func owns(_ actor: Actor) -> Bool {
        switch (self, actor) {
        case (.device(let name, _), .user(let device)): name == device
        case (.agent(let policy, let session), .agent(let agent, let s)): policy.name == agent && session == s
        case (.system(let job), .system(let j)): job == j
        default: false
        }
    }
}

/// The server's database: the record of truth, the op log, and every note revision.
public final class ServerStore: Sendable {
    public let db: DatabaseQueue

    public init(path: String? = nil) throws {
        var config = Configuration()
        config.foreignKeysEnabled = true
        db = if let path { try DatabaseQueue(path: path, configuration: config) } else { try DatabaseQueue(configuration: config) }
        try Self.migrator.migrate(db)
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
                CREATE INDEX record_seq ON record(seq);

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

                -- Outcomes of every op, rejected ones included, so a retried op gets the same answer.
                CREATE TABLE op_result (op_id TEXT PRIMARY KEY, result TEXT NOT NULL) WITHOUT ROWID;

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
        return m
    }

    // MARK: Push

    public func push(_ ops: [Op], as principal: Principal, now: Date = Date()) throws -> [UUID: OpResult] {
        try db.write { db in
            var results: [UUID: OpResult] = [:]
            for op in ops {
                if let seen = try String.fetchOne(db, sql: "SELECT result FROM op_result WHERE op_id = ?", arguments: [op.id.uuidString]) {
                    results[op.id] = try JSON.decode(OpResult.self, seen)
                    continue
                }
                let result: OpResult
                do {
                    result = try apply(op, as: principal, now: now, db)
                } catch let error as OpError {
                    result = .rejected(code: error.code, reason: error.description)
                }
                try db.execute(sql: "INSERT INTO op_result (op_id, result) VALUES (?, ?)", arguments: [op.id.uuidString, JSON.encode(result)])
                results[op.id] = result
            }
            return results
        }
    }

    private func apply(_ op: Op, as principal: Principal, now: Date, _ db: Database) throws -> OpResult {
        try OpValidator.validate(op)
        guard principal.owns(op.actor) else { throw OpError.forbidden("ops must be signed as yourself") }

        let existing = try load(op.record, db)
        let scope = principal.scope
        let projectArea = { (id: UUID) in try? self.projectArea(id, db) }

        if Placing.wholeLibraryTypes.contains(op.record.type), !scope.everything {
            throw OpError.forbidden("only a device with the whole library can change this")
        }
        if let existing {
            guard scope.contains(Placing.placement(of: op.record, fields: existing.fields, projectArea: projectArea)) else { throw OpError.outOfScope }
        }

        // Where the record ends up must be in scope too, so nothing moves out of sight or in from elsewhere.
        var after = existing?.fields ?? [:]
        if case .create(let f) = op.kind { after.merge(f) { _, new in new } }
        if case .set(let f) = op.kind { after.merge(f) { _, new in new } }
        let placement = Placing.placement(of: op.record, fields: after, projectArea: projectArea)
        guard scope.contains(placement) else { throw OpError.outOfScope }

        if case .agent(let policy, _) = principal {
            let current = existing.map { ExistingRecord(fields: $0.fields, createdBy: $0.createdBy, deleted: $0.deleted) }
            try AccessCheck.check(op, agent: policy, existing: current, placement: placement)
        }

        var outcome = try Reducer.reduce(op, existing) { rev in
            try? String.fetchOne(db, sql: "SELECT body FROM revision WHERE note_id = ? AND rev = ?", arguments: [op.record.id.uuidString, rev])
        }

        let seq = (try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM oplog") ?? 0) + 1
        outcome.state.seq = seq

        if op.record.type == .note {
            if case .create(let f) = op.kind, existing == nil {
                try insertRevision(op.record.id, rev: 0, kind: "edit", body: f[Schema.body]?.string ?? "", actor: op.actor, seq: seq, db)
            }
            if case .noteEdit(_, let incoming, _) = op.kind {
                if let body = outcome.state.fields[Schema.body]?.string, outcome.before[Schema.body] != nil {
                    let rev = outcome.state.revision + 1
                    outcome.state.fields[Schema.revision] = .int(rev)
                    try insertRevision(op.record.id, rev: rev, kind: "edit", body: body, actor: op.actor, seq: seq, db)
                }
                if outcome.conflicts > 0 {
                    try insertRevision(op.record.id, rev: nil, kind: "conflict", body: incoming, actor: op.actor, seq: seq, db)
                }
            }
        }

        let result: OpResult = if outcome.conflicts > 0 { .merged(seq: seq, conflicts: outcome.conflicts) }
            else if outcome.changed || existing == nil { .applied(seq: seq) }
            else { .superseded(seq: seq) }

        try db.execute(sql: """
            INSERT INTO oplog (seq, op_id, actor, session, record_type, record_id, op, before, result, at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [seq, op.id.uuidString, op.actor.description, op.actor.sessionID, op.record.type.rawValue,
                             op.record.id.uuidString, JSON.encode(op), JSON.encode(outcome.before), JSON.encode(result),
                             Int64(now.timeIntervalSince1970 * 1000)])
        try save(outcome.state, db)
        return result
    }

    private func insertRevision(_ note: UUID, rev: Int64?, kind: String, body: String, actor: Actor, seq: Int64, _ db: Database) throws {
        try db.execute(sql: "INSERT INTO revision (note_id, rev, kind, body, actor, seq) VALUES (?, ?, ?, ?, ?, ?)",
                       arguments: [note.uuidString, rev, kind, body, actor.description, seq])
    }

    // MARK: Pull

    public func pull(_ request: PullRequest, as principal: Principal) throws -> PullResponse {
        try db.read { db in
            let limit = max(1, min(request.limit, 1000))
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM record WHERE seq > ? ORDER BY seq LIMIT ?", arguments: [request.since, limit + 1])
            let more = rows.count > limit
            var visible: [RecordState] = [], hidden: [RecordRef] = []
            for row in rows.prefix(limit) {
                let state = try Self.state(row)
                let placement = Placing.placement(of: state.ref, fields: state.fields) { try? self.projectArea($0, db) }
                let wholeLibrary = Placing.wholeLibraryTypes.contains(state.ref.type)
                if principal.scope.contains(placement) && (!wholeLibrary || principal.scope.everything) {
                    visible.append(state)
                } else {
                    hidden.append(state.ref)
                }
            }
            let cursor = rows.prefix(limit).last.map { $0["seq"] as Int64 } ?? request.since
            return PullResponse(records: visible, hidden: hidden, cursor: cursor, more: more)
        }
    }

    // MARK: Reading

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

    public func appliedOps() throws -> [Op] {
        try db.read { db in try String.fetchAll(db, sql: "SELECT op FROM oplog ORDER BY seq").map { try JSON.decode(Op.self, $0) } }
    }

    // MARK: Rows

    private func load(_ ref: RecordRef, _ db: Database) throws -> RecordState? {
        try Row.fetchOne(db, sql: "SELECT * FROM record WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString]).map(Self.state)
    }

    private func projectArea(_ project: UUID, _ db: Database) throws -> UUID? {
        try String.fetchOne(db, sql: "SELECT json_extract(fields, '$.area') FROM record WHERE type = 'project' AND id = ?",
                            arguments: [project.uuidString]).flatMap(UUID.init(uuidString:))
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
