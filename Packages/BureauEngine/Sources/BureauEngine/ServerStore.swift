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
            switch state.ref.type {
            case .area, .project, .heading, .todo:
                return policy.mayRead(state.ref.type, state.fields, createdBy: state.createdBy)
            case .folder:
                // Only what it's called: see `mayName`.
                return false
            case .note:
                let isIts = policy.mayRead(.note, state.fields, createdBy: state.createdBy)
                // Whether a purged note was in the journal is gone.
                return state.purged ? isIts && policy.mayRead(.note, ["kind": .string(NoteKind.journal.rawValue)], createdBy: state.createdBy) : isIts
            default:
                let keys = state.ref.type == .link ? ["from", "to"] : ["owner"]
                return depth < 4 && keys.allSatisfy { key in
                    state.fields[key]?.string.flatMap(Schema.parseRef).flatMap(lookup)
                        .map { mayRead($0, lookup: lookup, depth: depth + 1) } ?? false
                }
            }
        }
    }

    /// Whether the caller may know what an area, project or folder is called, though not what's to do in it or how it came to be
    /// so: an agent has to file what it makes somewhere, whoever made the list.
    func mayName(_ state: RecordState) -> Bool {
        guard case .agent(let policy, _) = self, [.area, .project, .folder].contains(state.ref.type), !state.purged else { return false }
        return files(policy) || state.ref.type != .folder && policy.mayAny(.read, .todos)
    }
    private func files(_ policy: AgentPolicy) -> Bool { policy.mayAny(.read, .notes) || policy.may(.create, .notes) }

    /// Whether the caller may ever have been sent a record of this type, and so could need to be told to drop one.
    func mayHold(_ type: RecordType) -> Bool {
        let wholeLibrary = Placing.wholeLibraryTypes.contains(type)
        switch self {
        case .system: return true
        case .device(_, let scope): return !wholeLibrary || scope.everything
        case .agent(let policy, _):
            let todos = policy.mayAny(.read, .todos), notes = policy.mayAny(.read, .notes) || policy.mayAny(.read, .journal)
            switch type {
            case .area, .project: return todos || files(policy)
            case .folder: return files(policy)
            case .heading, .todo: return todos
            case .note: return notes
            default: return !wholeLibrary && (notes || todos)
            }
        }
    }
}

public enum PullError: Error, Equatable {
    case agentPaused
    case revoked
    /// An app that doesn't know what to do about a restore may hold what this server lost, and one from before a type of record
    /// can't read an answer with one in it. It keeps what it has until it's updated.
    case updateRequired
}

/// The server's database: the record of truth, the op log, and every note revision.
public final class ServerStore: Sendable {
    public let db: DatabaseQueue
    /// Whether this was opened on a backup, which said so itself.
    public let beganAfterRestore: Bool
    /// Whose day it is while Settings names no time zone.
    let fallbackZone: TimeZone?
    /// Works out a repeating to-do's next copy when an agent completes one. Without it, agents can't.
    let nextCopy: NextCopyMaker?

