import BureauCore
import Foundation
import GRDB

/// The bytes one attachment names, for a caller who may have them.
public struct BlobGrant: Sendable, Equatable {
    public let blob: String
    /// The size of the ciphertext.
    public let bytes: Int
    /// Whether the server has it.
    public let stored: Bool
}

/// Which blobs exist and who may have them. The bytes are files; see `BlobFiles` in the server.
extension ServerStore {
    /// How long a blob no attachment names any more is kept. Backups are kept as long, so whichever one is restored,
    /// the blobs its attachments name are still there. A device that was offline may also still name it.
    public static let unusedBlobDays = 30
    /// How long an attachment that nothing written anywhere mentions is kept. A device that's been offline for
    /// months may yet send a note that shows it.
    public static let unusedAttachmentDays = 90
    /// How long a removed blob's row is kept, for the backups to delete their copy by. They do that once no backup they
    /// keep is from before the removal, so this must be well over the longest they may be kept (docs/BACKUPS.md: 80 days).
    static let removedBlobDays = 120

    /// What an attachment names, if the caller may read it: the same rule as for the record itself, which follows what
    /// the attachment belongs to. Throws `outOfScope` for one that doesn't exist or isn't the caller's to see, alike.
    /// - Parameter uploading: only devices add files; an agent gets `forbidden`.
    public func blobGrant(for attachment: UUID, as principal: Principal, uploading: Bool) throws -> BlobGrant {
        if case .agent(let policy, _) = principal {
            if policy.revoked { throw PullError.revoked }
            if policy.paused { throw PullError.agentPaused }
            if uploading { throw OpError.forbidden("agents can't add files") }
        }
        let ref = RecordRef(.attachment, attachment)
        return try db.read { db in
            let scope = principal.scope, lookup = { (ref: RecordRef) in self.current(ref, db) }
            guard let record = lookup(ref), principal.mayRead(record, lookup: lookup),
                  Placing.placements(of: ref, fields: record.fields, lookup: { lookup($0)?.fields }).allSatisfy(scope.contains),
                  let blob = record.fields["blob"]?.string, Blob.isValidID(blob), let size = record.fields["size"]?.int,
                  (0...Int64(Blob.maxPlainBytes)).contains(size)
            else { throw OpError.outOfScope }
            let stored = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM blob WHERE id = ? AND removed_at IS NULL)", arguments: [blob]) ?? false
            return BlobGrant(blob: blob, bytes: Int(size) + Blob.overhead, stored: stored)
        }
    }

    /// Notes that the server has a blob. `inPlace` puts its file there, or checks it's there, while nothing can be sweeping;
    /// if it returns false nothing is noted.
    @discardableResult
    public func blobStored(_ id: String, bytes: Int, now: Date = Date(), inPlace: () throws -> Bool) throws -> Bool {
        try db.write { db in
            guard try inPlace() else { return false }
            try Self.noteBlob(id, bytes: bytes, now: now, db)
            return true
        }
    }

    /// Takes back a blob that was stored for something that then didn't come about.
    public func dropBlob(_ id: String, remove: () -> Void) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM blob WHERE id = ?1 AND NOT EXISTS (SELECT 1 FROM record WHERE type = 'attachment' AND json_extract(fields, '$.blob') = ?1)", arguments: [id])
            if db.changesCount > 0 { remove() }
        }
    }

    public func blobBytes() throws -> Int {
        try db.read { try Int.fetchOne($0, sql: "SELECT COALESCE(SUM(bytes), 0) FROM blob WHERE removed_at IS NULL") ?? 0 }
    }

    private static func noteBlob(_ id: String, bytes: Int, now: Date, _ db: Database) throws {
        try db.execute(sql: """
            INSERT INTO blob (id, bytes, stored_at) VALUES (?, ?, ?)
            ON CONFLICT (id) DO UPDATE SET bytes = excluded.bytes, stored_at = excluded.stored_at, unused_since = NULL, removed_at = NULL
            """, arguments: [id, bytes, millis(now)])
    }

    static func millis(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

    /// The daily tidy. Makes the table match the files there are (after a restore they can differ), purges attachments
    /// nothing has shown for a long time, and deletes the files of blobs that have gone unused. Returns how many.
    ///
    /// It works in short steps, since everyone waits while the database is in use, and a step may find that things have
    /// changed since the one before. So whatever it's about to take away, it looks at again in the step that does it: a
    /// file is stored, and an attachment made or shown, under the same lock.
    /// - Parameters:
    ///   - files: every blob file, with its size.
    ///   - size: one file's size now, or nil if it isn't there.
    ///   - remove: deletes one.
    public func sweepBlobs(files: () throws -> [String: Int], size: ((String) -> Int?)? = nil, now: Date = Date(), remove: (String) -> Void) throws -> Int {
        let files = try files(), size = size ?? { files[$0] }
        let at = Self.millis(now), day: Int64 = 86_400_000
        let known = Set(try db.read { try String.fetchAll($0, sql: "SELECT id FROM blob WHERE removed_at IS NULL") })
        try inSteps(files.keys.filter { !known.contains($0) }) { id, db in
            guard let bytes = size(id), try !Self.isStored(id, db) else { return }
            try Self.noteBlob(id, bytes: bytes, now: now, db)
        }
        // Gone from the disk: say so, and it can be sent again.
        try inSteps(known.filter { files[$0] == nil }) { id, db in
            if size(id) == nil { try db.execute(sql: "DELETE FROM blob WHERE id = ? AND removed_at IS NULL", arguments: [id]) }
        }

        // Attachments that no text shows, neither a note's, now or in an old version of it, nor a to-do's or a list's.
        let other = try mentionedOutsideNotes()
        let unused = Dictionary(uniqueKeysWithValues: try db.read { try Row.fetchAll($0, sql: "SELECT id, since FROM unused_attachment") }
            .map { ($0["id"] as String, $0["since"] as Int64) })
        var after = "", due: [String] = [], fresh: [String] = [], shown: [String] = []
        while true {
            let page = try db.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT id, \(Self.isUnshown) AS unshown FROM record a WHERE type = 'attachment' AND id > ? AND json_extract(clocks, '$._purged') IS NULL ORDER BY id LIMIT 500
                    """, arguments: [after]).map { (id: $0["id"] as String, unshown: $0["unshown"] as Bool) }
            }
            guard let last = page.last else { break }
            after = last.id
            for (id, unshown) in page {
                if !unshown || other.contains(id) { if unused[id] != nil { shown.append(id) } }
                else if let since = unused[id] { if at - since >= Int64(Self.unusedAttachmentDays) * day { due.append(id) } }
                else { fresh.append(id) }
            }
        }
        try inSteps(shown) { try $1.execute(sql: "DELETE FROM unused_attachment WHERE id = ?", arguments: [$0]) }
        try inSteps(fresh) { try $1.execute(sql: "INSERT OR IGNORE INTO unused_attachment (id, since) VALUES (?, ?)", arguments: [$0, at]) }
        if !due.isEmpty {
            let start = try currentSeq(), others = try mentionedOutsideNotes()
            try inSteps(due) { id, db in
                guard !others.contains(id), let uuid = UUID(uuidString: id), let a = try self.load(RecordRef(.attachment, uuid), db), !a.purged,
                      try Bool.fetchOne(db, sql: "SELECT \(Self.isUnshown) FROM record a WHERE type = 'attachment' AND id = ?", arguments: [id]) ?? false,
                      try !Self.isMentionedOutsideNotes(uuid, since: start, db) else { return }
                try self.purgeAttachment(a, clock: HLC(millis: UInt64(max(0, at)), counter: 0, node: "server"), now: now, db)
            }
        }

        // Blobs that no attachment names.
        let (used, start) = try db.read { db in
            (Set(try String.fetchAll(db, sql: "SELECT json_extract(fields, '$.blob') FROM record WHERE type = 'attachment' AND json_extract(fields, '$.blob') IS NOT NULL")),
             try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM oplog") ?? 0)
        }
        let blobs = try db.read { try Row.fetchAll($0, sql: "SELECT id, unused_since FROM blob WHERE removed_at IS NULL") }
            .map { (id: $0["id"] as String, since: $0["unused_since"] as Int64?) }
        try inSteps(blobs.filter { used.contains($0.id) && $0.since != nil }) { try $1.execute(sql: "UPDATE blob SET unused_since = NULL WHERE id = ?", arguments: [$0.id]) }
        try inSteps(blobs.filter { !used.contains($0.id) && $0.since == nil }) { try $1.execute(sql: "UPDATE blob SET unused_since = ? WHERE id = ?", arguments: [at, $0.id]) }
        var removed = 0
        try inSteps(blobs.filter { b in !used.contains(b.id) && b.since.map { at - $0 >= Int64(Self.unusedBlobDays) * day } ?? false }) { b, db in
            // Named again since it was looked for, or stored again, which begins its time afresh.
            let isNamed = try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM record WHERE seq > ? AND type = 'attachment' AND json_extract(fields, '$.blob') = ?)
                """, arguments: [start, b.id]) ?? true
            guard !isNamed else { return }
            try db.execute(sql: "UPDATE blob SET removed_at = ? WHERE id = ? AND unused_since = ? AND removed_at IS NULL", arguments: [at, b.id, b.since])
            guard db.changesCount > 0 else { return }
            remove(b.id)
            removed += 1
        }
        try db.write { try $0.execute(sql: "DELETE FROM blob WHERE removed_at < ?", arguments: [at - Int64(Self.removedBlobDays) * day]) }
        return removed
    }

    /// How long one step of a daily job may keep everyone waiting, before it lets others in.
    static let stepTime = Duration.milliseconds(20)

    /// Does something to each of many, in transactions of about `stepTime`.
    func inSteps<T>(_ items: [T], _ body: (T, Database) throws -> Void) throws {
        var rest = items[...]
        while !rest.isEmpty {
            try db.write { db in
                let start = ContinuousClock.now
                repeat { try body(rest.removeFirst(), db) } while !rest.isEmpty && ContinuousClock.now - start < Self.stepTime
            }
        }
    }

    private static func isStored(_ id: String, _ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM blob WHERE id = ? AND removed_at IS NULL)", arguments: [id]) ?? false
    }

    /// Whether attachment `a` belongs to a note, or to nothing any more, and no version of a note shows it: any version
    /// counts, whoever wrote it, so that going back in a note's history finds its images, except an edit of an agent's
    /// that was undone. This only decides whether it's kept, for those who could see it anyway. The scans behind a
    /// handwritten note, and what belongs to something other than a note, are kept as long as their owner.
    private static let isUnshown = """
        (json_extract(a.fields, '$.pageLines') IS NULL
         AND NOT EXISTS (SELECT 1 FROM record o WHERE json_extract(o.clocks, '$._purged') IS NULL
            AND o.type = substr(json_extract(a.fields, '$.owner'), 1, instr(json_extract(a.fields, '$.owner'), '/') - 1)
            AND o.id = upper(substr(json_extract(a.fields, '$.owner'), instr(json_extract(a.fields, '$.owner'), '/') + 1))
            AND (o.type != 'note' OR json_extract(o.fields, '$.kind') = '\(NoteKind.handwritten.rawValue)'
                 OR upper(json_extract(o.fields, '$.scan.image')) = a.id))
         AND NOT EXISTS (SELECT 1 FROM mention m JOIN revision r ON r.id = m.revision WHERE m.attachment = a.id AND COALESCE(r.review, '') != 'undone'))
        """

    /// The attachments shown by anything written that isn't a note's text, such as a to-do's notes. Read a page at a time.
    func mentionedOutsideNotes() throws -> Set<String> {
        var out = Set<String>()
        for type in RecordType.allCases where type != .attachment {
            var after = ""
            // A note's text is in its revisions; its title is all there is to look at here.
            let text = type == .note ? "COALESCE(json_extract(fields, '$.title'), '')" : "fields"
            while true {
                let page = try db.read { db in
                    try Row.fetchAll(db, sql: "SELECT id, CASE WHEN \(text) LIKE '%\(AttachmentLink.prefix)%' THEN \(text) END AS text FROM record WHERE type = ? AND id > ? ORDER BY id LIMIT 1000",
                                     arguments: [type.rawValue, after]).map { (id: $0["id"] as String, text: $0["text"] as String?) }
                }
                guard let last = page.last else { break }
                after = last.id
                for case let text? in page.map(\.text) { out.formUnion(AttachmentLink.ids(in: text).map(\.uuidString)) }
            }
        }
        return out
    }

    static func isMentionedOutsideNotes(_ id: UUID, since seq: Int64, _ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM record WHERE seq > ? AND type != 'attachment' AND fields LIKE ?)",
                          arguments: [seq, "%\(AttachmentLink.url(id))%"]) ?? true
    }

    /// Purging something takes its attachments with it, keys and all: from then on nobody can read their blobs.
    ///
    /// One that another note's text shows, because its link was copied there as text, becomes that note's instead, but
    /// only if that lets nobody see it who couldn't before, and only if it was I who put the link there, or kept an
    /// agent's edit that did. Otherwise writing a link would be a way to somebody else's image. What belonged to a to-do
    /// or a list goes with it: seeing those is another permission than seeing notes.
    /// - Parameter was: the owner as it was before.
    func purgeAttachments(of was: RecordState, clock: HLC, now: Date, _ db: Database) throws {
        let owner = was.ref, lookup = { (ref: RecordRef) in self.current(ref, db)?.fields }
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM record WHERE type = 'attachment' AND \(Self.reference("owner")) = ?",
                                    arguments: [owner.description.lowercased()])
        let places = Placing.placements(of: owner, fields: was.fields, lookup: lookup)
        for a in try rows.map(Self.state) where !a.purged {
            let showing = try owner.type != .note ? [] : String.fetchAll(db, sql: """
                SELECT DISTINCT r.note_id FROM mention m JOIN revision r ON r.id = m.revision WHERE m.attachment = ? AND r.note_id != ? ORDER BY r.note_id
                """, arguments: [a.ref.id.uuidString, owner.id.uuidString])
                .compactMap { try UUID(uuidString: $0).flatMap { try load(RecordRef(.note, $0), db) } }
                .filter { !$0.purged }.sorted { !$0.deleted && $1.deleted }
            let heir = try showing.first { note in
                guard AttachmentLink.ids(in: note.fields[Schema.body]?.string ?? "").contains(a.ref.id),
                      Placing.reveals(Placing.placements(of: note.ref, fields: note.fields, lookup: lookup), nothingBeyond: places) else { return false }
                return try isLinkMine(to: a.ref.id, in: note.ref.id, db)
            }
            guard let heir else { try purgeAttachment(a, clock: clock, now: now, db); continue }
            let top = max(clock, a.clocks.values.max() ?? .zero)
            let op = Op(actor: .system(job: "purge"), record: a.ref, kind: .set(["owner": .string(heir.ref.description)]),
                        clock: HLC(millis: top.millis, counter: top.counter &+ 1, node: top.node))
            _ = try commit(op, Reducer.reduce(op, a) { _ in nil }, isNew: false, now: now, db)
        }
    }

    /// Whether it was I who put the link to an attachment in a note's text, or kept the agent's edit that did. An undo
    /// that brings a link back makes it nobody else's than it was.
    private func isLinkMine(to attachment: UUID, in note: UUID, _ db: Database) throws -> Bool {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT r.actor, r.review, m.revision IS NOT NULL AS shows, json_extract(o.op, '$.kind.review') IS NOT NULL AS is_undo
            FROM revision r LEFT JOIN mention m ON m.revision = r.id AND m.attachment = ? LEFT JOIN oplog o ON o.seq = r.seq
            WHERE r.note_id = ? AND r.kind = 'edit' ORDER BY r.id
            """, arguments: [attachment.uuidString, note.uuidString])
        var isMine = false, wasShown = false
        while let row = try rows.next() {
            let shows: Bool = row["shows"], isUndo: Bool = row["is_undo"]
            if shows, !wasShown, !isUndo {
                isMine = if case .user? = Actor(row["actor"] as String) { true } else { row["review"] as String? == Revision.Review.kept.rawValue }
            }
            wasShown = shows
        }
        return isMine
    }

    func purgeAttachment(_ attachment: RecordState, clock: HLC, now: Date, _ db: Database) throws {
        var state = attachment
        var clock = max(clock, state.clocks[Schema.deleted] ?? .zero)
        for kind in (state.deleted ? [] : [Op.Kind.delete]) + [.purge] {
            clock = HLC(millis: clock.millis, counter: clock.counter &+ 1, node: clock.node)
            let op = Op(actor: .system(job: "purge"), record: state.ref, kind: kind, clock: clock)
            state = try commit(op, Reducer.reduce(op, state) { _ in nil }, isNew: false, now: now, db).state
        }
        try db.execute(sql: "DELETE FROM unused_attachment WHERE id = ?", arguments: [state.ref.id.uuidString])
    }
}
