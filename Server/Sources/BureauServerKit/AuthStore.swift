import BureauCore
import BureauEngine
import BureauWire
import Crypto
import Foundation
import GRDB
import Synchronization

/// Who may call the server: devices with their tokens and scopes, agents with their keys, setup codes and
/// registrations waiting for approval. It lives in the server's database next to the records, so a token made by
/// `BureauServer admin new-token` or approved from a device works at once, without a restart, and backups carry it.
///
/// Only SHA-256 hashes of tokens, keys, setup codes and registration secrets are stored. They're all 60 to 256 random
/// bits, so a plain hash is enough; nothing here is a password.
public final class AuthStore: Sendable {
    public let db: DatabaseQueue
    /// How long a setup code and an unapproved registration live. An approved one gets this long again to be claimed.
    public static let codeLifetime: TimeInterval = 600
    /// Recovery codes from `admin issue-setup-code` live longer: the person has to get from the server to a device.
    public static let ownerCodeLifetime: TimeInterval = 1800
    public static let maxPending = 3
    /// Last-seen times are written at most this often per device or key.
    static let touchInterval: TimeInterval = 60
    /// As the database has it: it's asked for every request a stranger makes.
    private let web = Mutex(false)

    public init(db: DatabaseQueue) throws {
        self.db = db
        try Self.migrator.migrate(db)
        let on = try db.read { try Bool.fetchOne($0, sql: "SELECT is_on FROM agent_web") ?? false }
        web.withLock { $0 = on }
    }

    /// Whether agents on the web get in at all. Off until I turn it on, and kept over a restart.
    public var webIsOn: Bool { web.withLock { $0 } }

