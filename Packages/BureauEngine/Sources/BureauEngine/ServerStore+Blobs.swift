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
    /// How long a removed blob's row is kept, for the backups to delete their copy by.
    static let removedBlobDays = 60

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
    /// nothing has mentioned for a long time, and deletes the files of blobs that have gone unused. Returns how many.
    /// Files are listed and deleted while the table is locked, so one being stored can't be taken for one that's unused.
    /// - Parameters:
    ///   - files: every blob file, with its size.
    ///   - remove: deletes one.
    public func sweepBlobs(files: () throws -> [String: Int], now: Date = Date(), remove: (String) -> Void) throws -> Int {
        try db.write { db in
            let files = try files()
            let at = Self.millis(now), day: Int64 = 86_400_000
            let known = Set(try String.fetchAll(db, sql: "SELECT id FROM blob WHERE removed_at IS NULL"))
            for (id, bytes) in files where !known.contains(id) { try Self.noteBlob(id, bytes: bytes, now: now, db) }
            // Gone from the disk: say so, and it can be sent again.
            for id in known where files[id] == nil { try db.execute(sql: "DELETE FROM blob WHERE id = ?", arguments: [id]) }

            // Everything written anywhere, old revisions included, so going back in a note's history finds its images.
            var mentioned = Set<UUID>()
            for sql in ["SELECT fields FROM record WHERE type != 'attachment' AND fields LIKE '%bureau://attachment/%'",
                        "SELECT body FROM revision WHERE body LIKE '%bureau://attachment/%'"] {
                let texts = try String.fetchCursor(db, sql: sql)
                while let text = try texts.next() { mentioned.formUnion(AttachmentLink.ids(in: text)) }
            }
            var used = Set<String>()
            let attachments = try Row.fetchAll(db, sql: "SELECT * FROM record WHERE type = 'attachment'").map(Self.state).filter { !$0.purged }
            let unused = Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, since FROM unused_attachment")
                .map { ($0["id"] as String, $0["since"] as Int64) })
            for a in attachments {
                let id = a.ref.id.uuidString
                if mentioned.contains(a.ref.id) || !self.needsMention(a, db) {
                    if unused[id] != nil { try db.execute(sql: "DELETE FROM unused_attachment WHERE id = ?", arguments: [id]) }
                } else if let since = unused[id] {
                    if at - since >= Int64(Self.unusedAttachmentDays) * day {
                        try self.purgeAttachment(a, clock: HLC(millis: UInt64(max(0, at)), counter: 0, node: "server"), now: now, db)
                        continue
                    }
                } else {
                    try db.execute(sql: "INSERT INTO unused_attachment (id, since) VALUES (?, ?)", arguments: [id, at])
                }
                if let blob = a.fields["blob"]?.string { used.insert(blob) }
            }

            var removed = 0
            for row in try Row.fetchAll(db, sql: "SELECT id, unused_since FROM blob WHERE removed_at IS NULL") {
                let id: String = row["id"], since: Int64? = row["unused_since"]
                if used.contains(id) {
                    if since != nil { try db.execute(sql: "UPDATE blob SET unused_since = NULL WHERE id = ?", arguments: [id]) }
                } else if let since {
                    guard at - since >= Int64(Self.unusedBlobDays) * day else { continue }
                    try db.execute(sql: "UPDATE blob SET removed_at = ? WHERE id = ?", arguments: [at, id])
                    remove(id)
                    removed += 1
                } else {
                    try db.execute(sql: "UPDATE blob SET unused_since = ? WHERE id = ?", arguments: [at, id])
                }
            }
            try db.execute(sql: "DELETE FROM blob WHERE removed_at < ?", arguments: [at - Int64(Self.removedBlobDays) * day])
            return removed
        }
    }

    /// Whether an attachment is only worth keeping while some text shows it. The scans behind a handwritten note, and
    /// what belongs to something other than a note, are kept as long as their owner.
    private func needsMention(_ attachment: RecordState, _ db: Database) -> Bool {
        guard attachment.fields["pageLines"] == nil else { return false }
        guard let owner = attachment.fields["owner"]?.string.flatMap(Schema.parseRef) else { return true }
        guard let state = current(owner, db) else { return true }
        return owner.type == .note && state.fields["kind"]?.string != NoteKind.handwritten.rawValue
    }

    /// Purging something takes its attachments with it, keys and all: from then on nobody can read their blobs. One that
    /// another note's text shows, because its link was copied there as text, becomes that note's instead.
    func purgeAttachments(of owner: RecordRef, clock: HLC, now: Date, _ db: Database) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM record WHERE type = 'attachment' AND lower(json_extract(fields, '$.owner')) = ?",
                                    arguments: [owner.description.lowercased()])
        for a in try rows.map(Self.state) where !a.purged {
            let other = try String.fetchOne(db, sql: """
                SELECT id FROM record WHERE type = 'note' AND id != ? AND lower(fields) LIKE ? ORDER BY deleted, id LIMIT 1
                """, arguments: [owner.id.uuidString, "%bureau://attachment/\(a.ref.id.uuidString.lowercased())%"])
            guard let other = other.flatMap(UUID.init(uuidString:)) else { try purgeAttachment(a, clock: clock, now: now, db); continue }
            let top = max(clock, a.clocks.values.max() ?? .zero)
            let op = Op(actor: .system(job: "purge"), record: a.ref, kind: .set(["owner": .string(RecordRef(.note, other).description)]),
                        clock: HLC(millis: top.millis, counter: top.counter &+ 1, node: top.node))
            _ = try commit(op, Reducer.reduce(op, a) { _ in nil }, isNew: false, now: now, db)
        }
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
