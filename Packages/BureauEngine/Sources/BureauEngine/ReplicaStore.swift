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
    private let wallClock: @Sendable () -> UInt64

    /// Several processes may open the same file at once (the app, `bureau` commands, `bureau mcp`). Each write waits
    /// up to `busyTimeout` for another's to finish, and reads the clock the others left before making a new one.
    ///
    /// `shared` is for a file in an iOS app group, which the app and its extensions open: it uses WAL, so a widget
    /// reading never holds up the app, takes turns with other processes to set the database up, and stops taking locks
    /// while suspended (`suspendAll()`), since iOS kills a process it suspends holding one (0xDEAD10CC).
    public init(path: String? = nil, actor: Actor, node: String, busyTimeout: TimeInterval = 5, shared: Bool = false,
                wallClock: @escaping @Sendable () -> UInt64 = HybridClock.systemMillis) throws {
        var configuration = Configuration()
        configuration.busyMode = .timeout(busyTimeout)
        if shared {
            configuration.journalMode = .wal
            configuration.observesSuspensionNotifications = true
        }
        func open() throws -> DatabaseQueue {
            let db = if let path { try DatabaseQueue(path: path, configuration: configuration) } else { try DatabaseQueue(configuration: configuration) }
            try Self.migrator.migrate(db)
            return db
        }
        db = if shared, let path { try Self.coordinating(path, open) } else { try open() }
        self.actor = actor
        let last = try db.read { try Self.storedClock($0) } ?? .zero
        clock = HybridClock(node: node, last: last, wallClock: wallClock)
        self.wallClock = wallClock
    }

    /// Runs `open` while no other process is setting up the same file.
    private static func coordinating(_ path: String, _ open: () throws -> DatabaseQueue) throws -> DatabaseQueue {
        #if canImport(Darwin)
        var failure: NSError?
        var result: Result<DatabaseQueue, any Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: URL(filePath: path), options: .forMerging, error: &failure) { _ in
            result = Result { try open() }
        }
        if let result { return try result.get() }
        throw failure ?? CocoaError(.fileReadUnknown)
        #else
        return try open()
        #endif
    }

    /// Before iOS suspends this process: rolls back what's under way and refuses new write locks on every `shared`
    /// replica. Reading still works. Changes throw until `resumeAll()`.
    public static func suspendAll() { NotificationCenter.default.post(name: Database.suspendNotification, object: nil) }

    /// Call before using a `shared` replica again, on returning to the foreground or waking in the background.
    public static func resumeAll() { NotificationCenter.default.post(name: Database.resumeNotification, object: nil) }

    /// Closes the file, for a process that opens it only for a moment. The store can't be used afterwards.
    public func close() throws { try db.close() }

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
        m.registerMigration("v3") { db in
            // Which record each refused op is for. One the server refused to create is shown from these ops, since
            // this device has the only copy, so those refused before this version come back into view.
            try db.execute(sql: """
                ALTER TABLE rejected ADD COLUMN type TEXT;
                ALTER TABLE rejected ADD COLUMN id TEXT;
                CREATE INDEX rejected_record ON rejected(type, id);
                """)
            var refs = Set<RecordRef>()
            for row in try Row.fetchAll(db, sql: "SELECT op_id, op FROM rejected") {
                let ref = try JSON.decode(Op.self, row["op"]).record
                try db.execute(sql: "UPDATE rejected SET type = ?, id = ? WHERE op_id = ?",
                               arguments: [ref.type.rawValue, ref.id.uuidString, row["op_id"] as String])
                refs.insert(ref)
            }
            for ref in refs { try rebuild(ref, db) }
        }
        m.registerMigration("v4") { db in
            // What the server had told this device before it was restored from a backup, until it has been compared with what
            // the server has now. `restore` as in `LostHistory`.
            try db.execute(sql: "CREATE TABLE lost (type TEXT NOT NULL, id TEXT NOT NULL, state TEXT NOT NULL, restore INTEGER, PRIMARY KEY (type, id)) WITHOUT ROWID")
            // Whether the server set aside some of a note edit it took: that wasn't in the note's text then.
            try db.execute(sql: "ALTER TABLE outbox ADD COLUMN clashed INTEGER NOT NULL DEFAULT 0")
            // Nobody noted it before.
            try db.execute(sql: "UPDATE outbox SET clashed = 1 WHERE acked_seq IS NOT NULL")
        }
        return m
    }

    // MARK: Local changes

    /// Makes a change on this device. Note bodies go through `editNote`.
    @discardableResult
    public func perform(_ kind: Op.Kind, on ref: RecordRef) throws -> Op {
        if case .noteEdit = kind { throw OpError.invalid("use editNote") }
        return try db.write { db in
            if case .purge = kind { return try purge(ref, db) }
            let op = Op(actor: actor, record: ref, kind: kind, clock: try tick(db))
            try OpValidator.validate(op)
            if case .create = kind {} else if try viewState(ref, db) == nil { throw OpError.notFound }
            try enqueue(op, db)
            try rebuild(ref, db)
            try resendRefused(changed: ref, db)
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
    ///
    /// `seen` is the text the editor last took from the replica, when it may be behind: a pull can land between two
    /// keystrokes. The edit is then merged into what's shown now, against what was seen, so it can't undo the other
    /// change.
    @discardableResult
    public func editNote(_ ref: RecordRef, body: String, seen: String? = nil) throws -> Op {
        try db.write { db in
            guard let shown = try viewState(ref, db) else { throw OpError.notFound }
            let shownBody = shown.fields[Schema.body]?.string ?? ""
            if let seen, !seen.isExactly(shownBody) {
                let op = Op(actor: actor, record: ref, kind: .noteEdit(baseRevision: try snapshot(ref, db)?.revision ?? 0, body: body, baseBody: seen),
                            clock: try tick(db))
                try enqueue(op, db)
                try rebuild(ref, db)
                try resendRefused(changed: ref, db)
                return op
            }
            var base = (try snapshot(ref, db)?.revision ?? 0, shownBody)
            let last = try Row.fetchOne(db, sql: """
                SELECT local, op, is_note_edit, sent, acked_seq FROM outbox WHERE type = ? AND id = ? ORDER BY local DESC LIMIT 1
                """, arguments: [ref.type.rawValue, ref.id.uuidString])
            if let last, last["is_note_edit"] as Bool, !(last["sent"] as Bool), (last["acked_seq"] as Int64?) == nil,
               case .noteEdit(let r, let incoming, let b?) = try JSON.decode(Op.self, last["op"]).kind, incoming.isExactly(shownBody) {
                base = (r, b)
                try db.execute(sql: "DELETE FROM outbox WHERE local = ?", arguments: [last["local"] as Int64])
            }
            let op = Op(actor: actor, record: ref, kind: .noteEdit(baseRevision: base.0, body: body, baseBody: base.1), clock: try tick(db))
            try enqueue(op, db)
            try rebuild(ref, db)
            try resendRefused(changed: ref, db)
            return op
        }
    }

    /// Deletes a record in the Trash for good. Its content leaves this device at once: the snapshot keeps only a
    /// tombstone, and unsent or acknowledged ops that carry its content are dropped (they'd change nothing once it's
    /// purged), as are refused ones. Ops already handed to a push stay until the server answers them, since it may
    /// have them already. A record the server has never seen goes without a trace: there's nothing to purge there.
    private func purge(_ ref: RecordRef, _ db: Database) throws -> Op {
        guard let shown = try viewState(ref, db) else { throw OpError.notFound }
        guard shown.deleted, !shown.purged else { throw OpError.invalid("only things in the Trash can be deleted for good") }
        let op = Op(actor: actor, record: ref, kind: .purge, clock: try tick(db))
        try OpValidator.validate(op)
        let snap = try snapshot(ref, db)
        let inFlight = try Bool.fetchOne(db, sql: """
            SELECT EXISTS (SELECT 1 FROM outbox WHERE type = ? AND id = ? AND (sent = 1 OR acked_seq IS NOT NULL))
            """, arguments: [ref.type.rawValue, ref.id.uuidString]) ?? false
        if snap == nil && !inFlight {
            try db.execute(sql: "DELETE FROM outbox WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
            try forgetRejected(ref, db)
            try rebuild(ref, db)
            try dropAttachments(of: ref, db)
            return op
        }
        try forgetContent(of: ref, db)
        if let snap {
            try db.execute(sql: "UPDATE snapshot SET state = ? WHERE type = ? AND id = ?",
                           arguments: [JSON.encode(snap.purging(clock: op.clock, by: actor)), ref.type.rawValue, ref.id.uuidString])
            // Or it would be sent back to a server that lost it.
            try db.execute(sql: "UPDATE lost SET state = ? WHERE type = ? AND id = ?",
                           arguments: [JSON.encode(snap.purging(clock: op.clock, by: actor)), ref.type.rawValue, ref.id.uuidString])
        }
        try enqueue(op, db)
        try rebuild(ref, db)
        try dropAttachments(of: ref, db)
        return op
    }

    /// What was attached to something deleted for good, and never sent, goes with it, or its bytes would still be
    /// uploaded. The server decides about what it has or may have.
    private func dropAttachments(of owner: RecordRef, _ db: Database) throws {
        let ids = try String.fetchAll(db, sql: """
            SELECT id FROM (SELECT id FROM outbox WHERE type = 'attachment' UNION SELECT id FROM rejected WHERE type = 'attachment') a
            WHERE NOT EXISTS (SELECT 1 FROM outbox o WHERE o.type = 'attachment' AND o.id = a.id AND (o.sent = 1 OR o.acked_seq IS NOT NULL))
              AND NOT EXISTS (SELECT 1 FROM snapshot s WHERE s.type = 'attachment' AND s.id = a.id)
            """)
        for ref in ids.compactMap(UUID.init(uuidString:)).map({ RecordRef(.attachment, $0) }) {
            guard try viewState(ref, db)?.fields["owner"]?.string.flatMap(Schema.parseRef) == owner else { continue }
            try db.execute(sql: "DELETE FROM outbox WHERE type = 'attachment' AND id = ?", arguments: [ref.id.uuidString])
            try forgetRejected(ref, db)
            try rebuild(ref, db)
        }
    }

    private func enqueue(_ op: Op, _ db: Database) throws {
        let isNoteEdit = if case .noteEdit = op.kind { true } else { false }
        try db.execute(sql: "INSERT INTO outbox (op_id, type, id, op, is_note_edit) VALUES (?, ?, ?, ?, ?)",
                       arguments: [op.id.uuidString, op.record.type.rawValue, op.record.id.uuidString, JSON.encode(op), isNoteEdit])
    }

    /// Drops local ops that carry a purged record's content, except those a push may have delivered already, and
    /// refused ones.
    private func forgetContent(of ref: RecordRef, _ db: Database) throws {
        let rows = try Row.fetchAll(db, sql: """
            SELECT local, op FROM outbox WHERE type = ? AND id = ? AND (sent = 0 OR acked_seq IS NOT NULL)
            """, arguments: [ref.type.rawValue, ref.id.uuidString])
        for row in rows where try JSON.decode(Op.self, row["op"]).carriesContent {
            try db.execute(sql: "DELETE FROM outbox WHERE local = ?", arguments: [row["local"] as Int64])
        }
        try forgetRejected(ref, db)
    }

    private func forgetRejected(_ ref: RecordRef, _ db: Database) throws {
        try db.execute(sql: "DELETE FROM rejected WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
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

    /// Whether changes made here to a record haven't yet come back in a pull, so what the server makes of them isn't known.
    public func isAwaitingDelivery(_ ref: RecordRef) throws -> Bool {
        try db.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM outbox WHERE type = ? AND id = ?)", arguments: [ref.type.rawValue, ref.id.uuidString]) ?? false
        }
    }

    /// A record as the server last sent it, without what's been changed here since. nil when it never has.
    public func serverRecord(_ ref: RecordRef) throws -> RecordState? { try db.read { try snapshot(ref, $0) } }

    /// Records the server's answers. Applied ops stay in the view until the pull that carries them; refused ones go
    /// now, except a refused create, which is kept in view with the refusal (see `rejectedChanges`).
    ///
    /// Ops refused because this device's clock was ahead are held, not refused: they and everything after them are
    /// stamped again. Returns whether that happened, so the caller can send them again, but not forever.
    @discardableResult
    public func acknowledge(_ results: [UUID: OpResult]) throws -> Bool {
        try db.write { db in
            var ahead: HLC?
            for row in try Row.fetchAll(db, sql: "SELECT op_id, op FROM outbox WHERE acked_seq IS NULL ORDER BY local") {
                guard let id = UUID(uuidString: row["op_id"]), let result = results[id] else { continue }
                if let seq = result.seq {
                    let clashed = if case .merged(_, let conflicts) = result { conflicts > 0 } else { false }
                    try db.execute(sql: "UPDATE outbox SET acked_seq = ?, clashed = ? WHERE op_id = ?", arguments: [seq, clashed, id.uuidString])
                } else if case .rejected(let code, let reason) = result {
                    let op = try JSON.decode(Op.self, row["op"])
                    if Self.isClockRefusal(code: code, reason: reason) { ahead = min(ahead ?? op.clock, op.clock); continue }
                    try refuse(op, code: code, reason: reason, db)
                }
            }
            if let ahead { try restamp(from: ahead, db) }
            return ahead != nil
        }
    }

    private func refuse(_ op: Op, code: String, reason: String, _ db: Database) throws {
        // Refusing the create of the same record took this one along.
        try db.execute(sql: "DELETE FROM outbox WHERE op_id = ?", arguments: [op.id.uuidString])
        guard db.changesCount > 0 else { return }
        // Two devices that both complete a repeating to-do offline create its next copy with the same
        // derived id. The server keeps the first; the second create is a duplicate, not a lost change.
        if case .create = op.kind, reason.hasSuffix("that record already exists") { return try rebuild(op.record, db) }
        // Sent back after a restore, and since then it went where this device can't see it, or for good.
        if case .create = op.kind, reason == OpError.elsewhereReason, try snapshot(op.record, db) == nil {
            try db.execute(sql: "DELETE FROM outbox WHERE type = ? AND id = ? AND local < 0", arguments: [op.record.type.rawValue, op.record.id.uuidString])
            try dropHidden(op.record, db)
            return try rebuild(op.record, db)
        }
        // Another device sent back the same text of a note after a restore.
        if op.isRecovered, reason.hasSuffix("op id already used") { return try rebuild(op.record, db) }
        // The snapshot was emptied when it was purged here, but the server still has the record: fetch it back.
        if case .purge = op.kind { try startResync(db) }
        try keepRefused(op, code: code, reason: reason, db)
        if case .create = op.kind, try snapshot(op.record, db) == nil {
            // Later changes to it can't succeed either, but with them the create might: made in the Inbox, say, and then
            // moved to a list this device syncs. So it goes again, once, whole.
            let later = try String.fetchAll(db, sql: "SELECT op FROM outbox WHERE type = ? AND id = ? AND acked_seq IS NULL",
                                            arguments: [op.record.type.rawValue, op.record.id.uuidString])
                .map { try JSON.decode(Op.self, $0).kind }
            if later.contains(.purge) {
                try db.execute(sql: "DELETE FROM outbox WHERE type = ? AND id = ?", arguments: [op.record.type.rawValue, op.record.id.uuidString])
                try forgetRejected(op.record, db)
            } else if !later.isEmpty {
                try resend(op.record, code: code, reason: reason, db)
                return
            }
        }
        try rebuild(op.record, db)
    }

    /// The record is out of this device's sight. Changes made here that never reached the server are kept to show the person,
    /// not dropped.
    private func dropHidden(_ ref: RecordRef, _ db: Database) throws {
        try db.execute(sql: """
            INSERT OR REPLACE INTO rejected (op_id, type, id, op, code, reason)
            SELECT op_id, type, id, op, 'not_found', ? FROM outbox
            WHERE type = ? AND id = ? AND acked_seq IS NULL
            """, arguments: [Self.movedOutOfScope, ref.type.rawValue, ref.id.uuidString])
        try db.execute(sql: "DELETE FROM outbox WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
    }

    private func keepRefused(_ op: Op, code: String, reason: String, _ db: Database) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO rejected (op_id, type, id, op, code, reason) VALUES (?, ?, ?, ?, ?, ?)",
                       arguments: [op.id.uuidString, op.record.type.rawValue, op.record.id.uuidString, JSON.encode(op), code, reason])
    }

    /// Sends a record the server refused to create again, as one new create of what's shown now. One that's in the
    /// Trash isn't sent: it stays refused, and restoring it sends it.
    @discardableResult
    private func resend(_ ref: RecordRef, code: String, reason: String, _ db: Database) throws -> Op? {
        guard let shown = try viewState(ref, db) else { return nil }
        try db.execute(sql: "DELETE FROM outbox WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
        try forgetRejected(ref, db)
        let fields = shown.fields.filter { Schema.spec(ref.type, $0.key)?.serverOnly != true }
        let create = Op(actor: actor, record: ref, kind: .create(fields), clock: try tick(db))
        if shown.deleted {
            try keepRefused(create, code: code, reason: reason, db)
            try keepRefused(Op(actor: actor, record: ref, kind: .delete, clock: try tick(db)), code: code, reason: reason, db)
        } else {
            try enqueue(create, db)
        }
        try rebuild(ref, db)
        return create
    }

    /// After a change to a record the server refused to create, sends it again as it is now. A project or heading may
    /// be why others were refused, so those go again after it.
    private func resendRefused(changed ref: RecordRef, _ db: Database) throws {
        guard try snapshot(ref, db) == nil, let refused = try refusedCreates(db).first(where: { $0.op.record == ref }) else { return }
        try resend(ref, code: refused.code, reason: refused.reason, db)
        switch ref.type {
        case .area, .project, .folder, .heading:
            try resendAllRefused(db)
            try requeue(db) { $0.record != ref }
        // What belongs to it: its images, and links to and from it. One already waiting to go again goes after it.
        case .note, .todo:
            try resendAllRefused(db) { Self.belongs($0, to: ref) }
            try requeue(db) { Self.belongs($0, to: ref) }
        default: break
        }
    }

    /// Whether an op makes an attachment of `ref`, or a link to or from it.
    private static func belongs(_ op: Op, to ref: RecordRef) -> Bool {
        guard case .create(let f) = op.kind else { return false }
        return ["owner", "from", "to"].contains { f[$0]?.string.flatMap(Schema.parseRef) == ref }
    }

    /// Moves records that no push has taken yet to the end of the outbox, after what they may need, lists first.
    private func requeue(_ db: Database, matching: (Op) -> Bool) throws {
        let creates = try String.fetchAll(db, sql: """
            SELECT op FROM outbox o WHERE sent = 0 AND NOT EXISTS (SELECT 1 FROM outbox s WHERE s.type = o.type AND s.id = o.id AND (s.sent = 1 OR s.acked_seq IS NOT NULL))
            ORDER BY local
            """).map { try JSON.decode(Op.self, $0) }.filter { $0.kind.isCreate && matching($0) }
        for op in try listsFirst(creates, \.self, db) where try viewState(op.record, db)?.deleted == false {
            try resend(op.record, code: "", reason: "", db)
        }
    }

    /// Lists before what's in them, and a folder before those in it, whichever was made first.
    private func listsFirst<T>(_ all: [T], _ op: (T) -> Op, _ db: Database) throws -> [T] {
        func depth(_ ref: RecordRef) throws -> Int {
            guard ref.type == .folder else { return 0 }
            var at = try viewState(ref, db), depth = 0
            while depth < Placing.maxDepth, let id = at?.fields[Schema.folder]?.string.flatMap(UUID.init(uuidString:)) { (at, depth) = (try viewState(RecordRef(.folder, id), db), depth + 1) }
            return depth
        }
        return try all.map { x in (x, RecordType.allCases.firstIndex(of: op(x).record.type) ?? 0, try depth(op(x).record), op(x).clock) }
            .sorted { ($0.1, $0.2, $0.3) < ($1.1, $1.2, $1.3) }.map(\.0)
    }

    /// Sends every record the server refused to create again, or those `matching`, lists before what's in them.
    private func resendAllRefused(_ db: Database, matching: (Op) -> Bool = { _ in true }) throws {
        let refused = try listsFirst(refusedCreates(db).filter { matching($0.op) }, { $0.op }, db)
        for r in refused { try resend(r.op.record, code: r.code, reason: r.reason, db) }
    }

    /// Refused creates this device still shows, being the only place they are.
    private func refusedCreates(_ db: Database) throws -> [(op: Op, code: String, reason: String)] {
        try Row.fetchAll(db, sql: """
            SELECT op, code, reason FROM rejected r WHERE reason != ?
              AND NOT EXISTS (SELECT 1 FROM snapshot s WHERE s.type = r.type AND s.id = r.id)
            """, arguments: [Self.movedOutOfScope])
            .map { (op: try JSON.decode(Op.self, $0["op"]), code: $0["code"] as String, reason: $0["reason"] as String) }
            .filter { if case .create = $0.op.kind { true } else { false } }
    }

    /// Recovers from an error in this device's clock. The hybrid clock never goes back by itself, so after the time is
    /// corrected every change would carry the wrong time until the real one caught up. The clock starts again from the
    /// newest one the server has accepted, so edits still sort after everything they were made on top of, and the first
    /// op refused for its clock and every one after it get a new clock and id, in the order made. (The server answers a
    /// known id as it did before.) None of them can have been applied, since clocks only grow down the outbox.
    private func restamp(from first: HLC, _ db: Database) throws {
        let limit = HLC(millis: wallClock() + HybridClock.maxRemoteLeadMillis, counter: 0, node: "")
        let newest = try String.fetchOne(db, sql: """
            SELECT MAX(clock) FROM (
                SELECT c.value AS clock FROM snapshot s, json_each(s.state, '$.clocks') c
                UNION ALL SELECT json_extract(op, '$.clock') FROM outbox WHERE acked_seq IS NOT NULL OR json_extract(op, '$.clock') < ?
            ) WHERE clock < ?
            """, arguments: [first.description, limit.description])
        try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('clock', ?)", arguments: [newest ?? HLC.zero.description])

        // Older versions put clock refusals with the others; bring those back too.
        let refused = try Row.fetchAll(db, sql: "SELECT op, code, reason FROM rejected")
            .filter { Self.isClockRefusal(code: $0["code"], reason: $0["reason"]) }.map { $0["op"] as String }
        let waiting = try String.fetchAll(db, sql: "SELECT op FROM outbox WHERE acked_seq IS NULL AND json_extract(op, '$.clock') >= ?",
                                          arguments: [first.description])
        let ops = try (refused + waiting).map { try JSON.decode(Op.self, $0) }.sorted { $0.clock < $1.clock }
        for op in ops {
            try db.execute(sql: "DELETE FROM outbox WHERE op_id = ?", arguments: [op.id.uuidString])
            try db.execute(sql: "DELETE FROM rejected WHERE op_id = ?", arguments: [op.id.uuidString])
            try enqueue(Op(actor: op.actor, record: op.record, kind: op.kind, clock: try tick(db)), db)
        }
        for ref in Set(ops.map(\.record)) { try rebuild(ref, db) }
    }

    /// The cursor to pull from.
    public func cursor() throws -> Int64 {
        try db.read { db in try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'cursor'").flatMap { Int64($0) } ?? 0 }
    }

    /// The next page to ask the server for.
    public func nextPull(limit: Int = 500) throws -> PullRequest {
        try db.read { db in
            func meta(_ key: String) throws -> Int64? {
                try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = ?", arguments: [key]).flatMap { Int64($0) }
            }
            return PullRequest(since: try meta("cursor") ?? 0, limit: limit, startedAt: try meta("started_at"), seen: try seen(db))
        }
    }

    /// What to push next: `pending`, and what the server has told this device.
    public func nextPush(limit: Int = 200) throws -> PushRequest {
        PushRequest(ops: try pending(limit: limit), seen: try db.read { try seen($0) })
    }

    /// The newest sequence number the server has given here, in a pull or for a change it took that hasn't come back yet.
    private func seen(_ db: Database) throws -> Int64 {
        try Int64.fetchOne(db, sql: """
            SELECT MAX(COALESCE((SELECT CAST(value AS INTEGER) FROM meta WHERE key = 'cursor'), 0), COALESCE((SELECT MAX(acked_seq) FROM outbox), 0))
            """) ?? 0
    }

    // MARK: After the server was restored

    /// The server was restored from a backup, and lost changes this device has seen. Pulls start again from zero, and when
    /// that's done, what the server lost is sent back: see `sendBack`. Changes it had taken from here may be lost too, so
    /// they go again; it answers those it still has as it did before. An agent only starts again: nothing it was told is
    /// its own to send.
    public func rejoin(_ lost: LostHistory) throws {
        try db.write { db in
            if !actor.isAgent {
                // Restored again before this was done: the first copy has the most.
                try db.execute(sql: "INSERT OR IGNORE INTO lost (type, id, state, restore) SELECT type, id, state, ? FROM snapshot", arguments: [lost.restore])
                try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('rejoining', '1'), ('check_files', '1')")
            }
            for row in try Row.fetchAll(db, sql: "SELECT local, op, acked_seq, clashed FROM outbox") {
                let op = try JSON.decode(Op.self, row["op"]), seq = row["acked_seq"] as Int64?
                switch op.kind {
                case .noteEdit:
                    guard let seq, seq > lost.after ?? 0 else { continue }
                    // Another device may send back a text that has it. One that clashed was only partly in the note, and without
                    // knowing the restore there's no telling what was: then there's nothing to merge it from (0 is no
                    // restore), and what the note doesn't have of it is set aside.
                    let again = op.retaken(restore: row["clashed"] ? 0 : lost.restore ?? 0, seq: seq)
                    try db.execute(sql: "UPDATE outbox SET op = ?, op_id = ? WHERE local = ?", arguments: [JSON.encode(again), again.id.uuidString, row["local"] as Int64])
                case .review, .undoSession:
                    // Revisions made since the backup are numbered anew, so it could be about another one now, unless the
                    // backup has the note as it was here.
                    if case .review = op.kind, seq == nil, let after = lost.after, let was = try snapshot(op.record, db), was.seq <= after { continue }
                    try db.execute(sql: "DELETE FROM outbox WHERE local = ?", arguments: [row["local"] as Int64])
                default: continue
                }
            }
            try db.execute(sql: "UPDATE outbox SET acked_seq = NULL, clashed = 0")
            try startResync(db)
        }
    }

    /// Whether `rejoin` hasn't finished. Nothing should be pushed until then: what the server lost has to go first.
    public func isRejoining() throws -> Bool { try db.read { try isRejoining($0) } }

    private func isRejoining(_ db: Database) throws -> Bool { try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'rejoining'") != nil }

    /// Whether the server may have lost images and files with the rest, until `filesChecked`.
    public func needsFileCheck() throws -> Bool { try db.read { try String.fetchOne($0, sql: "SELECT value FROM meta WHERE key = 'check_files'") != nil } }
    public func filesChecked() throws { try db.write { try $0.execute(sql: "DELETE FROM meta WHERE key = 'check_files'") } }

    /// Queues what the server lost, ahead of the changes waiting here, which were made on top of it. Every value goes with
    /// the clock it was written with, so whatever is newer on the server stays, a deletion wins over what it deleted, and it
    /// makes no difference which device comes first or how many send the same.
    private func sendBack(_ db: Database) throws -> Set<RecordRef> {
        var held: [(was: RecordState, restore: Int64?)] = []
        for row in try Row.fetchAll(db, sql: "SELECT state, restore FROM lost") { held.append((try JSON.decode(RecordState.self, row["state"]), row["restore"])) }
        // Lists before what's in them.
        let order = Dictionary(uniqueKeysWithValues: RecordType.allCases.enumerated().map { ($1, $0) })
        let folders = Dictionary(uniqueKeysWithValues: held.filter { $0.was.ref.type == .folder }.map { ($0.was.ref.id, $0.was) })
        func depth(_ s: RecordState) -> Int {
            var at = s, depth = 0
            while depth < Placing.maxDepth, let id = at.fields[Schema.folder]?.string.flatMap(UUID.init(uuidString:)), let next = folders[id] { (at, depth) = (next, depth + 1) }
            return depth
        }
        let depths = folders.mapValues(depth)
        held.sort { (order[$0.was.ref.type]!, depths[$0.was.ref.id] ?? 0, $0.was.ref.id.uuidString) < (order[$1.was.ref.type]!, depths[$1.was.ref.id] ?? 0, $1.was.ref.id.uuidString) }
        let ops = try held.flatMap { try missing($0.was, restore: $0.restore, db) }
        let first = min(try Int64.fetchOne(db, sql: "SELECT MIN(local) FROM outbox") ?? 0, 0) - Int64(ops.count)
        for (i, op) in ops.enumerated() {
            // Marked sent, so that typing doesn't merge into one: it goes with exactly the text and clock it had.
            let isNoteEdit = if case .noteEdit = op.kind { true } else { false }
            try db.execute(sql: "INSERT OR IGNORE INTO outbox (local, op_id, type, id, op, is_note_edit, sent) VALUES (?, ?, ?, ?, ?, ?, 1)",
                           arguments: [first + Int64(i), op.id.uuidString, op.record.type.rawValue, op.record.id.uuidString, JSON.encode(op), isNoteEdit])
        }
        try db.execute(sql: "DELETE FROM lost")
        try db.execute(sql: "DELETE FROM meta WHERE key = 'rejoining'")
        return Set(held.map(\.was.ref))
    }

    /// The ops that make the server's record at least as new as `was`, in every field.
    private func missing(_ was: RecordState, restore: Int64?, _ db: Database) throws -> [Op] {
        // Its devices, agents and their sessions are the server's own to know.
        guard ![.device, .agent, .session].contains(was.ref.type) else { return [] }
        let now = try snapshot(was.ref, db)
        if now?.purged == true { return [] }
        func op(_ kind: Op.Kind, _ clock: HLC) -> Op { Op(actor: actor, record: was.ref, kind: kind, clock: clock) }
        let deletedAt = was.clocks[Schema.deleted] ?? .zero

        if let purgedAt = was.clocks[Schema.purged] {
            // An attachment goes with what it belongs to.
            guard Schema.purgeable.contains(was.ref.type), was.ref.type != .attachment else { return [] }
            // Another device may still hold it and send it back, so the server has to know it's gone, even if it never knew it.
            var ops: [Op] = []
            if now == nil { ops.append(op(.create(try placeholder(was.ref.type, db)), HLC(millis: 1, counter: 0, node: ""))) }
            if now?.deleted != true { ops.append(op(.delete, deletedAt)) }
            // Whatever waits here for it, its own purge included, has nothing left to change.
            try db.execute(sql: "DELETE FROM outbox WHERE type = ? AND id = ?", arguments: [was.ref.type.rawValue, was.ref.id.uuidString])
            return ops + [op(.purge, purgedAt)]
        }

        func isOurs(_ key: String) -> Bool { Schema.spec(was.ref.type, key).map { !$0.serverOnly } ?? false }
        // Written by a newer app. Those go on their own, so that a server that doesn't know one either refuses nothing else.
        func isNewer(_ key: String) -> Bool { !key.hasPrefix("_") && Schema.spec(was.ref.type, key) == nil }
        var ops: [Op] = []
        var known = now?.clocks ?? [:]
        if now == nil {
            let made = was.clocks.values.min() ?? .zero
            // A note's text follows, which says which of its texts that is.
            var fields = was.fields.filter { isOurs($0.key) }
            if was.ref.type == .note { fields[Schema.body] = "" }
            ops.append(op(.create(fields), made))
            // Another device may be first, with an older version, and this create refused: then the rest says what's newer.
            known = [Schema.deleted: made]
        }
        if was.ref.type == .note {
            let text = was.fields[Schema.body]?.string ?? "", shown = now?.fields[Schema.body]?.string ?? ""
            if text != shown || now == nil {
                ops.append(.recovered(text, seq: was.seq, over: shown, of: was.ref, restore: restore, clock: was.clocks[Schema.body] ?? deletedAt, actor: actor))
            }
        }
        var writes: [HLC: Fields] = [:], newer: [HLC: Fields] = [:]
        for (key, clock) in was.clocks where isOurs(key) && key != Schema.body && !(was.ref.type == .attachment && Schema.fixedAttachmentFields.contains(key)) {
            if clock > known[key] ?? .zero { writes[clock, default: [:]][key] = was.fields[key] ?? .null }
        }
        for (key, clock) in was.clocks where isNewer(key) && clock > known[key] ?? .zero { newer[clock, default: [:]][key] = was.fields[key] ?? .null }
        for w in [writes, newer] { ops += w.sorted { $0.key < $1.key }.map { op(.set($0.value), $0.key) } }
        if deletedAt > known[Schema.deleted] ?? .zero { ops.append(op(was.deleted ? .delete : .restore, deletedAt)) }
        return ops
    }

    /// The least a record can be made of, somewhere this device may put it.
    private func placeholder(_ type: RecordType, _ db: Database) throws -> Fields {
        let scope = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'scope'").map { try JSON.decode(Scope.self, $0) }
        let project = scope?.projects.first, area = scope?.areas.first
        let place: Fields = scope?.everything ?? true ? [:] : project.map { ["project": .ref($0)] } ?? area.map { ["area": .ref($0)] } ?? [:]
        return switch type {
        case .todo: place.merging(["title": "", "state": "canceled"]) { $1 }
        case .note: place.merging(["kind": "note"]) { $1 }
        case .folder: place.merging(["title": ""]) { $1 }
        case .heading: ["title": "", "project": .ref(project ?? .v7())]
        case .project: place.filter { $0.key == "area" }.merging(["title": ""]) { $1 }
        default: ["title": ""]
        }
    }

    /// Starts again from zero after the server answered `resyncRequired`. The cursor goes back to zero, and the
    /// snapshot is replaced as the pages arrive: once the last page of the pull from zero is applied, any record it
    /// didn't bring back is dropped. Until then the device keeps showing what it had, so nothing flickers. The outbox
    /// is kept, so changes made here that the server hasn't seen are still sent.
    public func resetForResync() throws {
        try db.write { try startResync($0) }
    }

    private func startResync(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM resync_seen")
        try db.execute(sql: "DELETE FROM meta WHERE key = 'started_at'")
        try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('cursor', '0'), ('resync', '1')")
    }

    /// Whether a pull from zero after `resetForResync` is still under way.
    public func isResyncing() throws -> Bool {
        try db.read { try String.fetchOne($0, sql: "SELECT value FROM meta WHERE key = 'resync'") != nil }
    }

    public func apply(_ pull: PullResponse) throws {
        try db.write { db in
            try catchUpClock(db)
            var touched = Set<RecordRef>()
            let scope = try pull.scope.map { try JSON.encode($0) }
            let known = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'scope'")
            if let scope, scope != known { try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('scope', ?)", arguments: [scope]) }
            let rejoining = try isRejoining(db)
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
                // Purged on another device: what's waiting here to change it would change nothing, and holds content.
                if state.purged { try forgetContent(of: state.ref, db) }
            }
            // An applied op is done once the snapshot holds its record at or past the op's sequence number.
            let delivered = "acked_seq <= COALESCE((SELECT json_extract(s.state, '$.seq') FROM snapshot s WHERE s.type = outbox.type AND s.id = outbox.id), -1)"
            for row in try Row.fetchAll(db, sql: "SELECT DISTINCT type, id FROM outbox WHERE \(delivered)") {
                if let type = RecordType(rawValue: row["type"]), let id = UUID(uuidString: row["id"]) { touched.insert(RecordRef(type, id)) }
            }
            try db.execute(sql: "DELETE FROM outbox WHERE \(delivered)")
            // Deleted for good: changes waiting here to it go too, not to the list of refused ones.
            for ref in pull.purged ?? [] {
                try db.execute(sql: "DELETE FROM outbox WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
                try forgetRejected(ref, db)
            }
            for ref in pull.hidden {
                for table in ["snapshot", "lost"] {
                    try db.execute(sql: "DELETE FROM \(table) WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
                }
                try dropHidden(ref, db)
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
                if rejoining {
                    for row in try Row.fetchAll(db, sql: "SELECT type, id FROM resync_seen") {
                        if let type = RecordType(rawValue: row["type"]), let id = UUID(uuidString: row["id"]) { touched.insert(RecordRef(type, id)) }
                    }
                    try touched.formUnion(sendBack(db))
                }
                try db.execute(sql: "DELETE FROM resync_seen")
                try db.execute(sql: "DELETE FROM meta WHERE key = 'resync'")
            }
            // Taken from here, and then moved out of sight before it ever came back.
            if !pull.more, !rejoining, pull.scope?.everything == false {
                for row in try Row.fetchAll(db, sql: """
                    SELECT DISTINCT type, id FROM outbox o WHERE acked_seq <= ? AND NOT EXISTS (SELECT 1 FROM snapshot s WHERE s.type = o.type AND s.id = o.id)
                    """, arguments: [pull.cursor]) {
                    guard let type = RecordType(rawValue: row["type"]), let id = UUID(uuidString: row["id"]) else { continue }
                    try dropHidden(RecordRef(type, id), db)
                    touched.insert(RecordRef(type, id))
                }
            }
            if !pull.more {
                try db.execute(sql: "DELETE FROM meta WHERE key = 'started_at'")
            } else if let head = pull.head {
                try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('started_at', ?)", arguments: [String(head)])
            }
            // After a restore the server's records are older than what's shown until the last page, when what it lost is put
            // back on top: notes on screen don't go back and forth.
            if !rejoining || !pull.more { for ref in touched { try rebuild(ref, db) } }
            // It may be allowed now what it was refused before.
            if let scope, let known, scope != known {
                // Ticking starts from the stored clock, so what was just seen has to be in it.
                try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('clock', ?)", arguments: [currentClock().description])
                try resendAllRefused(db)
            }
            try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('cursor', ?), ('clock', ?)",
                           arguments: [String(pull.cursor), currentClock().description])
        }
    }

    // MARK: Reading

    /// What the server lets this device see and change, as of the last pull. nil until a server has said.
    public func scope() throws -> Scope? {
        try db.read { try String.fetchOne($0, sql: "SELECT value FROM meta WHERE key = 'scope'") }.map { try JSON.decode(Scope.self, $0) }
    }

    public func record(_ ref: RecordRef) throws -> RecordState? {
        try db.read { try viewState(ref, $0) }
    }

    /// Records with a change since a time, deleted ones too, without decoding the rest.
    public func records(of types: Set<RecordType>, changedSince millis: UInt64) throws -> [RecordState] {
        try db.read { db in
            let names = types.map(\.rawValue).sorted(), since = HLC(millis: millis, counter: 0, node: "").description
            return try String.fetchCursor(db, sql: """
                SELECT state FROM view WHERE type IN (\(names.map { _ in "?" }.joined(separator: ", ")))
                    AND EXISTS (SELECT 1 FROM json_each(state, '$.clocks') WHERE value >= ?)
                """, arguments: StatementArguments(names) + [since]).map { try JSON.decode(RecordState.self, $0) }.reduce(into: []) { $0.append($1) }
        }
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

    /// Only those deleted, without decoding the rest.
    public func deletedRecords(_ type: RecordType) throws -> [RecordState] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT state FROM view WHERE deleted = 1 AND type = ?", arguments: [type.rawValue]).map { try JSON.decode(RecordState.self, $0) }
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

    /// A record's ops whose result this device hasn't pulled yet, sent or not, oldest first.
    public func unconfirmed(for ref: RecordRef) throws -> [Op] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT op FROM outbox WHERE type = ? AND id = ? ORDER BY local",
                                arguments: [ref.type.rawValue, ref.id.uuidString]).map { try JSON.decode(Op.self, $0) }
        }
    }

    /// Changes made here to one record that the server hasn't answered yet, newest first, for its History.
    public func unsent(for ref: RecordRef) throws -> [Op] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT op FROM outbox WHERE type = ? AND id = ? AND acked_seq IS NULL ORDER BY local DESC",
                                arguments: [ref.type.rawValue, ref.id.uuidString]).map { try JSON.decode(Op.self, $0) }
        }
    }

    public func rejected() throws -> [(op: Op, code: String, reason: String)] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM rejected").map { (try JSON.decode(Op.self, $0["op"]), $0["code"], $0["reason"]) }
        }
    }

    /// Changes the server refused, oldest first, to show the person. A record it refused to create is one change,
    /// whatever was done to it since, and none once it's in the Trash.
    public func rejectedChanges() throws -> [RejectedChange] {
        try db.read { db in
            let kept = Set(try refusedCreates(db).map(\.op.record))
            return try Row.fetchAll(db, sql: "SELECT op, code, reason FROM rejected")
                .map { (op: try JSON.decode(Op.self, $0["op"]), code: $0["code"] as String, reason: $0["reason"] as String) }
                .sorted { $0.op.clock < $1.op.clock }
                .compactMap { op, code, reason in
                    let shown = try viewState(op.record, db)
                    guard kept.contains(op.record) else { return RejectedChange(op: op, code: code, serverReason: reason, shown: shown, kept: false) }
                    guard case .create = op.kind, shown?.deleted == false else { return nil }
                    return RejectedChange(op: op, code: code, serverReason: reason, shown: shown, kept: true)
                }
        }
    }

    /// Forgets refused changes once the person has seen them. Unknown ids are ignored. For a record that's only on
    /// this device (`kept`), that erases it: delete it to the Trash instead, unless that's what's wanted.
    public func dismissRejected(_ ids: some Sequence<UUID>) throws {
        try db.write { db in
            for id in ids {
                let kept = try refusedCreates(db).first { $0.op.id == id }
                try db.execute(sql: "DELETE FROM rejected WHERE op_id = ?", arguments: [id.uuidString])
                if let ref = kept?.op.record {
                    try forgetRejected(ref, db)
                    try rebuild(ref, db)
                }
            }
        }
    }

    /// Makes a refused change again, as a new op with a new clock, and forgets the refusal. Only for changes whose
    /// `canRetry` is true. Returns the new op, which the next push sends.
    @discardableResult
    public func retryRejected(_ id: UUID) throws -> Op {
        try db.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT op, code, reason FROM rejected WHERE op_id = ?", arguments: [id.uuidString])
            else { throw OpError.notFound }
            let old = try JSON.decode(Op.self, row["op"])
            guard RejectedChange(op: old, code: row["code"], serverReason: row["reason"], shown: nil, kept: false).canRetry else {
                throw OpError.invalid("this change can't be sent again")
            }
            let ref = old.record
            if try refusedCreates(db).contains(where: { $0.op.id == id }), let op = try resend(ref, code: row["code"], reason: row["reason"], db) {
                return op
            }
            if case .create = old.kind {} else if try viewState(ref, db) == nil { throw OpError.notFound }
            let op = Op(actor: actor, record: ref, kind: old.kind, clock: try tick(db))
            try OpValidator.validate(op)
            try enqueue(op, db)
            // Never merged into, like a sent edit: what's shown now may not be what it was typed over.
            if case .noteEdit = op.kind { try db.execute(sql: "UPDATE outbox SET sent = 1 WHERE op_id = ?", arguments: [op.id.uuidString]) }
            try db.execute(sql: "DELETE FROM rejected WHERE op_id = ?", arguments: [id.uuidString])
            try rebuild(ref, db)
            return op
        }
    }

    /// The reason stored for local changes to a record that left this device's scope before they were sent.
    static let movedOutOfScope = "moved out of this device's areas"
    /// The server's reason for refusing a clock ahead of its own. Devices recognise it, so the wording can't change.
    static let clockTooFarAhead = "clock is too far ahead; check this device's time"

    static func isClockRefusal(code: String, reason: String) -> Bool { code == "invalid" && reason.contains("clock is too far ahead") }

    // MARK: Internals

    /// The next clock for a change made here. Called inside the write transaction, which holds the database's write
    /// lock, so the clock another process stored is read and passed before ticking: no two processes on this replica
    /// ever issue the same clock, or one older than a clock already issued.
    private func tick(_ db: Database) throws -> HLC {
        try catchUpClock(db)
        let now = withLock { clock.now() }
        try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('clock', ?)", arguments: [now.description])
        return now
    }

    /// Takes up the stored clock, which another process on this replica may have moved on, or back after an error in
    /// this device's time (`restamp`). Every clock issued is stored in the transaction that uses it.
    private func catchUpClock(_ db: Database) throws {
        guard let stored = try Self.storedClock(db) else { return }
        withLock { clock = HybridClock(node: clock.node, last: stored, wallClock: wallClock) }
    }

    private static func storedClock(_ db: Database) throws -> HLC? {
        try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'clock'").flatMap(HLC.init)
    }

    private func observe(_ clocks: some Sequence<HLC>) {
        withLock { for c in clocks { clock.observe(c) } }
    }

    private func currentClock() -> HLC { withLock { clock.last } }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    private func snapshot(_ ref: RecordRef, _ db: Database) throws -> RecordState? { try Self.snapshot(ref, db) }
    private func viewState(_ ref: RecordRef, _ db: Database) throws -> RecordState? { try Self.viewState(ref, db) }
    private func rebuild(_ ref: RecordRef, _ db: Database) throws { try Self.rebuild(ref, db) }

    private static func snapshot(_ ref: RecordRef, _ db: Database) throws -> RecordState? {
        try String.fetchOne(db, sql: "SELECT state FROM snapshot WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
            .map { try JSON.decode(RecordState.self, $0) }
    }

    private static func viewState(_ ref: RecordRef, _ db: Database) throws -> RecordState? {
        try String.fetchOne(db, sql: "SELECT state FROM view WHERE type = ? AND id = ?", arguments: [ref.type.rawValue, ref.id.uuidString])
            .map { try JSON.decode(RecordState.self, $0) }
    }

    /// Recomputes what the device shows for one record: the snapshot with this device's ops replayed through the shared reducer.
    /// A record the server refused to create stays in view, made from the refused ops: this device has the only copy.
    private static func rebuild(_ ref: RecordRef, _ db: Database) throws {
        var state = try snapshot(ref, db)
        var ops = try state != nil ? [] : String.fetchAll(db, sql: """
            SELECT op FROM rejected WHERE type = ? AND id = ? AND reason != ? ORDER BY json_extract(op, '$.clock')
            """, arguments: [ref.type.rawValue, ref.id.uuidString, movedOutOfScope])
        ops += try String.fetchAll(db, sql: "SELECT op FROM outbox WHERE type = ? AND id = ? ORDER BY local",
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
        try index(ref, state, db)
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

/// A change the server refused, as the interface shows it: which record, what kind of change and why. `title` and `text`
/// are content, to show the person or copy; never log them.
public struct RejectedChange: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case create, set, delete, restore, purge, noteEdit, review, undoSession
    }

    /// The refused op's id. Pass it to `dismissRejected` or `retryRejected`.
    public let id: UUID
    public let record: RecordRef
    public let kind: Kind
    /// The server's code, such as `invalid`, `forbidden` or `not_found`.
    public let code: String
    /// A short sentence for the person. Fixed text chosen by the code, never the server's wording, which may quote fields.
    public let reason: String
    /// When the change was made on this device.
    public let made: Date
    /// Whether sending it again could succeed: the refusal was temporary, or this device's clock was ahead.
    public let canRetry: Bool
    /// The server refused to create this record, so it's only on this device, which still shows it. Changing it (moving
    /// it to a list this device syncs, say) sends it again.
    public let kept: Bool
    /// What the record is called, if known.
    public let title: String?
    /// What was written: the whole record when `kept`, otherwise the text in the refused change. Empty when it had none.
    public let text: String

    init(op: Op, code: String, serverReason: String, shown: RecordState?, kept: Bool) {
        id = op.id
        record = op.record
        kind = switch op.kind {
        case .create: .create
        case .set: .set
        case .delete: .delete
        case .restore: .restore
        case .purge: .purge
        case .noteEdit: .noteEdit
        case .review: .review
        case .undoSession: .undoSession
        }
        self.code = code
        made = Date(timeIntervalSince1970: Double(op.clock.millis) / 1000)
        let clockAhead = ReplicaStore.isClockRefusal(code: code, reason: serverReason)
        let movedAway = serverReason == ReplicaStore.movedOutOfScope
        canRetry = clockAhead || ["agent_paused", "limit_reached"].contains(code)
        reason = switch code {
        case _ where clockAhead: "This device's clock was ahead of the server's."
        case _ where movedAway: "The item moved out of the areas this device syncs."
        case "invalid": "The server found the change invalid."
        case "forbidden": "This device isn't allowed to make this change."
        case "not_found" where kept: "This device doesn't sync the list it's in, so it's only here."
        case "too_large": "The change is too big to send."
        case "unsupported": "The server needs an update before it can take this change."
        case "not_found": "The item no longer exists on the server."
        case "agent_paused": "The agent was paused."
        case "limit_reached": "A server limit was reached."
        case "unsupported_version": "The change was made by an older version of Bureau."
        default: "The server refused the change."
        }
        self.kept = kept
        let written: Fields = switch op.kind {
        case .create(let f), .set(let f): f
        case .noteEdit(_, let body, _): [Schema.body: .string(body)]
        default: [:]
        }
        let fields = kept ? shown?.fields ?? written : written
        title = (shown?.fields["title"] ?? written["title"])?.string.flatMap { $0.isEmpty ? nil : $0 }
        let state = RecordState(ref: op.record, fields: fields, clocks: [:], deleted: false, createdBy: op.actor, updatedBy: op.actor, seq: 0)
        let parts = op.record.type == .folder ? (title: title ?? "", body: "") : ReplicaStore.searchText(state)
        text = [parts?.title, parts?.body].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