    public func setWeb(_ on: Bool) throws {
        try db.write { db in
            try db.execute(sql: "INSERT INTO agent_web (id, is_on) VALUES (1, ?) ON CONFLICT (id) DO UPDATE SET is_on = excluded.is_on", arguments: [on])
            // Once it's saved, and in the order the changes were.
            db.afterNextTransaction { _ in self.web.withLock { $0 = on } }
        }
    }

    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("auth-v1") { db in
            try db.execute(sql: """
                -- A device's token hash is null until it claims its approval, and again once it's revoked.
                CREATE TABLE device (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    platform TEXT,
                    token_hash TEXT UNIQUE,
                    scope TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    last_seen REAL,
                    revoked_at REAL
                );
                CREATE UNIQUE INDEX device_active_name ON device(name) WHERE revoked_at IS NULL;

                CREATE TABLE agent (
                    name TEXT PRIMARY KEY,
                    scope TEXT NOT NULL,
                    permissions TEXT NOT NULL,
                    paused INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL,
                    revoked_at REAL
                );
                CREATE TABLE agent_key (
                    id TEXT PRIMARY KEY,
                    agent TEXT NOT NULL REFERENCES agent(name) ON DELETE CASCADE,
                    key_hash TEXT NOT NULL UNIQUE,
                    created_at REAL NOT NULL,
                    last_used REAL,
                    expires_at REAL
                );

                -- kind 'device' is made by an owner device and needs approval; 'owner' is the recovery code made on
                -- the server itself, which approves at once with the whole library.
                CREATE TABLE setup_code (
                    code_hash TEXT PRIMARY KEY,
                    kind TEXT NOT NULL CHECK (kind IN ('device', 'owner')),
                    created_by TEXT,
                    created_at REAL NOT NULL,
                    expires_at REAL NOT NULL,
                    used_at REAL
                );
                CREATE TABLE registration (
                    id TEXT PRIMARY KEY,
                    secret_hash TEXT NOT NULL,
                    name TEXT NOT NULL,
                    platform TEXT NOT NULL,
                    verification TEXT NOT NULL,
                    status TEXT NOT NULL CHECK (status IN ('pending', 'approved', 'denied')),
                    device_id TEXT REFERENCES device(id) ON DELETE SET NULL,
                    created_at REAL NOT NULL,
                    expires_at REAL NOT NULL
                );
                """)
        }
        m.registerMigration("auth-v2") { db in
            // Requests that would do something again if they were replayed after a restart; see `isFirstUse`.
            try db.execute(sql: "CREATE TABLE seen_request (id TEXT PRIMARY KEY, at REAL NOT NULL) WITHOUT ROWID")
        }
        m.registerMigration("auth-v3 limits") { db in
            // Null: `AgentLimits.standard`.
            try db.execute(sql: "ALTER TABLE agent ADD COLUMN limits TEXT")
        }
        m.registerMigration("auth-v4 agent kinds") { db in
            try db.execute(sql: "ALTER TABLE agent ADD COLUMN kind TEXT")
            // Whether its keys work at the address for agents on the web, which isn't sealed.
            try db.execute(sql: "ALTER TABLE agent ADD COLUMN remote BOOLEAN NOT NULL DEFAULT 0")
        }
        m.registerMigration("auth-v5 agents on the web") { db in
            // One row, or none until it's first turned on.
            try db.execute(sql: "CREATE TABLE agent_web (id INTEGER PRIMARY KEY CHECK (id = 1), is_on BOOLEAN NOT NULL)")
        }
        m.registerMigration("auth-v6 one journal permission") { db in
            for row in try Row.fetchAll(db, sql: "SELECT name, permissions, limits FROM agent") {
                // Reading it and writing in it are one switch in Settings now. An agent with neither still has neither.
                let journal = ["read_journal", "write_journal"]
                var p = Set(try decode([String].self, row["permissions"]))
                if !p.isDisjoint(with: journal), !p.isSuperset(of: journal) {
                    p.formUnion(journal)
                    try db.execute(sql: "UPDATE agent SET permissions = ? WHERE name = ?", arguments: [try encode(p.sorted()), row["name"] as String])
                }
                // What Settings gave a new one until now, which was too few.
                if var l = try (row["limits"] as String?).map({ try decode(AgentLimits.self, $0) }), l.notes == 40 {
                    l.notes = 200
                    try db.execute(sql: "UPDATE agent SET limits = ? WHERE name = ?", arguments: [try encode(l), row["name"] as String])
                }
            }
        }
        m.registerMigration("auth-v7 sign-ins") { db in try createSignIns(db) }
        m.registerMigration("auth-v8 permissions by action and owner") { db in
            for row in try Row.fetchAll(db, sql: "SELECT name, permissions FROM agent") {
                let now = Permission.upgraded(Set(try decode([String].self, row["permissions"])))
                try db.execute(sql: "UPDATE agent SET permissions = ? WHERE name = ?", arguments: [try encode(now.map(\.rawValue).sorted()), row["name"] as String])
            }
        }
        return m
    }

    /// Notes a request id, and says whether it's new. `ReplayGuard` forgets when the server restarts; this doesn't.
    func isFirstUse(ofRequest id: String, keep: TimeInterval, now: Date = Date()) throws -> Bool {
        try db.write { db in
            try db.execute(sql: "DELETE FROM seen_request WHERE at < ?", arguments: [now.timeIntervalSince1970 - keep])
            try db.execute(sql: "INSERT OR IGNORE INTO seen_request (id, at) VALUES (?, ?)", arguments: [id, now.timeIntervalSince1970])
            return db.changesCount > 0
        }
    }

    // MARK: Authenticating

    /// The caller behind a token, and what it may do beyond syncing.
    public struct Caller: Sendable {
        public var principal: Principal
        /// The device's id; nil for agents.
        public var deviceID: UUID?
        /// What rate limits are counted against: `device/<id>` or `agent/<name>`.
        public var rateKey: String
        /// A device with the whole library: may add, approve and revoke devices and agents.
        public var isOwner: Bool
        /// An agent that may use the address for agents on the web.
        public var isRemote = false
    }

    /// Finds the device or agent key for a bearer token. Agents act under `session`; for one that names none
    /// the store chooses. nil means the token is wrong; throwing, that the database couldn't be read. Failing to note when it was last seen is neither.
    /// - Parameter web: from the address for agents on the web, which only takes the keys of agents that may use it. Another
    ///   key isn't noted as seen either, or its agent would look connected.
    public func caller(forToken token: String, session: String? = nil, web: Bool = false, now: Date = Date()) throws -> Caller? {
        guard !token.isEmpty, token.utf8.count <= 512 else { return nil }
        let hash = Self.hash(token)
        let t = now.timeIntervalSince1970
        if !web, let row = try db.read({ try Row.fetchOne($0, sql: """
            SELECT id, name, scope, last_seen FROM device WHERE token_hash = ? AND revoked_at IS NULL
            """, arguments: [hash]) }) {
            let id: String = row["id"]
            let scope = try Self.decode(Scope.self, row["scope"])
            if (row["last_seen"] as Double?).map({ t - $0 > Self.touchInterval }) ?? true {
                try? db.write { try $0.execute(sql: "UPDATE device SET last_seen = ? WHERE id = ?", arguments: [t, id]) }
            }
            return Caller(principal: .device(name: row["name"], scope: scope), deviceID: UUID(uuidString: id),
                          rateKey: "device/\(id)", isOwner: scope.everything)
        }
        if let row = try db.read({ try Row.fetchOne($0, sql: """
            SELECT k.id, k.last_used, a.name, a.scope, a.permissions, a.limits, a.paused, a.remote FROM agent_key k JOIN agent a ON a.name = k.agent
            WHERE k.key_hash = ? AND a.revoked_at IS NULL AND (k.expires_at IS NULL OR k.expires_at > ?) AND (a.remote OR NOT ?)
            """, arguments: [hash, t, web]) }) {
            let keyID: String = row["id"]
            if (row["last_used"] as Double?).map({ t - $0 > Self.touchInterval }) ?? true {
                try? db.write { try $0.execute(sql: "UPDATE agent_key SET last_used = ? WHERE id = ?", arguments: [t, keyID]) }
            }
            let policy = try Self.policy(row)
            return Caller(principal: .agent(policy, session: session ?? ServerStore.noSession), deviceID: nil, rateKey: "agent/\(policy.name)",
                          isOwner: false, isRemote: row["remote"])
        }
        // An app's token is only for the address it signed in at.
        return web ? try signedIn(hash, session: session, t) : nil
    }

    /// What the agents on the web may do that were here since then, the last one first.
    func remotePolicies(usedSince: Date) throws -> [AgentPolicy] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT a.name, a.scope, a.permissions, a.limits, a.paused,
                       MAX(IFNULL((SELECT MAX(last_used) FROM agent_key WHERE agent = a.name AND (expires_at IS NULL OR expires_at > :now)), 0),
                           IFNULL((SELECT MAX(last_used) FROM agent_grant g WHERE agent = a.name AND \(Self.isLive)), 0)) AS used
                FROM agent a WHERE a.remote AND NOT a.paused AND a.revoked_at IS NULL AND used > :since ORDER BY used DESC
                """, arguments: ["now": Date().timeIntervalSince1970, "since": usedSince.timeIntervalSince1970]).map(Self.policy)
        }
    }

    static func policy(_ row: Row) throws -> AgentPolicy {
        let permissions = Set(try decode([String].self, row["permissions"]).compactMap(Permission.init(rawValue:)))
        return AgentPolicy(name: row["name"], permissions: permissions, scope: try decode(Scope.self, row["scope"]), limits: try limits(row), paused: row["paused"])
    }

    enum KeyTrouble: String, Sendable { case notForTheWeb, expired }

    /// Why the address for agents on the web doesn't take a key that's an agent's all the same. Only for whoever sent that
    /// key; nil for any other.
    func trouble(withKey key: String) throws -> (agent: String, trouble: KeyTrouble)? {
        try db.read { db in
            try Row.fetchOne(db, sql: "SELECT a.name, a.remote FROM agent_key k JOIN agent a ON a.name = k.agent WHERE k.key_hash = ? AND a.revoked_at IS NULL", arguments: [Self.hash(key)])
                .map { ($0["name"], $0["remote"] ? .expired : .notForTheWeb) }
        }
    }

    /// The hashes of every key of the agents that may connect from the web, and of the tokens of apps signed in as them.
    func remoteKeyHashes() throws -> Set<String> {
        try db.read {
            try String.fetchSet($0, sql: """
                SELECT k.key_hash FROM agent_key k JOIN agent a ON a.name = k.agent WHERE a.remote AND a.revoked_at IS NULL AND (k.expires_at IS NULL OR k.expires_at > :now)
                UNION SELECT hash FROM agent_token WHERE kind = 'access' AND expires_at > :now
                """, arguments: ["now": Date().timeIntervalSince1970])
        }
    }

    // MARK: Setup codes and registration

    /// A single-use code for adding a device, made by an owner device. The new device still needs approval.
    public func invite(by device: UUID, now: Date = Date()) throws -> InviteResponse {
        let code = Self.newSetupCode()
        let expires = now.addingTimeInterval(Self.codeLifetime)
        try db.write { db in
            try Self.prune(db, now: now)
            try db.execute(sql: "INSERT INTO setup_code (code_hash, kind, created_by, created_at, expires_at) VALUES (?, 'device', ?, ?, ?)",
                           arguments: [Self.hash(code), device.uuidString, now.timeIntervalSince1970, expires.timeIntervalSince1970])
        }
        return InviteResponse(code: code, expiresAt: expires)
    }

    /// The recovery code: run on the server itself when no owner device is left. The device that uses it is
    /// approved at once with the whole library.
    public func issueOwnerCode(now: Date = Date()) throws -> InviteResponse {
        let code = Self.newSetupCode()
        let expires = now.addingTimeInterval(Self.ownerCodeLifetime)
        try db.write { db in
            try Self.prune(db, now: now)
            try db.execute(sql: "INSERT INTO setup_code (code_hash, kind, created_by, created_at, expires_at) VALUES (?, 'owner', 'server', ?, ?)",
                           arguments: [Self.hash(code), now.timeIntervalSince1970, expires.timeIntervalSince1970])
        }
        return InviteResponse(code: code, expiresAt: expires)
    }

    public func register(_ request: RegisterRequest, now: Date = Date()) throws -> RegisterResponse {
        guard DeviceName.isValid(request.name) else { throw AuthError.invalid("device names are lowercase letters, digits and dashes") }
        guard let code = SetupCode.normalize(request.code) else { throw AuthError.badCode }
        let t = now.timeIntervalSince1970
        let secret = Self.randomToken(prefix: "")
        let verification = String(format: "%06d", Int.random(in: 0...999_999))
        let id = UUID()
        return try db.write { db in
            try Self.prune(db, now: now)
            guard let kind = try String.fetchOne(db, sql: """
                SELECT kind FROM setup_code WHERE code_hash = ? AND used_at IS NULL AND expires_at > ?
                """, arguments: [Self.hash(code), t]) else { throw AuthError.badCode }
            let pending = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM registration WHERE status = 'pending' AND expires_at > ?",
                                           arguments: [t]) ?? 0
            if kind == "device", pending >= Self.maxPending { throw AuthError.tooManyPending }
            try db.execute(sql: "UPDATE setup_code SET used_at = ? WHERE code_hash = ?", arguments: [t, Self.hash(code)])

            var status = "pending", deviceID: String?
            if kind == "owner" {
                // Recovery: the lost device of the same name, if any, is replaced.
                try db.execute(sql: "UPDATE device SET revoked_at = ?, token_hash = NULL WHERE name = ? AND revoked_at IS NULL",
                               arguments: [t, request.name])
                deviceID = try Self.insertDevice(name: request.name, platform: request.platform.rawValue, scope: .all, now: t, db)
                status = "approved"
            }
            try db.execute(sql: """
                INSERT INTO registration (id, secret_hash, name, platform, verification, status, device_id, created_at, expires_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [id.uuidString, Self.hash(secret), request.name, request.platform.rawValue, verification, status,
                                 deviceID, t, t + Self.codeLifetime])
            return RegisterResponse(registration: id, secret: secret, verification: verification,
                                    expiresAt: now.addingTimeInterval(Self.codeLifetime), approved: status == "approved")
        }
    }

    /// The new device's question: approved yet? Each approved answer carries a fresh token, until the device first
    /// uses one or the approval lapses.
    public func claim(_ request: ClaimRequest, now: Date = Date()) throws -> ClaimResponse {
        let t = now.timeIntervalSince1970
        return try db.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM registration WHERE id = ?", arguments: [request.registration.uuidString]),
                  Self.equal(row["secret_hash"], Self.hash(request.secret))
            else { throw AuthError.notFound }
            let expired = (row["expires_at"] as Double) <= t
            switch row["status"] as String {
            case "denied":
                return ClaimResponse(status: .denied)
            case "pending":
                return ClaimResponse(status: expired ? .expired : .pending)
            default:
                guard !expired, let deviceID = row["device_id"] as String?,
                      let device = try Row.fetchOne(db, sql: "SELECT * FROM device WHERE id = ? AND revoked_at IS NULL AND last_seen IS NULL",
                                                    arguments: [deviceID])
                else { return ClaimResponse(status: .expired) }
                let token = Self.randomToken(prefix: "bud_")
                try db.execute(sql: "UPDATE device SET token_hash = ? WHERE id = ?", arguments: [Self.hash(token), deviceID])
                return ClaimResponse(status: .approved, token: token, name: device["name"], scope: try Self.decode(Scope.self, device["scope"]))
            }
        }
    }

    public func approve(_ request: ApproveRequest, now: Date = Date()) throws {
        let t = now.timeIntervalSince1970
        try db.write { db in
            try Self.prune(db, now: now)
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM registration WHERE id = ? AND status = 'pending' AND expires_at > ?",
                                             arguments: [request.registration.uuidString, t])
            else { throw AuthError.notFound }
            let name = request.name ?? row["name"]
            guard DeviceName.isValid(name) else { throw AuthError.invalid("device names are lowercase letters, digits and dashes") }
            guard try !Self.activeNameExists(name, db) else { throw AuthError.nameTaken }
            let deviceID = try Self.insertDevice(name: name, platform: row["platform"], scope: request.scope, now: t, db)
            try db.execute(sql: "UPDATE registration SET status = 'approved', device_id = ?, expires_at = ? WHERE id = ?",
                           arguments: [deviceID, t + Self.codeLifetime, request.registration.uuidString])
        }
    }

    public func deny(_ registration: UUID, now: Date = Date()) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE registration SET status = 'denied' WHERE id = ? AND status = 'pending'", arguments: [registration.uuidString])
            guard db.changesCount > 0 else { throw AuthError.notFound }
        }
    }

    // MARK: Managing

    public func list(caller: UUID, now: Date = Date()) throws -> DeviceListResponse {
        let t = now.timeIntervalSince1970
        return try db.write { db in
            try Self.prune(db, now: now)
            let devices = try Row.fetchAll(db, sql: """
                SELECT * FROM device WHERE revoked_at IS NULL AND token_hash IS NOT NULL ORDER BY created_at
                """).map { row in
                DeviceInfo(id: UUID(uuidString: row["id"])!, name: row["name"], platform: (row["platform"] as String?).flatMap(DevicePlatform.init),
                           scope: try Self.decode(Scope.self, row["scope"]), createdAt: Self.date(row["created_at"])!,
                           lastSeen: Self.date(row["last_seen"]))
            }
            let signIns = try Self.signIns(db, t), codes = try Self.waitingCodes(db, t)
            let agents = try Row.fetchAll(db, sql: """
                SELECT a.*, (SELECT MAX(last_used) FROM (SELECT last_used FROM agent_key WHERE agent = a.name UNION ALL SELECT last_used FROM agent_grant WHERE agent = a.name)) AS last_used,
                       (SELECT COUNT(*) FROM agent_key WHERE agent = a.name AND (expires_at IS NULL OR expires_at > ?)) AS keys,
                       (SELECT MIN(expires_at) FROM agent_key WHERE agent = a.name AND expires_at > ?) AS expires_at
                FROM agent a WHERE a.revoked_at IS NULL ORDER BY a.name
                """, arguments: [t, t]).map { row in
                var agent = AgentInfo(name: row["name"], scope: try Self.decode(Scope.self, row["scope"]),
                          permissions: try Self.decode([String].self, row["permissions"]).compactMap(Permission.init(rawValue:)),
                          paused: row["paused"], createdAt: Self.date(row["created_at"])!, lastUsed: Self.date(row["last_used"]),
                          keys: row["keys"], expiresAt: Self.date(row["expires_at"]),
                          limits: try Self.limits(row), kind: row["kind"], remote: row["remote"])
                (agent.signIns, agent.codeUntil) = (signIns[agent.name] ?? [], codes[agent.name])
                return agent
            }
            let pending = try Row.fetchAll(db, sql: """
                SELECT * FROM registration WHERE status = 'pending' AND expires_at > ? ORDER BY created_at
                """, arguments: [t]).map { row in
                PendingDeviceInfo(id: UUID(uuidString: row["id"])!, name: row["name"], platform: DevicePlatform(rawValue: row["platform"]) ?? .mac,
                                  verification: row["verification"], createdAt: Self.date(row["created_at"])!,
                                  expiresAt: Self.date(row["expires_at"])!)
            }
            return DeviceListResponse(devices: devices, agents: agents, pending: pending, you: caller)
        }
    }

    /// Revokes a device: its token stops working at once and its hash is dropped.
    public func revoke(device: UUID, by caller: UUID?, now: Date = Date()) throws {
        guard device != caller else { throw AuthError.forbidden("disconnect this device from its own settings instead") }
        try db.write { db in
            try db.execute(sql: "UPDATE device SET revoked_at = ?, token_hash = NULL WHERE id = ? AND revoked_at IS NULL",
                           arguments: [now.timeIntervalSince1970, device.uuidString])
            guard db.changesCount > 0 else { throw AuthError.notFound }
        }
    }

    public func revoke(deviceNamed name: String, now: Date = Date()) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE device SET revoked_at = ?, token_hash = NULL WHERE name = ? AND revoked_at IS NULL",
                           arguments: [now.timeIntervalSince1970, name])
            guard db.changesCount > 0 else { throw AuthError.notFound }
        }
    }

    /// A token for a device made on the server (`deploy.sh new-token`). A new device gets the whole library unless
    /// `scope` says otherwise. A device of that name that's still active gets the new token in place of its old one, and
    /// keeps its own limits: a work Mac's new token mustn't bring it everything.
    public func newDeviceToken(name: String, platform: DevicePlatform? = nil, scope: Scope? = nil, now: Date = Date()) throws -> String {
        guard DeviceName.isValid(name) else { throw AuthError.invalid("device names are lowercase letters, digits and dashes") }
        let token = Self.randomToken(prefix: "bud_")
        try db.write { db in
            if let id = try String.fetchOne(db, sql: "SELECT id FROM device WHERE name = ? AND revoked_at IS NULL", arguments: [name]) {
                try db.execute(sql: "UPDATE device SET token_hash = ? WHERE id = ?", arguments: [Self.hash(token), id])
                if let scope { try db.execute(sql: "UPDATE device SET scope = ? WHERE id = ?", arguments: [try Self.encode(scope), id]) }
                // Whoever registered as this device and hasn't claimed it yet mustn't get the new token's access.
                try db.execute(sql: "UPDATE registration SET expires_at = 0 WHERE device_id = ?", arguments: [id])
            } else {
                let id = try Self.insertDevice(name: name, platform: platform?.rawValue, scope: scope ?? .all, now: now.timeIntervalSince1970, db)
                try db.execute(sql: "UPDATE device SET token_hash = ? WHERE id = ?", arguments: [Self.hash(token), id])
            }
        }
        return token
    }

    /// Brings in devices from the old `devices.json`, once: a name the database already knows, revoked or not, is
    /// left alone, so the file can't undo a revocation or replace a newer token. Returns the names skipped because
    /// the database has them with another token.
    @discardableResult
    public func importLegacy(_ entries: [DeviceRegistry.Entry], now: Date = Date()) throws -> [String] {
        try db.write { db in
            var skipped: [String] = []
            for entry in entries {
                let hash = entry.tokenSHA256.lowercased()
                if let known = try Row.fetchOne(db, sql: "SELECT token_hash FROM device WHERE name = ? ORDER BY revoked_at IS NULL DESC LIMIT 1",
                                                arguments: [entry.name]) {
                    if (known["token_hash"] as String?) != hash { skipped.append(entry.name) }
                    continue
                }
                let hashKnown = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM device WHERE token_hash = ?)", arguments: [hash]) ?? false
                if hashKnown { continue }
                let id = try Self.insertDevice(name: entry.name, platform: nil, scope: .all, now: now.timeIntervalSince1970, db)
                try db.execute(sql: "UPDATE device SET token_hash = ? WHERE id = ?", arguments: [hash, id])
            }
            return skipped
        }
    }

    /// Makes an agent, or adds a key to one that exists, which must have the same permissions and scope: a key asked
    /// for with less access must not get more. A revoked agent of the same name starts again with what's given.
    public func createAgentKey(_ request: CreateAgentKeyRequest, now: Date = Date()) throws -> AgentKeyResponse {
        guard DeviceName.isValid(request.name) else { throw AuthError.invalid("agent names are lowercase letters, digits and dashes") }
        try Self.check(request.permissions)
        if let expires = request.expiresAt, expires <= now { throw AuthError.invalid("that expiry has passed") }
        if let limits = request.limits, !limits.isValid { throw AuthError.invalid(Self.badLimits) }
        let key = Self.randomToken(prefix: "bur_")
        let t = now.timeIntervalSince1970
        try db.write { db in
            try Self.ensureAgent(request, t, db)
            if request.replaces == true { try db.execute(sql: "DELETE FROM agent_key WHERE agent = ?", arguments: [request.name]) }
            try db.execute(sql: "INSERT INTO agent_key (id, agent, key_hash, created_at, expires_at) VALUES (?, ?, ?, ?, ?)",
                           arguments: [UUID().uuidString, request.name, Self.hash(key), t, request.expiresAt?.timeIntervalSince1970])
        }
        return AgentKeyResponse(name: request.name, key: key)
    }

    /// An agent that may change what it can't read would be refused at every turn.
    private static func check(_ permissions: [Permission]) throws {
        let all = Set(permissions)
        for one in permissions { if let needs = one.needs, !all.contains(needs) { throw AuthError.invalid("\(one.rawValue) needs \(needs.rawValue) too") } }
    }

    /// The agent as asked for, made now if it's new.
    static func ensureAgent(_ request: CreateAgentKeyRequest, _ t: Double, _ db: Database) throws {
        if let agent = try Row.fetchOne(db, sql: "SELECT scope, permissions, limits, remote FROM agent WHERE name = ? AND revoked_at IS NULL",
                                        arguments: [request.name]) {
            guard try decode(Scope.self, agent["scope"]) == request.scope,
                  Set(try decode([String].self, agent["permissions"])) == Set(request.permissions.map(\.rawValue)),
                  try request.limits == nil || request.limits == limits(agent),
                  request.remote == nil || request.remote == agent["remote"]
            else { throw AuthError.agentDiffers }
        } else {
            try db.execute(sql: "DELETE FROM agent WHERE name = ?", arguments: [request.name])
            try db.execute(sql: "INSERT INTO agent (name, scope, permissions, limits, paused, created_at, kind, remote) VALUES (?, ?, ?, ?, 0, ?, ?, ?)",
                           arguments: [request.name, try encode(request.scope), try encode(request.permissions.map(\.rawValue).sorted()),
                                       try request.limits.map(encode), t, request.kind, request.remote ?? false])
        }
    }

    /// Revokes an agent: deletes all its keys, and signs out every app. Its history stays.
    public func revoke(agent name: String, now: Date = Date()) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE agent SET revoked_at = ? WHERE name = ? AND revoked_at IS NULL", arguments: [now.timeIntervalSince1970, name])
            guard db.changesCount > 0 else { throw AuthError.notFound }
            for table in ["agent_key", "agent_grant", "agent_sign_in_code"] { try db.execute(sql: "DELETE FROM \(table) WHERE agent = ?", arguments: [name]) }
        }
    }

    static let badLimits = "limits are 0 to 1000 a day"

    static func limits(_ agent: Row) throws -> AgentLimits {
        try (agent["limits"] as String?).map { try decode(AgentLimits.self, $0) } ?? .standard
    }

    public func agentLimits() throws -> [String: AgentLimits] {
        try db.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT name, limits FROM agent WHERE revoked_at IS NULL").map { ($0["name"], try Self.limits($0)) })
        }
    }

    public func setLimits(agent name: String, _ limits: AgentLimits) throws {
        guard limits.isValid else { throw AuthError.invalid(Self.badLimits) }
        try db.write { db in
            try db.execute(sql: "UPDATE agent SET limits = ? WHERE name = ? AND revoked_at IS NULL", arguments: [try Self.encode(limits), name])
            guard db.changesCount > 0 else { throw AuthError.notFound }
        }
    }

    public func setAccess(agent name: String, permissions: [Permission], scope: Scope) throws {
        try Self.check(permissions)
        try db.write { db in
            try db.execute(sql: "UPDATE agent SET permissions = ?, scope = ? WHERE name = ? AND revoked_at IS NULL",
                           arguments: [try Self.encode(Set(permissions).map(\.rawValue).sorted()), try Self.encode(scope), name])
            guard db.changesCount > 0 else { throw AuthError.notFound }
        }
    }

    /// What an agent may do. nil: there's none called that.
    public func permissions(ofAgent name: String) throws -> Set<Permission>? {
        try db.read { try Self.permissions(ofAgent: name, $0) }.map { Set($0.compactMap(Permission.init(rawValue:))) }
    }

    private static func permissions(ofAgent name: String, _ db: Database) throws -> [String]? {
        try String.fetchOne(db, sql: "SELECT permissions FROM agent WHERE name = ? AND revoked_at IS NULL", arguments: [name])
            .map { try JSONDecoder().decode([String].self, from: Data($0.utf8)) }
    }

    /// Adds to what an agent may do. Returns all of it.
    public func allow(_ more: [Permission], agent name: String) throws -> [Permission] {
        try db.write { db in
            guard let has = try Self.permissions(ofAgent: name, db) else { throw AuthError.notFound }
            let all = Set(has).union(more.map(\.rawValue)).sorted()
            try db.execute(sql: "UPDATE agent SET permissions = ? WHERE name = ? AND revoked_at IS NULL", arguments: [try Self.encode(all), name])
            return all.compactMap(Permission.init(rawValue:))
        }
    }

    /// Agents with a key that hasn't expired or an app signed in, that aren't paused, and when each was first made.
    public func workingAgents(now: Date = Date()) throws -> [String: Date] {
        let t = now.timeIntervalSince1970
        return try db.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT name, created_at FROM agent a WHERE revoked_at IS NULL AND paused = 0
                    AND (EXISTS (SELECT 1 FROM agent_key WHERE agent = a.name AND (expires_at IS NULL OR expires_at > :now))
                         OR EXISTS (SELECT 1 FROM agent_grant g WHERE agent = a.name AND \(Self.isLive)))
                """, arguments: ["now": t])
            return Dictionary(uniqueKeysWithValues: rows.map { ($0["name"], Date(timeIntervalSince1970: $0["created_at"])) })
        }
    }

    public func setPaused(agent name: String, _ paused: Bool) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE agent SET paused = ? WHERE name = ? AND revoked_at IS NULL", arguments: [paused, name])
            guard db.changesCount > 0 else { throw AuthError.notFound }
        }
    }

    /// Active devices that have a token, for `admin devices`. Names and times only.
    public func activeDevices() throws -> [(name: String, lastSeen: Date?, owner: Bool)] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT name, last_seen, scope FROM device WHERE revoked_at IS NULL AND token_hash IS NOT NULL ORDER BY name")
                .map { ($0["name"], Self.date($0["last_seen"]), (try? Self.decode(Scope.self, $0["scope"]))?.everything ?? false) }
        }
    }

    // MARK: Helpers

    /// Drops lapsed codes and registrations after a day, and devices approved but never claimed.
    static func prune(_ db: Database, now: Date) throws {
        let t = now.timeIntervalSince1970
        try db.execute(sql: """
            DELETE FROM device WHERE token_hash IS NULL AND revoked_at IS NULL
              AND NOT EXISTS (SELECT 1 FROM registration r WHERE r.device_id = device.id AND r.status = 'approved' AND r.expires_at > ?)
            """, arguments: [t])
        try db.execute(sql: "DELETE FROM registration WHERE expires_at < ?", arguments: [t - 86400])
        try db.execute(sql: "DELETE FROM setup_code WHERE expires_at < ?", arguments: [t - 86400])
        try pruneSignIns(db, t)
    }

    static func activeNameExists(_ name: String, _ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM device WHERE name = ? AND revoked_at IS NULL)", arguments: [name]) ?? false
    }

    static func insertDevice(name: String, platform: String?, scope: Scope, now: Double, _ db: Database) throws -> String {
        guard try !activeNameExists(name, db) else { throw AuthError.nameTaken }
        let id = UUID().uuidString
        try db.execute(sql: "INSERT INTO device (id, name, platform, scope, created_at) VALUES (?, ?, ?, ?, ?)",
                       arguments: [id, name, platform, try encode(scope), now])
        return id
    }

    public static func hash(_ secret: String) -> String {
        SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    /// 32 random bytes, base64url without padding, after `prefix`.
    public static func randomToken(prefix: String) -> String {
        var rng = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: 0...255, using: &rng) }
        return prefix + Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func newSetupCode() -> String {
        var rng = SystemRandomNumberGenerator()
        return String((0..<SetupCode.length).map { _ in SetupCode.alphabet[Int.random(in: 0..<SetupCode.alphabet.count, using: &rng)] })
    }

    static func encode(_ value: some Encodable) throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return String(decoding: try e.encode(value), as: UTF8.self)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(text.utf8))
    }

    static func date(_ t: Double?) -> Date? { t.map { Date(timeIntervalSince1970: $0) } }
}

/// Refusals from device and agent management, each with the status the sealed reply carries.
public enum AuthError: Error, Equatable {
    /// Unknown, used or lapsed setup code.
    case badCode
    case tooManyPending
    case nameTaken
    /// An agent of that name exists with another scope or other permissions.
    case agentDiffers
    case notFound
    case forbidden(String)
    case invalid(String)

    var status: Int {
        switch self {
        case .badCode, .forbidden: 403
        case .tooManyPending: 429
        case .nameTaken, .agentDiffers: 409
        case .notFound: 404
        case .invalid: 400
        }
    }

    var message: String {
        switch self {
        case .badCode: "that setup code isn't valid; make a new one"
        case .tooManyPending: "too many devices are waiting for approval"
        case .nameTaken: "a device already has that name"
        case .agentDiffers: "that agent already exists with other permissions, lists or limits; ask for the same ones, or revoke it first"
        case .notFound: "not found"
        case .forbidden(let m), .invalid(let m): m
        }
    }
}
