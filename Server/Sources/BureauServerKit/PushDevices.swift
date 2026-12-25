import BureauCore
import BureauWire
import Foundation
import GRDB

/// Which devices take pushes, and what's still to be sent to each. In the server's database, so nothing is missed or said
/// twice when it restarts.
enum PushDevices {
    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("push-v1") { db in
            try db.execute(sql: """
                -- `changed_at`: something it can see has changed since it last pulled, and `clears` when a notification on its
                -- screen no longer stands. `hinted_at`: the last silent push.
                CREATE TABLE push_device (
                    device TEXT PRIMARY KEY REFERENCES device(id) ON DELETE CASCADE,
                    token TEXT NOT NULL UNIQUE,
                    environment TEXT NOT NULL,
                    alerts INTEGER NOT NULL,
                    registered_at REAL NOT NULL,
                    changed_at REAL,
                    clears INTEGER NOT NULL DEFAULT 0,
                    hinted_at REAL
                ) WITHOUT ROWID;
                -- Notices on their way, one per to-do and device. Ids only.
                CREATE TABLE push_queue (
                    device TEXT NOT NULL REFERENCES push_device(device) ON DELETE CASCADE,
                    todo TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    at REAL NOT NULL,
                    due REAL NOT NULL,
                    tries INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (device, todo)
                ) WITHOUT ROWID;
                -- Those sent that say an agent waits for me, to be taken off the screen once it doesn't.
                CREATE TABLE push_shown (
                    device TEXT NOT NULL REFERENCES push_device(device) ON DELETE CASCADE,
                    todo TEXT NOT NULL,
                    at REAL NOT NULL,
                    PRIMARY KEY (device, todo)
                ) WITHOUT ROWID;
                -- How far the op log has been read. Empty until the first start with a key: what's older isn't news.
                CREATE TABLE push_cursor (id INTEGER PRIMARY KEY CHECK (id = 1), seq INTEGER NOT NULL);
                -- A device that's revoked, or has a new token because another took its place, takes no more pushes.
                CREATE TRIGGER push_device_gone AFTER UPDATE OF token_hash, revoked_at ON device
                    WHEN NEW.revoked_at IS NOT NULL OR NEW.token_hash IS NOT OLD.token_hash
                    BEGIN DELETE FROM push_device WHERE device = NEW.id; END;
                """)
        }
        return m
    }

    /// Bound to the device that asks. A token moves with the phone: under another name it's no longer the old one's.
    static func register(_ r: NoticeTokenRequest, device: UUID, now: Date, _ db: Database) throws {
        let id = device.uuidString, t = now.timeIntervalSince1970
        guard let token = r.token else { return try db.execute(sql: "DELETE FROM push_device WHERE device = ?", arguments: [id]) }
        try db.execute(sql: "DELETE FROM push_device WHERE token = ? AND device != ?", arguments: [token, id])
        try db.execute(sql: """
            INSERT INTO push_device (device, token, environment, alerts, registered_at) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT (device) DO UPDATE SET token = excluded.token, environment = excluded.environment, alerts = excluded.alerts, registered_at = excluded.registered_at
            """, arguments: [id, token, r.environment.rawValue, r.alerts, t])
        if !r.alerts { try db.execute(sql: "DELETE FROM push_queue WHERE device = ?", arguments: [id]) }
    }

    struct Device {
        var id: String, name: String, scope: Scope, token: String, environment: PushEnvironment
        var alerts: Bool, registered: Date, clears: Bool, hinted: Date?
        /// As it's stored, to tell whether it has moved on since.
        var changed: Double?

        init?(_ row: Row) throws {
            guard let environment = PushEnvironment(rawValue: row["environment"]) else { return nil }
            func date(_ key: String) -> Date? { (row[key] as Double?).map(Date.init(timeIntervalSince1970:)) }
            (id, name, token, self.environment) = (row["device"], row["name"], row["token"], environment)
            scope = try JSONDecoder().decode(Scope.self, from: Data((row["scope"] as String).utf8))
            (alerts, registered, clears, hinted, changed) = (row["alerts"], date("registered_at")!, row["clears"], date("hinted_at"), row["changed_at"])
        }
    }

    static func all(_ db: Database) throws -> [Device] {
        try Row.fetchAll(db, sql: "SELECT p.*, d.name, d.scope FROM push_device p JOIN device d ON d.id = p.device WHERE d.revoked_at IS NULL ORDER BY p.device")
            .compactMap(Device.init)
    }
}
