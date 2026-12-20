import BureauCore
import Foundation
import GRDB

/// A device's database: the server's records as last pulled, the ops made here, and what the device shows,
/// which is the first with the second replayed on top. Edits show at once and survive being offline.
public final class ReplicaStore: @unchecked Sendable {
    public let db: DatabaseQueue
    public let actor: Actor
    private let lock = NSLock()
    private var clock: HybridClock

    public init(path: String? = nil, actor: Actor, node: String,
                wallClock: @escaping @Sendable () -> UInt64 = HybridClock.systemMillis) throws {
        db = if let path { try DatabaseQueue(path: path) } else { try DatabaseQueue() }
        self.actor = actor
        try Self.migrator.migrate(db)
        let last = try db.read { try String.fetchOne($0, sql: "SELECT value FROM meta WHERE key = 'clock'") }.flatMap(HLC.init) ?? .zero
        clock = HybridClock(node: node, last: last, wallClock: wallClock)
    }

    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE snapshot (type TEXT NOT NULL, id TEXT NOT NULL, state TEXT NOT NULL, PRIMARY KEY (type, id)) WITHOUT ROWID;

                -- Ops made here, in order. `acked_seq` is set once the server has applied one; it stays in the
                -- view until a pull reaches that sequence number, so nothing flickers between push and pull.
                CREATE TABLE outbox (
                    local INTEGER PRIMARY KEY AUTOINCREMENT,
                    op_id TEXT NOT NULL UNIQUE,
                    type TEXT NOT NULL,
                    id TEXT NOT NULL,
                    op TEXT NOT NULL,
                    is_note_edit INTEGER NOT NULL DEFAULT 0,
                    -- Handed to a push. A sent note edit is never merged into, since the server may already have it.
                    sent INTEGER NOT NULL DEFAULT 0,
                    acked_seq INTEGER
                );
                CREATE INDEX outbox_record ON outbox(type, id);

                -- What the device shows. Rebuilt per record whenever its snapshot or ops change.
                CREATE TABLE view (
                    type TEXT NOT NULL,
                    id TEXT NOT NULL,
                    state TEXT NOT NULL,
                    deleted INTEGER NOT NULL,
                    PRIMARY KEY (type, id)
                ) WITHOUT ROWID;

                CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;

                -- Ops the server refused, kept to show the person rather than dropped silently.
                CREATE TABLE rejected (op_id TEXT PRIMARY KEY, op TEXT NOT NULL, code TEXT NOT NULL, reason TEXT NOT NULL) WITHOUT ROWID;
                """)
        }
        m.registerMigration("v2") { db in
            try db.execute(sql: """
                -- Full-text search over what the device shows, kept in step by `rebuild`. Deleted records aren't indexed.
                -- `search_key` maps a record to its FTS rowid, so a record's entry is replaced without scanning the index.
                CREATE TABLE search_key (rowid INTEGER PRIMARY KEY, type TEXT NOT NULL, id TEXT NOT NULL, UNIQUE (type, id));
                CREATE VIRTUAL TABLE search USING fts5(title, body, tokenize = 'unicode61 remove_diacritics 2');

