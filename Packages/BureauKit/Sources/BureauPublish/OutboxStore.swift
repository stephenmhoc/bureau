import BureauCore
import BureauKit
import Foundation
import GRDB

/// The outbox on disk: posts waiting to go out, and what this device knows it has published. A file of its own beside
/// the replica rather than in it, because none of this syncs, and because the iPhone's replica closes to changes while
/// the app is in the background, which is when an answer can arrive.
final class OutboxStore: Sendable {
    private let db: DatabaseQueue
    private let url: URL?

    /// In memory without a `url`.
    init(url: URL?) throws {
        self.url = url
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            db = try DatabaseQueue(path: url.path)
        } else {
            db = try DatabaseQueue()
        }
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            // `n` keeps them in the order they were tapped.
            try db.execute(sql: """
                CREATE TABLE job (n INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE, json TEXT NOT NULL);
                CREATE TABLE receipt (note TEXT NOT NULL, site TEXT NOT NULL, json TEXT NOT NULL, PRIMARY KEY (note, site));
                CREATE TABLE attempt (note TEXT NOT NULL, site TEXT NOT NULL, json TEXT NOT NULL, PRIMARY KEY (note, site));
                """)
        }
        try m.migrate(db)
    }

    func close() { try? db.close() }

    static func erase(_ url: URL) {
        for suffix in ["", "-journal", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }

    private static func json(_ value: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }

    func jobs() throws -> [PublishJob] {
        try db.read { try String.fetchAll($0, sql: "SELECT json FROM job ORDER BY n") }.map { try JSONDecoder().decode(PublishJob.self, from: Data($0.utf8)) }
    }

    /// Adds jobs, or saves them as they are now, all or none.
    func save(_ jobs: [PublishJob]) throws {
        try db.write { db in for job in jobs { try Self.save(job, db) } }
    }

    private static func save(_ job: PublishJob, _ db: Database) throws {
        try db.execute(sql: "INSERT INTO job (id, json) VALUES (?, ?) ON CONFLICT (id) DO UPDATE SET json = excluded.json", arguments: [job.id.uuidString, try json(job)])
    }

    /// The post is on the site: the job goes and what's known of the post stays, in one step, with the jobs that were
    /// waiting for its address.
    func finish(_ job: PublishJob, _ post: Publication, followers: [PublishJob]) throws {
        try db.write { db in
            try Self.save(post, note: job.note, db)
            try db.execute(sql: "DELETE FROM job WHERE id = ?", arguments: [job.id.uuidString])
            try db.execute(sql: "DELETE FROM attempt WHERE note = ? AND site = ?", arguments: [job.note.uuidString, job.site])
            for f in followers { try Self.save(f, db) }
        }
    }

    /// Takes a job out, remembering tries that may have reached the site for the next one to look for.
    func cancel(_ job: PublishJob, followers: [PublishJob]) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM job WHERE id = ?", arguments: [job.id.uuidString])
            if !job.attempts.isEmpty {
                try db.execute(sql: "INSERT OR REPLACE INTO attempt (note, site, json) VALUES (?, ?, ?)", arguments: [job.note.uuidString, job.site, try Self.json(job.attempts)])
            }
            for f in followers { try Self.save(f, db) }
        }
    }

    func attempts(note: UUID, site: String) throws -> [PublishJob.Attempt] {
        let row = try db.read { try String.fetchOne($0, sql: "SELECT json FROM attempt WHERE note = ? AND site = ?", arguments: [note.uuidString, site]) }
        return try row.map { try JSONDecoder().decode([PublishJob.Attempt].self, from: Data($0.utf8)) } ?? []
    }

    func remember(_ post: Publication, note: UUID) throws { try db.write { try Self.save(post, note: note, $0) } }

    private static func save(_ post: Publication, note: UUID, _ db: Database) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO receipt (note, site, json) VALUES (?, ?, ?)", arguments: [note.uuidString, post.site, try json(Value.array([post.value]))])
    }

    /// What this device has published, by note.
    func receipts() throws -> [UUID: [Publication]] {
        var out: [UUID: [Publication]] = [:]
        for row in try db.read({ try Row.fetchAll($0, sql: "SELECT note, json FROM receipt") }) {
            guard let note = UUID(uuidString: row["note"]) else { continue }
            out[note, default: []] += Publication.list(try JSONDecoder().decode(Value.self, from: Data((row["json"] as String).utf8)))
        }
        return out
    }
}
