import BureauCore
import BureauEngine
import BureauWire
import Crypto
import Foundation
import GRDB

/// Apps that sign in for one of my agents instead of holding its key (OAuth 2.1; the HTTP side is `AgentOAuth`). There's
/// no account to sign in to: what proves it's me is a single-use code made for that agent on a device with the whole
/// library. An app signed in is the agent: the same permissions, limits, pause and undo.
///
/// Its access token works for an hour, and its refresh token once, for the next pair. Only hashes of either are kept.
extension AuthStore {
    static let accessLifetime: TimeInterval = 3600
    /// Counted from the last refresh, so an app that's used stays signed in.
    static let refreshLifetime: TimeInterval = 90 * 86_400
    static let authorizationLifetime: TimeInterval = 120
    /// How long a refresh token that was used works again, for an app that never got the answer.
    static let refreshGrace: TimeInterval = 60
    /// How long a used one is remembered after that. Used again, someone else may have it.
    static let refreshMemory: TimeInterval = 7 * 86_400

    /// Whether the grant `g` still lets its app in, at `:now`.
    static let isLive = "EXISTS (SELECT 1 FROM agent_token WHERE grant_id = g.id AND kind = 'refresh' AND used_at IS NULL AND expires_at > :now)"

    static func createSignIns(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE agent_sign_in_code (
                agent TEXT PRIMARY KEY REFERENCES agent(name) ON DELETE CASCADE,
                code_hash TEXT NOT NULL UNIQUE,
                expires_at REAL NOT NULL
            );
            -- One app, signed in once. The client is its `client_id`, hashed.
            CREATE TABLE agent_grant (
                id TEXT PRIMARY KEY,
                agent TEXT NOT NULL REFERENCES agent(name) ON DELETE CASCADE,
                client TEXT NOT NULL,
                app TEXT NOT NULL,
                host TEXT NOT NULL,
                created_at REAL NOT NULL,
                last_used REAL
            );
            CREATE INDEX agent_grant_agent ON agent_grant(agent);
            CREATE TABLE agent_authorization (
                code_hash TEXT PRIMARY KEY,
                grant_id TEXT NOT NULL REFERENCES agent_grant(id) ON DELETE CASCADE,
                redirect TEXT NOT NULL,
                challenge TEXT NOT NULL,
                expires_at REAL NOT NULL,
                used_at REAL
            );
            CREATE INDEX agent_authorization_grant ON agent_authorization(grant_id);
            CREATE TABLE agent_token (
                hash TEXT PRIMARY KEY,
                grant_id TEXT NOT NULL REFERENCES agent_grant(id) ON DELETE CASCADE,
                kind TEXT NOT NULL CHECK (kind IN ('access', 'refresh')),
                expires_at REAL NOT NULL,
                used_at REAL
            );
            CREATE INDEX agent_token_grant ON agent_token(grant_id);
            """)
    }

    // MARK: From my devices

    /// A code for signing one app in as this agent, which is made if it's new. It takes the place of one not used yet.
    public func signInCode(_ request: AgentSignInCodeRequest, now: Date = Date()) throws -> InviteResponse {
        guard DeviceName.isValid(request.name) else { throw AuthError.invalid("agent names are lowercase letters, digits and dashes") }
        if let limits = request.limits, !limits.isValid { throw AuthError.invalid(Self.badLimits) }
        let code = Self.newSetupCode(), expires = now.addingTimeInterval(Self.codeLifetime)
        try db.write { db in
            try Self.ensureAgent(CreateAgentKeyRequest(name: request.name, permissions: request.permissions, scope: request.scope, limits: request.limits, remote: true),
                                 now.timeIntervalSince1970, db)
            try db.execute(sql: "INSERT OR REPLACE INTO agent_sign_in_code (agent, code_hash, expires_at) VALUES (?, ?, ?)",
                           arguments: [request.name, Self.hash(code), expires.timeIntervalSince1970])
        }
        return InviteResponse(code: code, expiresAt: expires)
    }

    /// Signs an app out: its tokens stop working at once.
    public func revoke(signIn: UUID, of agent: String) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM agent_grant WHERE id = ? AND agent = ?", arguments: [signIn.uuidString, agent])
            guard db.changesCount > 0 else { throw AuthError.notFound }
        }
    }

    static func signIns(_ db: Database, _ t: Double) throws -> [String: [AgentSignIn]] {
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM agent_grant g WHERE \(isLive) ORDER BY created_at", arguments: ["now": t])
        return Dictionary(grouping: rows) { $0["agent"] as String }.mapValues { rows in
            rows.map { AgentSignIn(id: UUID(uuidString: $0["id"])!, app: $0["app"], host: $0["host"], createdAt: date($0["created_at"])!, lastUsed: date($0["last_used"])) }
        }
    }

    static func waitingCodes(_ db: Database, _ t: Double) throws -> [String: Date] {
        Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT agent, expires_at FROM agent_sign_in_code WHERE expires_at > ?", arguments: [t])
            .map { ($0["agent"], date($0["expires_at"])!) })
    }

    // MARK: From the app

    struct AppTokens: Sendable { var access: String, refresh: String }

    /// Takes my code, and gives the app one to fetch its tokens with. nil: that isn't a code of mine, or not any more.
    func authorize(code: String, client: String, app: String, host: String, redirect: String, challenge: String, now: Date = Date()) throws -> (agent: String, code: String)? {
        guard let code = SetupCode.normalize(code) else { return nil }
        let hash = Self.hash(code), t = now.timeIntervalSince1970
        // Most of what strangers try stops here, without a write.
        let find = "SELECT c.agent FROM agent_sign_in_code c JOIN agent a ON a.name = c.agent WHERE c.code_hash = ? AND c.expires_at > ? AND a.remote AND a.revoked_at IS NULL"
        guard try db.read({ try String.fetchOne($0, sql: find, arguments: [hash, t]) }) != nil else { return nil }
        return try db.write { db in
            guard let agent = try String.fetchOne(db, sql: find, arguments: [hash, t]) else { return nil }
            try Self.pruneSignIns(db, t)
            try db.execute(sql: "DELETE FROM agent_sign_in_code WHERE code_hash = ?", arguments: [hash])
            let id = UUID().uuidString, authorization = Self.randomToken(prefix: "")
            try db.execute(sql: "INSERT INTO agent_grant (id, agent, client, app, host, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                           arguments: [id, agent, Self.hash(client), app, host, t])
            try db.execute(sql: "INSERT INTO agent_authorization (code_hash, grant_id, redirect, challenge, expires_at) VALUES (?, ?, ?, ?, ?)",
                           arguments: [Self.hash(authorization), id, redirect, challenge, t + Self.authorizationLifetime])
            return (agent, authorization)
        }
    }

    /// The first tokens. nil: the code is wrong, late or not this app's. Used twice, someone else has it too, so both lose their access.
    func exchange(authorization: String, client: String, redirect: String, verifier: String, now: Date = Date()) throws -> AppTokens? {
        let hash = Self.hash(authorization), t = now.timeIntervalSince1970
        let find = "SELECT z.*, g.client FROM agent_authorization z JOIN agent_grant g ON g.id = z.grant_id WHERE z.code_hash = ? AND z.expires_at > ?"
        guard try db.read({ try Row.fetchOne($0, sql: find, arguments: [hash, t]) }) != nil else { return nil }
        return try db.write { db in
            guard let row = try Row.fetchOne(db, sql: find, arguments: [hash, t]),
                  Self.equal(row["client"], Self.hash(client)), row["redirect"] == redirect, Self.equal(row["challenge"], Self.challenge(for: verifier))
            else { return nil }
            let id: String = row["grant_id"]
            guard (row["used_at"] as Double?) == nil else {
                try db.execute(sql: "DELETE FROM agent_grant WHERE id = ?", arguments: [id])
                return nil
            }
            try db.execute(sql: "UPDATE agent_authorization SET used_at = ? WHERE code_hash = ?", arguments: [t, hash])
            return try Self.newTokens(id, t, db)
        }
    }

    /// The next tokens, for a refresh token that hasn't been used.
    func refresh(_ token: String, client: String, now: Date = Date()) throws -> AppTokens? {
        let hash = Self.hash(token), t = now.timeIntervalSince1970
        let find = "SELECT k.grant_id, k.used_at, g.client FROM agent_token k JOIN agent_grant g ON g.id = k.grant_id WHERE k.hash = ? AND k.kind = 'refresh' AND k.expires_at > ?"
        guard try db.read({ try Row.fetchOne($0, sql: find, arguments: [hash, t]) }) != nil else { return nil }
        return try db.write { db in
            guard let row = try Row.fetchOne(db, sql: find, arguments: [hash, t]), Self.equal(row["client"], Self.hash(client)) else { return nil }
            let id: String = row["grant_id"]
            if let used = row["used_at"] as Double? {
                guard t - used <= Self.refreshGrace else {
                    try db.execute(sql: "DELETE FROM agent_grant WHERE id = ?", arguments: [id])
                    return nil
                }
            } else {
                // And any other of this grant's, given out within the grace: an app goes on with one, so whoever goes on with another isn't it.
                try db.execute(sql: "UPDATE agent_token SET used_at = ?, expires_at = ? WHERE grant_id = ? AND kind = 'refresh' AND used_at IS NULL",
                               arguments: [t, t + Self.refreshMemory, id])
            }
            try Self.pruneSignIns(db, t)
            return try Self.newTokens(id, t, db)
        }
    }

    /// The agent an app's access token is for, by the token's hash.
    func signedIn(_ hash: String, session: String?, _ t: Double) throws -> Caller? {
        guard let row = try db.read({ try Row.fetchOne($0, sql: """
            SELECT g.id, g.last_used, a.name, a.scope, a.permissions, a.limits, a.paused
            FROM agent_token k JOIN agent_grant g ON g.id = k.grant_id JOIN agent a ON a.name = g.agent
            WHERE k.hash = ? AND k.kind = 'access' AND k.expires_at > ? AND a.remote AND a.revoked_at IS NULL
            """, arguments: [hash, t]) }) else { return nil }
        if (row["last_used"] as Double?).map({ t - $0 > Self.touchInterval }) ?? true {
            let id: String = row["id"]
            try? db.write { try $0.execute(sql: "UPDATE agent_grant SET last_used = ? WHERE id = ?", arguments: [t, id]) }
        }
        let policy = try Self.policy(row)
        return Caller(principal: .agent(policy, session: session ?? ServerStore.noSession), deviceID: nil, rateKey: "agent/\(policy.name)", isOwner: false, isRemote: true)
    }

    private static func newTokens(_ grant: String, _ t: Double, _ db: Database) throws -> AppTokens {
        let tokens = AppTokens(access: randomToken(prefix: "bua_"), refresh: randomToken(prefix: "bug_"))
        for (token, kind, life) in [(tokens.access, "access", accessLifetime), (tokens.refresh, "refresh", refreshLifetime)] {
            try db.execute(sql: "INSERT INTO agent_token (hash, grant_id, kind, expires_at) VALUES (?, ?, ?, ?)", arguments: [hash(token), grant, kind, t + life])
        }
        return tokens
    }

    /// What has lapsed, and sign-ins that came to nothing or weren't used for so long that they lapsed too.
    static func pruneSignIns(_ db: Database, _ t: Double) throws {
        try db.execute(sql: "DELETE FROM agent_sign_in_code WHERE expires_at <= ?", arguments: [t])
        try db.execute(sql: "DELETE FROM agent_authorization WHERE expires_at <= ?", arguments: [t])
        try db.execute(sql: "DELETE FROM agent_token WHERE expires_at <= ?", arguments: [t])
        try db.execute(sql: """
            DELETE FROM agent_grant WHERE NOT EXISTS (SELECT 1 FROM agent_token WHERE grant_id = agent_grant.id)
              AND NOT EXISTS (SELECT 1 FROM agent_authorization WHERE grant_id = agent_grant.id)
            """)
    }

    /// PKCE's S256.
    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL text: some StringProtocol) {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }
}
