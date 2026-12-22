import BureauEngine
import Foundation
import GRDB

/// Which records changed since a reader last looked. Triggers on this connection note each write to what the device shows, so
/// nothing that writes has to say so, and a write that's rolled back takes its note along. Another process's writes aren't
/// seen: `PRAGMA data_version` tells of those, and then everything is read again.
enum ChangedRecords {
    /// Temporary, so they're this connection's alone and never in the file. One row a record, with a new number each time.
    static func watch(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TEMP TABLE IF NOT EXISTS shown_changes (n INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL, id TEXT NOT NULL, UNIQUE (type, id));
            """)
        for (event, row) in [("INSERT", "NEW"), ("UPDATE", "NEW"), ("DELETE", "OLD")] {
            try db.execute(sql: """
                CREATE TEMP TRIGGER IF NOT EXISTS shown_changes_\(event) AFTER \(event) ON main.view BEGIN
                    DELETE FROM shown_changes WHERE type = \(row).type AND id = \(row).id;
                    INSERT INTO shown_changes (type, id) VALUES (\(row).type, \(row).id);
                END
                """)
        }
    }

    static func last(_ db: Database) throws -> Int64 { try Int64.fetchOne(db, sql: "SELECT MAX(n) FROM shown_changes") ?? 0 }
}
