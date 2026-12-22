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
            var config = Configuration()
            // What's sent or cancelled holds words and pictures from notes, so it's wiped rather than only let go.
            config.prepareDatabase { try $0.execute(sql: "PRAGMA secure_delete = ON") }
            db = try DatabaseQueue(path: url.path, configuration: config)
            // Restored from a backup, it would send what went out long ago.
            var folder = url.deletingLastPathComponent(), values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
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
        m.registerMigration("images") { db in
            // The pictures as they were when Publish was tapped, and where ones already on a site are.
            try db.execute(sql: """
                CREATE TABLE image (job TEXT NOT NULL, attachment TEXT NOT NULL, mime TEXT NOT NULL, data BLOB NOT NULL, PRIMARY KEY (job, attachment));
                CREATE TABLE upload (site TEXT NOT NULL, attachment TEXT NOT NULL, url TEXT NOT NULL, PRIMARY KEY (site, attachment));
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
    /// - Parameter images: what each new job has to upload, kept with it.
    func save(_ jobs: [PublishJob], images: [UUID: WebImage] = [:]) throws {
        try db.write { db in
            for job in jobs {
                try Self.save(job, db)
                for id in job.images where job.uploaded[id] == nil {
                    guard let image = images[id] else { continue }
                    try db.execute(sql: "INSERT OR REPLACE INTO image (job, attachment, mime, data) VALUES (?, ?, ?, ?)",
                                   arguments: [job.id.uuidString, id.uuidString, image.mime, image.data])
                }
            }
        }
    }

    func image(_ id: UUID, of job: UUID) throws -> WebImage? {
        try db.read { try Row.fetchOne($0, sql: "SELECT mime, data FROM image WHERE job = ? AND attachment = ?", arguments: [job.uuidString, id.uuidString]) }
            .map { WebImage(data: $0["data"], mime: $0["mime"]) }
    }

    /// An image is on the site: said in its job, and for any later one, even if this one is cancelled.
    func uploaded(_ id: UUID, to url: URL, for job: PublishJob) throws {
        try db.write { db in
            try Self.save(job, db)
            try db.execute(sql: "INSERT OR REPLACE INTO upload (site, attachment, url) VALUES (?, ?, ?)", arguments: [job.site, id.uuidString, url.absoluteString])
        }
    }

    func uploads(to site: String) throws -> [UUID: URL] {
        let rows = try db.read { try Row.fetchAll($0, sql: "SELECT attachment, url FROM upload WHERE site = ?", arguments: [site]) }
        return Dictionary(rows.compactMap { row in UUID(uuidString: row["attachment"]).flatMap { id in URL(string: row["url"]).map { (id, $0) } } }) { $1 }
    }

    private static func save(_ job: PublishJob, _ db: Database) throws {
        try db.execute(sql: "INSERT INTO job (id, json) VALUES (?, ?) ON CONFLICT (id) DO UPDATE SET json = excluded.json", arguments: [job.id.uuidString, try json(job)])
    }

    private static func remove(_ job: PublishJob, _ db: Database) throws {
        for sql in ["DELETE FROM job WHERE id = ?", "DELETE FROM image WHERE job = ?"] { try db.execute(sql: sql, arguments: [job.id.uuidString]) }
    }

    /// The post is on the site: the job goes and what's known of the post stays, in one step, with the jobs that were
    /// waiting for its address.
    func finish(_ job: PublishJob, _ post: Publication, followers: [PublishJob]) throws {
        try db.write { db in
            try Self.save(post, note: job.note, db)
            try Self.remove(job, db)
            try db.execute(sql: "DELETE FROM attempt WHERE note = ? AND site = ?", arguments: [job.note.uuidString, job.site])
            for f in followers { try Self.save(f, db) }
        }
    }

    /// Takes a job out. - Parameter remembering: keeps its tries that may have reached the site, for the next one to look for.
    func cancel(_ job: PublishJob, remembering: Bool = true, followers: [PublishJob]) throws {
        try db.write { db in
            try Self.remove(job, db)
            if !remembering {
                try db.execute(sql: "DELETE FROM attempt WHERE note = ? AND site = ?", arguments: [job.note.uuidString, job.site])
            } else if !job.attempts.isEmpty {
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