                -- Records seen by the pull from zero after `resync_required`. When it finishes, snapshot rows it didn't
                -- bring back are dropped: the server purged them, or they left this device's scope.
                CREATE TABLE resync_seen (type TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY (type, id)) WITHOUT ROWID;
                """)
            for row in try Row.fetchAll(db, sql: "SELECT type, id, state FROM view WHERE deleted = 0") {
                guard let type = RecordType(rawValue: row["type"]), let id = UUID(uuidString: row["id"]) else { continue }
                try index(RecordRef(type, id), try JSON.decode(RecordState.self, row["state"]), db)
            }
        }
        return m
    }

    // MARK: Local changes

    /// Makes a change on this device. Note bodies go through `editNote`.
    @discardableResult
    public func perform(_ kind: Op.Kind, on ref: RecordRef) throws -> Op {
        if case .noteEdit = kind { throw OpError.invalid("use editNote") }
        return try db.write { db in
            let op = Op(actor: actor, record: ref, kind: kind, clock: try tick(db))
            try OpValidator.validate(op)
            if case .create = kind {} else if try viewState(ref, db) == nil { throw OpError.notFound }
            try db.execute(sql: "INSERT INTO outbox (op_id, type, id, op) VALUES (?, ?, ?, ?)",
                           arguments: [op.id.uuidString, ref.type.rawValue, ref.id.uuidString, JSON.encode(op)])
            try rebuild(ref, db)
            return op
        }
    }

    /// Replaces a note's body. The edit carries the text the person started from, so the server merges against exactly
    /// what they saw.
    ///
    /// Typing in quick succession collapses into one edit, but only while the screen still shows exactly that edit's
    /// text. Once a pull has merged other changes into what's shown, the next edit is sent separately, based on the
    /// screen; folding it into the earlier edit would make others' lines look like new insertions (and duplicate them),
    /// or drop the earlier edit's text if it had conflicted.
    @discardableResult
    public func editNote(_ ref: RecordRef, body: String) throws -> Op {
        try db.write { db in
            guard let shown = try viewState(ref, db) else { throw OpError.notFound }
            let shownBody = shown.fields[Schema.body]?.string ?? ""
            var base = (try snapshot(ref, db)?.revision ?? 0, shownBody)
            let last = try Row.fetchOne(db, sql: """
                SELECT local, op, is_note_edit, sent, acked_seq FROM outbox WHERE type = ? AND id = ? ORDER BY local DESC LIMIT 1
                """, arguments: [ref.type.rawValue, ref.id.uuidString])
            if let last, last["is_note_edit"] as Bool, !(last["sent"] as Bool), (last["acked_seq"] as Int64?) == nil,
               case .noteEdit(let r, let incoming, let b?) = try JSON.decode(Op.self, last["op"]).kind, incoming == shownBody {
                base = (r, b)
                try db.execute(sql: "DELETE FROM outbox WHERE local = ?", arguments: [last["local"] as Int64])
            }
            let op = Op(actor: actor, record: ref, kind: .noteEdit(baseRevision: base.0, body: body, baseBody: base.1), clock: try tick(db))
            try db.execute(sql: "INSERT INTO outbox (op_id, type, id, op, is_note_edit) VALUES (?, ?, ?, ?, 1)",
                           arguments: [op.id.uuidString, ref.type.rawValue, ref.id.uuidString, JSON.encode(op)])
            try rebuild(ref, db)
            return op
        }
    }

    // MARK: Sync

    /// Ops to send, oldest first. They're marked sent, so later typing starts a new edit instead of changing one in flight.
    /// Sent ops that were never acknowledged, after a crash or a dropped connection, are sent again; the server's answer
    /// to a repeated op id is the same as the first time.
    public func pending(limit: Int = 200) throws -> [Op] {
        try db.write { db in
            let rows = try Row.fetchAll(db, sql: "SELECT local, op FROM outbox WHERE acked_seq IS NULL ORDER BY local LIMIT ?", arguments: [limit])
            if let last = rows.last {
                try db.execute(sql: "UPDATE outbox SET sent = 1 WHERE acked_seq IS NULL AND local <= ?", arguments: [last["local"] as Int64])
            }
            return try rows.map { try JSON.decode(Op.self, $0["op"]) }
        }
    }

    /// Records the server's answers. Applied ops stay in the view until the pull that carries them; rejected ones go now.
    public func acknowledge(_ results: [UUID: OpResult]) throws {
        try db.write { db in
            for (id, result) in results {
                guard let text = try String.fetchOne(db, sql: "SELECT op FROM outbox WHERE op_id = ?", arguments: [id.uuidString]) else { continue }
                if let seq = result.seq {
                    try db.execute(sql: "UPDATE outbox SET acked_seq = ? WHERE op_id = ?", arguments: [seq, id.uuidString])
                } else if case .rejected(let code, let reason) = result {
                    let op = try JSON.decode(Op.self, text)
                    try db.execute(sql: "INSERT OR REPLACE INTO rejected (op_id, op, code, reason) VALUES (?, ?, ?, ?)",
                                   arguments: [id.uuidString, text, code, reason])
                    try db.execute(sql: "DELETE FROM outbox WHERE op_id = ?", arguments: [id.uuidString])
                    try rebuild(op.record, db)
                }
            }
        }
    }

    /// The cursor to pull from.
    public func cursor() throws -> Int64 {
        try db.read { db in try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'cursor'").flatMap { Int64($0) } ?? 0 }
    }

    /// Starts again from zero after the server answered `resyncRequired`. The cursor goes back to zero, and the
    /// snapshot is replaced as the pages arrive: once the last page of the pull from zero is applied, any record it
    /// didn't bring back is dropped. Until then the device keeps showing what it had, so nothing flickers. The outbox
    /// is kept, so changes made here that the server hasn't seen are still sent.
    public func resetForResync() throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM resync_seen")
            try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('cursor', '0'), ('resync', '1')")
        }
    }

    /// Whether a pull from zero after `resetForResync` is still under way.
    public func isResyncing() throws -> Bool {
        try db.read { try String.fetchOne($0, sql: "SELECT value FROM meta WHERE key = 'resync'") != nil }
    }

    public func apply(_ pull: PullResponse) throws {
        try db.write { db in
            var touched = Set<RecordRef>()
            let resyncing = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'resync'") != nil
            for state in pull.records {
                if resyncing {
                    try db.execute(sql: "INSERT OR IGNORE INTO resync_seen (type, id) VALUES (?, ?)",
                                   arguments: [state.ref.type.rawValue, state.ref.id.uuidString])
                }
                try db.execute(sql: "INSERT OR REPLACE INTO snapshot (type, id, state) VALUES (?, ?, ?)",
                               arguments: [state.ref.type.rawValue, state.ref.id.uuidString, JSON.encode(state)])
                observe(state.clocks.values)
                touched.insert(state.ref)
            }
            // An applied op is done once the snapshot holds its record at or past the op's sequence number.
            let delivered = "acked_seq <= COALESCE((SELECT json_extract(s.state, '$.seq') FROM snapshot s WHERE s.type = outbox.type AND s.id = outbox.id), -1)"
            for row in try Row.fetchAll(db, sql: "SELECT DISTINCT type, id FROM outbox WHERE \(delivered)") {
                if let type = RecordType(rawValue: row["type"]), let id = UUID(uuidString: row["id"]) { touched.insert(RecordRef(type, id)) }
            }
            try db.execute(sql: "DELETE FROM outbox WHERE \(delivered)")
            for ref in pull.hidden {
                try db.execute(sql: "DELETE FROM snapshot WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
                // Changes made here that never reached the server are kept to show the person, not dropped.
                try db.execute(sql: """
                    INSERT OR REPLACE INTO rejected (op_id, op, code, reason)
                    SELECT op_id, op, 'not_found', 'moved out of this device''s areas' FROM outbox
                    WHERE type = ? AND id = ? AND acked_seq IS NULL
                    """, arguments: [ref.type.rawValue, ref.id.uuidString])
                try db.execute(sql: "DELETE FROM outbox WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
                touched.insert(ref)
            }
            if resyncing && !pull.more {
                let gone = try Row.fetchAll(db, sql: """
                    SELECT type, id FROM snapshot s WHERE NOT EXISTS (SELECT 1 FROM resync_seen r WHERE r.type = s.type AND r.id = s.id)
                    """)
                for row in gone {
                    guard let type = RecordType(rawValue: row["type"]), let id = UUID(uuidString: row["id"]) else { continue }
                    try db.execute(sql: "DELETE FROM snapshot WHERE type = ? AND id = ?", arguments: [type.rawValue, id.uuidString])
                    // Acknowledged ops for a record the server no longer has will never be delivered by a pull.
                    try db.execute(sql: "DELETE FROM outbox WHERE type = ? AND id = ? AND acked_seq IS NOT NULL",
                                   arguments: [type.rawValue, id.uuidString])
                    touched.insert(RecordRef(type, id))
                }
                try db.execute(sql: "DELETE FROM resync_seen")
                try db.execute(sql: "DELETE FROM meta WHERE key = 'resync'")
            }
            for ref in touched { try rebuild(ref, db) }
            try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('cursor', ?), ('clock', ?)",
                           arguments: [String(pull.cursor), currentClock().description])
        }
    }

    // MARK: Reading

    public func record(_ ref: RecordRef) throws -> RecordState? {
        try db.read { try viewState(ref, $0) }
    }

    public func records(_ type: RecordType? = nil, includeDeleted: Bool = true) throws -> [RecordState] {
        try db.read { db in
            var sql = "SELECT state FROM view WHERE 1"
            var args: StatementArguments = []
            if let type { sql += " AND type = ?"; args += [type.rawValue] }
            if !includeDeleted { sql += " AND deleted = 0" }
            return try String.fetchAll(db, sql: sql + " ORDER BY type, id", arguments: args).map { try JSON.decode(RecordState.self, $0) }
        }
    }

    /// Finds records whose text matches every word of `query`, each as a prefix ("ro rev" finds "Roadmap review"),
    /// ignoring case and diacritics. Best matches first (bm25, with titles weighted above bodies). Deleted records
    /// never match. The query is treated as plain words: FTS syntax in it has no effect.
    public func search(_ query: String, types: Set<RecordType>? = nil, limit: Int = 100) throws -> [RecordRef] {
        guard let match = Self.matchExpression(query), limit > 0 else { return [] }
        if let types, types.isEmpty { return [] }
        return try db.read { db in
            var sql = """
                SELECT k.type, k.id FROM search JOIN search_key k ON k.rowid = search.rowid
                WHERE search MATCH ?
                """
            var args: StatementArguments = [match]
            if let types {
                sql += " AND k.type IN (\(types.map { _ in "?" }.joined(separator: ", ")))"
                for t in types.sorted(by: { $0.rawValue < $1.rawValue }) { args += [t.rawValue] }
            }
            sql += " ORDER BY bm25(search, 10.0, 1.0), k.type, k.id LIMIT ?"
            args += [limit]
            return try Row.fetchAll(db, sql: sql, arguments: args).compactMap { row in
                guard let type = RecordType(rawValue: row["type"]), let id = UUID(uuidString: row["id"]) else { return nil }
                return RecordRef(type, id)
            }
        }
    }

    /// Each word becomes a quoted prefix term, so quotes, `*`, `-`, `OR`, `NEAR` and column filters typed by the
    /// person are just text. Words without a letter or digit are dropped, since the tokenizer would ignore them.
    static func matchExpression(_ query: String) -> String? {
        let terms = query.split(whereSeparator: { $0.isWhitespace })
            .filter { $0.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) } }
            .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }
        return terms.isEmpty ? nil : terms.joined(separator: " ")
    }

    /// Ops made here that the server hasn't confirmed yet, acknowledged or not.
    public func unconfirmedCount() throws -> Int {
        try db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM outbox") ?? 0 }
    }

    public func rejected() throws -> [(op: Op, code: String, reason: String)] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM rejected").map { (try JSON.decode(Op.self, $0["op"]), $0["code"], $0["reason"]) }
        }
    }

    // MARK: Internals

    private func tick(_ db: Database) throws -> HLC {
        let now = withLock { clock.now() }
        try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('clock', ?)", arguments: [now.description])
        return now
    }

    private func observe(_ clocks: some Sequence<HLC>) {
        withLock { for c in clocks { clock.observe(c) } }
    }

    private func currentClock() -> HLC { withLock { clock.last } }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    private func snapshot(_ ref: RecordRef, _ db: Database) throws -> RecordState? {
        try String.fetchOne(db, sql: "SELECT state FROM snapshot WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
            .map { try JSON.decode(RecordState.self, $0) }
    }

    private func viewState(_ ref: RecordRef, _ db: Database) throws -> RecordState? {
        try String.fetchOne(db, sql: "SELECT state FROM view WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
            .map { try JSON.decode(RecordState.self, $0) }
    }

    /// Recomputes what the device shows for one record: the snapshot with this device's ops replayed through the shared reducer.
    private func rebuild(_ ref: RecordRef, _ db: Database) throws {
        var state = try snapshot(ref, db)
        let ops = try String.fetchAll(db, sql: "SELECT op FROM outbox WHERE type = ? AND id = ? ORDER BY local",
                                      arguments: [ref.type.rawValue, ref.id.uuidString])
        for text in ops {
            // Note edits carry their own base text, so no stored revisions are needed here.
            if let out = try? Reducer.reduce(JSON.decode(Op.self, text), state, bodyAt: { _ in nil }) { state = out.state }
        }
        if let state {
            try db.execute(sql: "INSERT OR REPLACE INTO view (type, id, state, deleted) VALUES (?, ?, ?, ?)",
                           arguments: [ref.type.rawValue, ref.id.uuidString, JSON.encode(state), state.deleted])
        } else {
            try db.execute(sql: "DELETE FROM view WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
        }
        try Self.index(ref, state, db)
    }

    /// Replaces one record's search entry with what it shows now, or removes it.
    private static func index(_ ref: RecordRef, _ state: RecordState?, _ db: Database) throws {
        let key = [ref.type.rawValue, ref.id.uuidString]
        if let old = try Int64.fetchOne(db, sql: "SELECT rowid FROM search_key WHERE type = ? AND id = ?", arguments: StatementArguments(key)) {
            try db.execute(sql: "DELETE FROM search WHERE rowid = ?", arguments: [old])
            try db.execute(sql: "DELETE FROM search_key WHERE rowid = ?", arguments: [old])
        }
        guard let state, !state.deleted, let text = searchText(state) else { return }
        try db.execute(sql: "INSERT INTO search_key (type, id) VALUES (?, ?)", arguments: StatementArguments(key))
        try db.execute(sql: "INSERT INTO search (rowid, title, body) VALUES (?, ?, ?)",
                       arguments: [db.lastInsertedRowID, text.title, text.body])
    }

    /// What search looks at: to-dos by title, notes and checklist items; notes by title and body; projects, areas
    /// and headings by title. Other types aren't searched.
    static func searchText(_ state: RecordState) -> (title: String, body: String)? {
        let f = state.fields
        let title = f["title"]?.string ?? ""
        switch state.ref.type {
        case .todo:
            var body = [f["notes"]?.string ?? ""]
            if case .array(let items)? = f["checklist"] {
                for case .object(let item) in items { if let t = item["title"]?.string { body.append(t) } }
            }
            return (title, body.joined(separator: "\n"))
        case .note:
            return (title, f[Schema.body]?.string ?? "")
        case .project, .area, .heading:
            return (title, "")
        default:
            return nil
        }
    }
}