    public init(path: String? = nil, timeZone: TimeZone? = nil, nextCopy: NextCopyMaker? = nil) throws {
        (fallbackZone, self.nextCopy) = (timeZone, nextCopy)
        var config = Configuration()
        config.foreignKeysEnabled = true
        // `BureauServer admin …` and the backup job open the same file from other processes; wait for their locks.
        config.busyMode = .timeout(10)
        db = if let path { try DatabaseQueue(path: path, configuration: config) } else { try DatabaseQueue(configuration: config) }
        try Self.migrator.migrate(db)
        beganAfterRestore = try db.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == Self.backupMark
        if beganAfterRestore { try beginAfterRestore() }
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
            for key in ["project", "heading", "owner", "from", "to"] {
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
        m.registerMigration("v7 restored") { db in
            // Each time this was restored from a backup: the last sequence number that backup had, and where it went on from.
            // `noticed` when nobody said so and a device gave it away, maybe some changes later.
            try db.execute(sql: "CREATE TABLE restored (start INTEGER PRIMARY KEY, after INTEGER NOT NULL, noticed INTEGER NOT NULL DEFAULT 0)")
        }
        m.registerMigration("v8 device pulls") { db in
            // What each device's pulls go by: the scope they began from zero with, and the last restore they went on from.
            try db.execute(sql: "CREATE TABLE device_pull (device TEXT PRIMARY KEY, scope TEXT NOT NULL, start INTEGER NOT NULL) WITHOUT ROWID")
            // Those that were here before go by the scope they have now.
            guard try db.tableExists("device") else { return }
            try db.execute(sql: "INSERT INTO device_pull (device, scope, start) SELECT name, scope, 0 FROM device WHERE revoked_at IS NULL")
        }
        m.registerMigration("v9 scan pages") { db in
            // Each handwritten page brought in: its note, the version of the page it shows (`hash`, and the attachment `image`),
            // and the title and transcript last given to the note, which say what in it is mine. `todos` are the hashes of its
            // to-do lines that have been dealt with; `waiting` when some haven't, because of the day's limit.
            try db.execute(sql: """
                CREATE TABLE scan_page (
                    document TEXT NOT NULL,
                    page TEXT NOT NULL,
                    note TEXT NOT NULL,
                    hash TEXT NOT NULL,
                    image TEXT,
                    title TEXT,
                    transcript TEXT,
                    todos TEXT NOT NULL DEFAULT '[]',
                    waiting INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (document, page)
                ) WITHOUT ROWID;
                CREATE INDEX scan_page_note ON scan_page(note);
                CREATE TABLE scan_book (id TEXT NOT NULL PRIMARY KEY, state TEXT NOT NULL) WITHOUT ROWID;
                """)
        }
        m.registerMigration("v10 scan notes sent back") { db in
            // Handwritten notes that a device with the whole library made here after a restore, which is sending them back. What
            // another says a page's note is called, or where it's filed, could be a way to that page.
            try db.execute(sql: "CREATE TABLE scan_sent (note TEXT NOT NULL PRIMARY KEY) WITHOUT ROWID")
        }
        m.registerMigration("v11 folders") { db in
            try db.execute(sql: "CREATE INDEX record_folder ON record(\(Self.reference(Schema.folder))) WHERE \(Self.reference(Schema.folder)) IS NOT NULL")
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

    // MARK: After a restore

    /// What the backups set `PRAGMA user_version` to in their copy, so that a server started on one knows it's behind what
    /// its devices have seen. Nothing else uses it.
    public static let backupMark = 1
    /// More than could ever be written between a backup and the restore of it.
    private static let restoreGap: Int64 = 1_000_000

    /// Goes on from a restored backup with sequence numbers no device has seen: those the lost changes had are never used
    /// again, so a cursor among them gives away that its device knows more than this server does. The time in microseconds
    /// is past any number given out before, whichever backup this was and however often one was restored.
    public func beginAfterRestore(now: Date = Date()) throws { try db.write { try beginAfterRestore(noticed: false, now: now, $0) } }

    private func beginAfterRestore(noticed: Bool, now: Date, _ db: Database) throws {
        let last = try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM oplog") ?? 0
        let start = max(last + Self.restoreGap, Self.millis(now) * 1000)
        let op = Op(actor: .system(job: "restore"), record: Schema.settings, kind: .set([:]), clock: HLC(millis: UInt64(Self.millis(now)), counter: 0, node: "server"))
        try db.execute(sql: """
            INSERT INTO oplog (seq, op_id, actor, record_type, record_id, op, before, result, at) VALUES (?, ?, ?, ?, ?, ?, '{}', ?, ?)
            """, arguments: [start, op.id.uuidString, op.actor.description, op.record.type.rawValue, op.record.id.uuidString, JSON.encode(op),
                             JSON.encode(OpResult.applied(seq: start)), Self.millis(now)])
        try db.execute(sql: "INSERT INTO restored (start, after, noticed) VALUES (?, ?, ?)", arguments: [start, last, noticed])
        try db.execute(sql: "PRAGMA user_version = 0")
    }

    /// Whether a device has seen changes this server lost. Those who don't say what they've seen don't know what to do
    /// about it, and go on as they are.
    private func lost(seen: Int64?, as principal: Principal, now: Date = Date()) throws -> LostHistory? {
        guard let seen, seen > 0 else { return nil }
        let (last, gap) = try db.read { db in
            (try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM oplog") ?? 0,
             try Row.fetchOne(db, sql: "SELECT start, after, noticed FROM restored WHERE after < ? AND start > ?", arguments: [seen, seen]))
        }
        if let gap {
            // Far past the backup's last, it's from what followed another restore, which this server knows nothing of.
            return !gap["noticed"] && seen - gap["after"] < Self.restoreGap ? LostHistory(restore: gap["start"], after: gap["after"]) : LostHistory()
        }
        guard seen > last else { return nil }
        // Restored by a hand that didn't say so. From now on the others can't miss it, once changes here have caught up with them.
        if case .device(_, let scope) = principal, scope.everything, seen < Self.millis(now) * 1000 {
            try db.write { db in
                guard try seen > Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM oplog") ?? 0 else { return }
                try beginAfterRestore(noticed: true, now: now, db)
            }
        }
        return LostHistory()
    }

    /// Apps up to 0.2.0 don't say what they've seen, only where a pull goes on from, and a change the server took from one may
    /// be newer than that. So after a restore each of them stops, holding what it has, until it's updated. One that's new goes on.
    private func checkOldPull(_ request: PullRequest, as principal: Principal) throws -> PullResponse? {
        guard request.seen == nil else { return nil }
        guard case .device(let name, _) = principal else {
            // An agent holds nothing of its own to send back.
            guard try lost(seen: request.since, as: principal) != nil else { return nil }
            return PullResponse(records: [], cursor: request.since, more: false, resyncRequired: true)
        }
        let mustUpdate = try db.read { db in
            try isBehind(name, db) && (request.since > 0 || Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM device_pull WHERE device = ?)", arguments: [name]) ?? false)
        }
        if try mustUpdate || lost(seen: request.since, as: principal) != nil { throw PullError.updateRequired }
        return nil
    }

    /// Whether a device hasn't pulled since this was last restored.
    private func isBehind(_ device: String, _ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT MAX(start) > COALESCE((SELECT start FROM device_pull WHERE device = ?), 0) FROM restored", arguments: [device]) ?? false
    }

    /// A push says even less, and its answer would carry a number from after the restore: the device couldn't tell any more
    /// that it had seen what was lost.
    private func checkOldPush(_ request: PushRequest, as principal: Principal, now: Date = Date()) throws {
        guard request.seen == nil, case .device(let name, let scope) = principal else { return }
        if try db.read({ try isBehind(name, $0) }) { throw PullError.updateRequired }
        // Nobody said this was restored, but only a server gives a note's revision, and this one hasn't got that far. A device
        // that doesn't see everything isn't told: it would learn how often a note it can't see was changed.
        guard scope.everything else { return }
        try db.write { db in
            let isAhead = try request.ops.contains { op in
                guard case .noteEdit(let base, _, _) = op.kind, base > 0 else { return false }
                let note = try load(op.record, db)
                return note?.purged != true && base > note?.revision ?? 0
            }
            if isAhead { try beginAfterRestore(noticed: true, now: now, db) }
        }
        if try db.read({ try isBehind(name, $0) }) { throw PullError.updateRequired }
    }

    /// Notes what a device pulls by. False when its scope has changed since it began: it has to start again, which gives it
    /// what it may see now, and drops the rest without a word about which records those are.
    private func notePull(_ request: PullRequest, as principal: Principal) throws -> Bool {
        guard case .device(let name, let scope) = principal else { return true }
        let (known, start) = try db.read { db in
            (try Row.fetchOne(db, sql: "SELECT scope, start FROM device_pull WHERE device = ?", arguments: [name]),
             try Int64.fetchOne(db, sql: "SELECT MAX(start) FROM restored") ?? 0)
        }
        let isSame = try known.map { try JSON.decode(Scope.self, $0["scope"]) == scope } ?? false
        if known != nil, !isSame, request.since > 0 { return false }
        guard !isSame || known?["start"] != start else { return true }
        try db.write { try $0.execute(sql: "INSERT OR REPLACE INTO device_pull (device, scope, start) VALUES (?, ?, ?)", arguments: [name, JSON.encode(scope), start]) }
        return true
    }

    /// Takes back a note's text from before a restore, or an edit that was taken before it. Several devices may each send a
    /// different one of the note's old texts, and edits that some of those have in them. So a text is merged from what's
    /// here of that history already: the backup's, the newest one sent back before it, and the edits taken again since.
    private func recover(_ op: Op, _ note: RecordState, _ db: Database) throws -> Reducer.Outcome {
        guard case .noteEdit(let seq, _, let shown) = op.kind, !note.purged else { return Reducer.Outcome(state: note) }
        let id = op.record.id.uuidString
        let ids = op.isRecovered ? Op.recoveredID : Op.retakenID
        guard let gap = try Row.fetchAll(db, sql: "SELECT start, after FROM restored").first(where: { ids(op.record, $0["start"], seq) == op.id }) else {
            return try recover(op, note, from: nil, db)
        }
        let start: Int64 = gap["start"], after: Int64 = gap["after"]
        // One made since the backup began as it was made, or, sent back, blank.
        let known = try Row.fetchOne(db, sql: """
            SELECT body, seq, rev, actor FROM revision WHERE note_id = ?1 AND kind = 'edit' AND (seq <= ?2 OR rev = 0) ORDER BY rev DESC LIMIT 1
            """, arguments: [id, after])
        // A newer one may have been thinned out, though `compact` keeps it: then this isn't what the backup had.
        let isOlder = try known.map { try Bool.fetchOne(db, sql: """
            SELECT EXISTS (SELECT 1 FROM oplog WHERE record_type = 'note' AND record_id = ? AND seq > ? AND seq <= ? AND json_type(before, '$.body') IS NOT NULL)
            """, arguments: [id, $0["seq"] as Int64, after]) ?? false } ?? false
        var body: String? = known?["body"]
        // One that the tablet's folder made again after the restore may say what the device never saw. Only what's in both is
        // sure to be from before.
        if let k = known, k["seq"] as Int64 > after, k["actor"] as String? == Actor.system(job: Self.scanJob).description, let made = body, case .noteEdit(_, let text, _) = op.kind {
            body = Self.shared(made, text)
        }
        var base: String? = isOlder ? nil : body, from = after, isMixed = false, again: [(seq: Int64, op: Op)] = []
        for text in try String.fetchAll(db, sql: "SELECT op FROM oplog WHERE record_type = 'note' AND record_id = ? AND seq > ? ORDER BY seq", arguments: [id, start]) {
            let sent = try JSON.decode(Op.self, text)
            guard case .noteEdit(let s, let body, _) = sent.kind else { continue }
            if sent.id == Op.recoveredID(op.record, restore: start, seq: s) {
                // Without its text, thinned out since, there's no telling what it said.
                if s > from { (base, from) = (sent == sent.redacted ? nil : body, s) }
            } else if sent.id == Op.retakenID(op.record, restore: start, seq: s) { again.append((s, sent)) }
            else if sent.isRecovered { isMixed = true }
        }
        // Someone sent back a text from another history, so what the note has in common with this one isn't known.
        if isMixed { base = nil }
        if from >= seq { return Reducer.Outcome(state: note) }
        guard op.isRecovered else { return try recover(op, note, from: isMixed ? nil : shown, db) }
        for (s, edit) in again.sorted(by: { $0.seq < $1.seq }) where s > from && s <= seq && base != nil {
            guard case .noteEdit(_, let body, let was?) = edit.kind, edit != edit.redacted else { base = nil; break }
            base = TextMerge.merge(base: was, current: base!, incoming: body).text
        }
        return try recover(op, note, from: base, db)
    }

    /// The lines of one text that are in another too, in the same order. None when they're too long to compare.
    static func shared(_ a: String, _ b: String) -> String {
        let lines = TextMerge.lines(a)
        guard let changes = TextMerge.changes(from: lines, to: TextMerge.lines(b)) else { return "" }
        let gone = Set(changes.flatMap(\.old))
        return lines.indices.filter { !gone.contains($0) }.map { lines[$0] }.joined()
    }

    /// From an unknown text nothing can be merged, and this one becomes a conflict copy, unless there's nothing in it that
    /// the note doesn't have or had, or nothing in the note at all.
    private func recover(_ op: Op, _ note: RecordState, from base: String?, _ db: Database) throws -> Reducer.Outcome {
        var base = base
        if base == nil, case .noteEdit(_, let text, _) = op.kind {
            let shown = note.fields[Schema.body]?.string ?? ""
            var lines = TextMerge.lines(shown)[...]
            let isInIt = TextMerge.lines(text).allSatisfy { line in
                guard let i = lines.firstIndex(of: line) else { return false }
                lines = lines[(i + 1)...]
                return true
            }
            let had = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM revision WHERE note_id = ? AND body = ?)", arguments: [op.record.id.uuidString, text])
            if isInIt || had == true { return Reducer.Outcome(state: note) }
            if shown.isEmpty, note.revision == 0 { base = "" }
        }
        return try Reducer.reduce(op.based(on: base), note) { _ in nil }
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

    static let referenceKeys = ["project", "folder", "heading", "owner", "from", "to"]
    /// A reference as it's indexed: written in lowercase, compared that way whatever wrote it. A query finds the index
    /// only by the same expression.
    static func reference(_ key: String) -> String { "lower(json_extract(fields, '$.\(key)'))" }
    /// Records that refer to one, for a WHERE clause; give it `referenceArguments`.
    static let refersTo = "(" + referenceKeys.map { "\(reference($0)) = ?" }.joined(separator: " OR ") + ")"
    static func referenceArguments(_ ref: RecordRef) -> StatementArguments {
        let id = ref.id.uuidString.lowercased(), text = ref.description.lowercased()
        return [id, id, id, text, text, text]
    }

    /// Rejections that may succeed later, so they aren't remembered against the op id.
    static let temporaryCodes: Set<String> = ["agent_paused", "limit_reached"]

    // MARK: Push

    /// Takes nothing from a device that has to send back what a restore lost first: later changes build on it.
    public func push(_ request: PushRequest, as principal: Principal) throws -> PushResponse {
        if let lost = try lost(seen: request.seen, as: principal) { return PushResponse(results: [:], lost: lost) }
        try checkOldPush(request, as: principal)
        return PushResponse(results: try push(request.ops, as: principal))
    }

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
        var op = Self.outOfItsFolder(sent.actor.isAgent ? sent.withoutBaseBody : sent)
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
            else {
                // One a device sends back after a restore: it's told, having had the record itself, that the server has it.
                if case .device = principal, case .create = op.kind { throw OpError.elsewhere }
                throw OpError.outOfScope
            }
        }

        // Where the record ends up must be in scope too, so nothing moves out of sight or in from elsewhere.
        var after = existing?.fields ?? [:]
        if case .create(let f) = op.kind { after.merge(f) { _, new in new } }
        if case .set(let f) = op.kind { after.merge(f) { _, new in new } }
        guard inScope(after) else { throw OpError.outOfScope }

        var changesMine = false
        if case .agent(let policy, _) = principal {
            let current = try existing.map { ExistingRecord(fields: $0.fields, createdBy: $0.createdBy, deleted: $0.deleted,
                                                                  changedByOwner: try op.record.type == .note ? isWrittenInByMe(op.record, db) : isChangedByMe(op.record, db)) }
            let placement = Placing.placements(of: op.record, fields: after, lookup: lookup).first ?? .init()
            try AccessCheck.check(op, agent: policy, existing: current, placement: placement, makesNextCopy: nextCopy != nil)
            changesMine = AccessCheck.changesMine(op, agent: policy, existing: current)
            try checkPointers(op, after, by: policy.name, as: principal, db)
        }

        op = try outOfFocus(op, existing, now: now, db)
        try refuseRepeat(op, now: now, db)
        try refuseSameFromAnother(op, as: principal, now: now, db)
        if op.actor.isAgent {
            op = try placedLast(op, db)
            op = Self.finished(op, existing?.fields, now: now)
        }
        let limited = AgentLimits.kind(of: op, existing: existing?.fields, changesMine: changesMine)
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
        let outcome = if op.isSentBack, let existing { try recover(op, existing, db) } else { try Reducer.reduce(op, existing) { rev in
            guard rev >= 0, let row = try? Self.revisionRow(note: op.record.id.uuidString, id: rev, db), (try? Self.revision(row, floor)) != nil else { return nil }
            return row["body"]
        } }
        if op.record.type == .folder, outcome.before[Schema.folder] != nil || existing == nil { try checkNesting(outcome.state, db) }
        if case .noteEdit = op.kind, op.actor.isAgent, !outcome.state.purged {
            try AccessCheck.checkMerged(outcome.state.fields[Schema.body]?.string ?? "", was: existing?.fields[Schema.body]?.string ?? "")
        }

        let committed = try commit(op, outcome, isNew: existing == nil, now: now, db)
        if op.actor.isAgent, let existing, outcome.before["state"] != nil, committed.state.fields["state"] == "completed" {
            try makeNextCopy(of: committed.state, was: existing, op, now: now, db)
        }
        if case .create(let f) = op.kind, op.record.type == .note, f["kind"]?.string == NoteKind.handwritten.rawValue, case .device = principal, scope.everything {
            try db.execute(sql: "INSERT OR IGNORE INTO scan_sent (note) SELECT ? WHERE EXISTS (SELECT 1 FROM restored)", arguments: [op.record.id.uuidString])
        }
        if let limited, limited != .needsYou || outcome.before["needsYou"] != nil, let agent = op.actor.agentName { try count(agent, limited, blocked: false, now: now, db) }
        if outcome.before[Schema.purged] != nil, let existing { try purgeAttachments(of: existing, clock: op.clock, now: now, db) }
        // Added on a device that hadn't heard its note was deleted for good.
        if case .create(let f) = op.kind, op.record.type == .attachment, let owner = f["owner"]?.string.flatMap(Schema.parseRef),
           try load(owner, db)?.purged == true {
            try purgeAttachment(committed.state, clock: op.clock, now: now, db)
        }
        return committed.result
    }

    /// Focus is for the day a to-do was put in it. An app from before it, and an agent that may not change it, moves one off Today
    /// without saying so, and it would be first again when that day comes.
    private func outOfFocus(_ op: Op, _ existing: RecordState?, now: Date, _ db: Database) throws -> Op {
        guard op.record.type == .todo, existing?.fields["focus"] == true, case .set(var f) = op.kind, let day = f["when"], f["focus"] == nil else { return op }
        // ISO dates are in order as text.
        guard day.string.map({ $0 > LocalDay.of(now, in: (try? timeZone(db)) ?? .gmt) }) ?? true else { return op }
        f["focus"] = false
        return Op(id: op.id, actor: op.actor, record: op.record, kind: .set(f), clock: op.clock, protocolVersion: op.protocolVersion)
    }

    /// An app from before folders says only which area and project a note goes to. That takes it out of any folder too, or the
    /// note would stay where it was, and be in two places at once.
    private static func outOfItsFolder(_ op: Op) -> Op {
        guard op.protocolVersion < RecordType.folder.since, op.record.type == .note, case .set(var f) = op.kind, f["area"] != nil || f["project"] != nil,
              f[Schema.folder] == nil else { return op }
        f[Schema.folder] = .null
        return Op(id: op.id, actor: op.actor, record: op.record, kind: .set(f), clock: op.clock, protocolVersion: op.protocolVersion)
    }

    /// Two devices can each move a folder into the other's while offline. The second of those is refused, or both would be nowhere.
    /// So is one that would put what's in it too deep.
    private func checkNesting(_ folder: RecordState, _ db: Database) throws {
        var at = folder, depth = 1
        while let id = at.fields[Schema.folder]?.string.flatMap(UUID.init(uuidString:)) {
            guard id != folder.ref.id else { throw OpError.invalid("a folder can't be inside itself") }
            depth += 1
            guard depth <= Schema.maxFolderDepth else { throw OpError.invalid("folders can't go that deep") }
            guard let next = try load(RecordRef(.folder, id), db) else { break }
            at = next
        }
        var level = [folder.ref.id]
        while true {
            level = try level.flatMap { try String.fetchAll(db, sql: "SELECT id FROM record WHERE type = 'folder' AND \(Self.reference(Schema.folder)) = ?", arguments: [$0.uuidString.lowercased()]) }
                .compactMap(UUID.init(uuidString:))
            guard !level.isEmpty else { return }
            depth += 1
            guard depth <= Schema.maxFolderDepth else { throw OpError.invalid("folders can't go that deep") }
        }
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
        // So can giving a to-do to an agent, which may then read what's attached to it.
        if !Placing.placementKeys.union(["assignee"]).isDisjoint(with: outcome.before.keys) || outcome.before[Schema.deleted] != nil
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
            try db.execute(sql: "UPDATE scan_page SET title = NULL, transcript = NULL, waiting = 0 WHERE note = ?", arguments: [ref.id.uuidString])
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

    /// - Parameter version: the protocol version the caller speaks.
    public func pull(_ request: PullRequest, as principal: Principal, version: Int = ProtocolVersion.current) throws -> PullResponse {
        if case .agent(let policy, _) = principal {
            if policy.revoked { throw PullError.revoked }
            if policy.paused { throw PullError.agentPaused }
        }
        if let lost = try lost(seen: request.seen, as: principal) { return PullResponse(records: [], cursor: request.since, more: false, lost: lost) }
        if let answer = try checkOldPull(request, as: principal) { return answer }
        guard try notePull(request, as: principal) else { return PullResponse(records: [], cursor: request.since, more: false, resyncRequired: true) }
        return try db.read { db in
            let lookup = { (ref: RecordRef) in self.current(ref, db) }
            func isPlaced(_ state: RecordState) -> Bool {
                Placing.placements(of: state.ref, fields: state.fields, lookup: { lookup($0)?.fields }).allSatisfy(principal.scope.contains)
            }
            // One it may not see is no reason to stop, and would say that it's there.
            for type in RecordType.allCases where type.since > version {
                for row in try Row.fetchAll(db, sql: "SELECT * FROM record WHERE type = ? AND seq > ?", arguments: [type.rawValue, request.since]) {
                    let state = try Self.state(row)
                    if !state.purged, isPlaced(state), principal.mayRead(state, lookup: lookup) || principal.mayName(state) { throw PullError.updateRequired }
                }
            }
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
            var visible: [RecordState] = [], hidden: [RecordRef] = [], purged: [RecordRef] = []
            for row in rows {
                let state = try Self.state(row)
                if state.ref.type.since > version { continue }
                // Nothing is left to say where a purged record was filed, so a caller who doesn't see everything is only
                // told to drop it.
                let placed = state.purged ? principal.scope.everything : isPlaced(state)
                if placed && principal.mayRead(state, lookup: lookup) {
                    visible.append(state)
                } else if placed && principal.mayName(state) {
                    visible.append(state.named)
                } else if request.since > 0, state.seq > (request.startedAt ?? 0), principal.mayHold(state.ref.type) {
                    // A device starting from nothing has nothing to drop, so it learns nothing about records it can't see.
                    // Nor is a record named that the caller can't have: it would say when I wrote something private.
                    switch try wasShown(state.ref, to: principal, at: request.since, db) {
                    case true?: hidden.append(state.ref)
                    case false?: continue
                    case nil where principal.actor.isAgent:
                        // Purged, so nothing says whether it could see it. It starts again rather than being told which.
                        return PullResponse(records: [], cursor: request.since, more: false, resyncRequired: true)
                    case nil: hidden.append(state.ref)
                    }
                    if state.purged { purged.append(state.ref) }
                }
            }
            let head = request.since == 0 ? try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM record") ?? 0 : nil
            // To the very end, which no record may be at just after a restore: a device would be told at once that there's more.
            let last = more ? 0 : try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM oplog") ?? 0
            let cursor = max(rows.last.map { $0["seq"] as Int64 } ?? request.since, last)
            let scope: Scope? = if case .device(_, let scope) = principal { scope } else { nil }
            return PullResponse(records: visible, hidden: hidden, cursor: cursor, more: more, scope: scope, purged: purged, head: head)
        }
    }

    /// Whether a caller that pulled up to `seq` was shown a record, as it was then. nil when it has been purged since, or
    /// something it's filed in has, and nothing is left to say.
    private func wasShown(_ ref: RecordRef, to principal: Principal, at seq: Int64, _ db: Database) throws -> Bool? {
        var isUnknown = false
        /// The record as it was after `seq`: as it is now, with what each later op replaced put back.
        func past(_ ref: RecordRef) -> RecordState? {
            guard case .success(let now) = Result(catching: { try load(ref, db) }) else { isUnknown = true; return nil }
            guard var state = now else { return nil }
            guard let rows = try? Row.fetchAll(db, sql: """
                SELECT before, json_type(op, '$.kind.create') IS NOT NULL AS made FROM oplog WHERE record_type = ? AND record_id = ? AND seq > ? ORDER BY seq DESC
                """, arguments: [ref.type.rawValue, ref.id.uuidString, seq]) else { isUnknown = true; return nil }
            if rows.contains(where: { $0["made"] }) { return nil }
            for row in rows {
                guard let before = try? JSON.decode(Fields.self, row["before"]) else { isUnknown = true; return nil }
                if before[Schema.purged] != nil { isUnknown = true; return nil }
                for (key, value) in before where !key.hasPrefix("_") { state.fields[key] = value.isNull ? nil : value }
            }
            return state.purged ? nil : state
        }
        // It made it itself since then.
        let makers = try String.fetchAll(db, sql: """
            SELECT actor FROM oplog WHERE record_type = ? AND record_id = ? AND seq > ? AND json_type(op, '$.kind.create') IS NOT NULL
            """, arguments: [ref.type.rawValue, ref.id.uuidString, seq])
        if makers.contains(where: { Actor($0).map(principal.owns) ?? false }) { return true }
        guard let was = past(ref) else { return isUnknown ? nil : false }
        let placed = Placing.placements(of: ref, fields: was.fields, lookup: { past($0)?.fields }).allSatisfy(principal.scope.contains)
        let shown = placed && (principal.mayRead(was, lookup: past) || principal.mayName(was))
        return shown ? true : isUnknown ? nil : false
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

private extension Op {
    /// After a restore: a text or an edit the server had before it.
    var isSentBack: Bool {
        guard case .noteEdit = kind else { return false }
        return isRecovered || (!actor.isAgent && id.uuid.6 >> 4 == 8)
    }

    /// The edit from another base, or from one nobody knows.
    func based(on base: String?) -> Op {
        guard case .noteEdit(_, let body, _) = kind else { return self }
        return Op(id: id, actor: actor, record: record, kind: .noteEdit(baseRevision: .max, body: body, baseBody: base), clock: clock, protocolVersion: protocolVersion)
    }
}

private extension RecordState {
    /// What it's called and where it is, and whether it's done with: nothing of what's in it.
    var named: RecordState {
        let keep: Set<String> = ["title", "area", "project", Schema.folder, "status", "sortKey", "holds"]
        var state = self
        state.fields = fields.filter { keep.contains($0.key) }
        state.clocks = clocks.filter { keep.contains($0.key) || $0.key == Schema.deleted }
        return state
    }
}
