import BureauCore
import BureauEngine
import Foundation
import GRDB

public extension LibrarySnapshot {
    /// What a widget needs from a replica: areas, projects, folders, headings and open to-dos, with those done since `doneSince`.
    /// The Logbook stays on disk, since a widget has about 30 MB to work in.
    static func open(in store: ReplicaStore, doneSince: Date) throws -> LibrarySnapshot {
        let states = try store.db.read { db in
            try rows(db, doneSince: doneSince).compactMap { row in
                try? JSONDecoder().decode(RecordState.self, from: Data((row["state"] as String).utf8))
            }
        }
        return LibrarySnapshot(states)
    }
}

extension LibrarySnapshot {
    /// The records a library shows, leaving out to-dos done before `doneSince` when there is one.
    /// - Parameter since: only those changed after this number of `ChangedRecords`.
    static func rows(_ db: Database, doneSince: Date?, changedSince since: Int64? = nil) throws -> [Row] {
        var sql = "SELECT type, id, state FROM view WHERE type IN ('area', 'project', 'folder', 'heading', 'todo') AND deleted = 0"
        var arguments: StatementArguments = []
        // An extension has little memory and no use for every note's text.
        if doneSince == nil { sql = sql.replacingOccurrences(of: "'todo')", with: "'todo', 'note', 'link')") }
        if let doneSince {
            // julianday reads completedAt whichever way a client wrote it, with or without fractions of a second.
            sql += """
                 AND (type != 'todo' OR COALESCE(json_extract(state, '$.fields.state'), 'open') IN ('open', 'suggested')
                      OR julianday(json_extract(state, '$.fields.completedAt')) >= julianday(?))
                """
            arguments = [ISO.string(doneSince)]
        }
        if let since {
            sql += " AND (type, id) IN (SELECT type, id FROM shown_changes WHERE n > ?)"
            arguments += [since]
        }
        return try Row.fetchAll(db, sql: sql, arguments: arguments)
    }
}
