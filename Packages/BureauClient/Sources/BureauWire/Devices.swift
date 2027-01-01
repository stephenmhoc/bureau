import BureauCore
import Foundation

// Messages for adding, approving and revoking devices and agent keys. All of them travel sealed like everything
// else. Setup codes, secrets, tokens and keys appear only in these bodies, never in logs.

/// What a device runs on, shown in the Devices list.
public enum DevicePlatform: String, Codable, Sendable, CaseIterable {
    case mac, iphone, cli
}

public enum DeviceName {
    /// Lowercase letters, digits and dashes, up to 40. Ops are signed `user/<name>`.
    public static func isValid(_ name: String) -> Bool {
        (1...40).contains(name.utf8.count) && name.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D }
    }
}

/// Short codes a person can read out or type: Crockford base32, grouped in fours.
public enum SetupCode {
    public static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    /// 12 characters, 60 bits: plenty for a single-use code that lives 10 minutes behind rate limits.
    public static let length = 12

    /// Uppercases, drops spaces and dashes, and reads the letters people confuse (O, I, L) as the digits they look
    /// like. Nil when anything else is wrong.
    public static func normalize(_ text: String) -> String? {
        var out = ""
        for c in text.uppercased() {
            switch c {
            case " ", "-": continue
            case "O": out.append("0")
            case "I", "L": out.append("1")
            default:
                guard alphabet.contains(c) else { return nil }
                out.append(c)
            }
        }
        return out.count == length ? out : nil
    }

    /// `ABCD-EFGH-JKMN` for display.
    public static func display(_ code: String) -> String {
        stride(from: 0, to: code.count, by: 4).map { i -> String in
            let start = code.index(code.startIndex, offsetBy: i)
            return String(code[start..<code.index(start, offsetBy: min(4, code.count - i))])
        }.joined(separator: "-")
    }
}

public struct InviteRequest: Codable, Sendable, Equatable {
    public init() {}
}

public struct InviteResponse: Codable, Sendable, Equatable {
    /// Normalized, without dashes. Single use.
    public var code: String
    public var expiresAt: Date
    public init(code: String, expiresAt: Date) { self.code = code; self.expiresAt = expiresAt }
}

public struct RegisterRequest: Codable, Sendable, Equatable {
    public var code: String
    /// The name the device asks for. The approving device can change it.
    public var name: String
    public var platform: DevicePlatform
    public init(code: String, name: String, platform: DevicePlatform) { self.code = code; self.name = name; self.platform = platform }
}

public struct RegisterResponse: Codable, Sendable, Equatable {
    public var registration: UUID
    /// Only the new device has this; it proves the claim is from the device that registered.
    public var secret: String
    /// Six digits, shown on both devices so the person can check they're approving the right one.
    public var verification: String
    /// When the registration lapses if nobody approves it.
    public var expiresAt: Date
    /// True when an owner (recovery) code was used: approved already, with the whole library.
    public var approved: Bool
    public init(registration: UUID, secret: String, verification: String, expiresAt: Date, approved: Bool) {
        self.registration = registration
        self.secret = secret
        self.verification = verification
        self.expiresAt = expiresAt
        self.approved = approved
    }
}

public struct ClaimRequest: Codable, Sendable, Equatable {
    public var registration: UUID
    public var secret: String
    public init(registration: UUID, secret: String) { self.registration = registration; self.secret = secret }
}

public struct ClaimResponse: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case pending, approved, denied, expired }
    public var status: Status
    /// Only when approved: the device token, `bud_…`. Each claim makes a new one and the server keeps only its hash,
    /// so a lost answer can be claimed again until the device first uses its token.
    public var token: String?
    /// The name it was approved under, which may differ from the one it asked for.
    public var name: String?
    public var scope: Scope?
    public init(status: Status, token: String? = nil, name: String? = nil, scope: Scope? = nil) {
        self.status = status
        self.token = token
        self.name = name
        self.scope = scope
    }
}

public struct DeviceInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var platform: DevicePlatform?
    public var scope: Scope
    public var createdAt: Date
    public var lastSeen: Date?
    /// Owner devices have the whole library and may add, approve and revoke devices and agents.
    public var isOwner: Bool { scope.everything }
    public init(id: UUID, name: String, platform: DevicePlatform?, scope: Scope, createdAt: Date, lastSeen: Date?) {
        self.id = id
        self.name = name
        self.platform = platform
        self.scope = scope
        self.createdAt = createdAt
        self.lastSeen = lastSeen
    }
}

/// An app that signed in for an agent of mine (OAuth), instead of being given its key.
public struct AgentSignIn: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// What it calls itself, which anyone can choose, and where it was sent back to, which is where its access went.
    public var app: String
    public var host: String
    public var createdAt: Date
    public var lastUsed: Date?
    public init(id: UUID, app: String, host: String, createdAt: Date, lastUsed: Date? = nil) {
        (self.id, self.app, self.host, self.createdAt, self.lastUsed) = (id, app, host, createdAt, lastUsed)
    }
}

public struct AgentInfo: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var scope: Scope
    public var permissions: [Permission]
    public var paused: Bool
    public var createdAt: Date
    /// The most recent use of any of its keys or sign-ins.
    public var lastUsed: Date?
    /// Live keys: not revoked and not expired.
    public var keys: Int
    /// The soonest a live key expires, if any does.
    public var expiresAt: Date?
    /// Its daily limits, and today's use of them. nil from a server that doesn't count yet.
    public var limits: AgentLimits?
    public var today: AgentUsage?
    /// What it is, for its setup page and symbol, such as `claude-code`. nil: made on the server, or before there were pages.
    public var kind: String?
    /// Whether it connects from the web, through the server's agent address, rather than with sealed requests.
    public var remote: Bool
    /// The apps signed in as it, and until when a code to sign in with is waiting to be used.
    public var signIns: [AgentSignIn] = []
    public var codeUntil: Date?
    /// Whether it has a way in: a key, or an app signed in.
    public var hasWayIn: Bool { keys > 0 || !signIns.isEmpty }
    /// Whether the server limits notes too. One from before it did sends no number for them, which `limits` reads as the usual one.
    public private(set) var limitsNotes = true
    public var id: String { name }

    private enum CodingKeys: String, CodingKey { case name, scope, permissions, paused, createdAt, lastUsed, keys, expiresAt, limits, today, kind, remote, signIns, codeUntil }
    private enum LimitKeys: String, CodingKey { case notes }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name), scope: try c.decode(Scope.self, forKey: .scope),
                  permissions: try c.decodePermissions(.permissions), paused: try c.decode(Bool.self, forKey: .paused),
                  createdAt: try c.decode(Date.self, forKey: .createdAt), lastUsed: try c.decodeIfPresent(Date.self, forKey: .lastUsed),
                  keys: try c.decode(Int.self, forKey: .keys), expiresAt: try c.decodeIfPresent(Date.self, forKey: .expiresAt),
                  limits: try c.decodeIfPresent(AgentLimits.self, forKey: .limits), today: try c.decodeIfPresent(AgentUsage.self, forKey: .today),
                  kind: try c.decodeIfPresent(String.self, forKey: .kind), remote: try c.decodeIfPresent(Bool.self, forKey: .remote) ?? false)
        signIns = try c.decodeIfPresent([AgentSignIn].self, forKey: .signIns) ?? []
        codeUntil = try c.decodeIfPresent(Date.self, forKey: .codeUntil)
        limitsNotes = try limits != nil && c.nestedContainer(keyedBy: LimitKeys.self, forKey: .limits).contains(.notes)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(scope, forKey: .scope)
        try c.encode(permissions, forKey: .permissions)
        try c.encode(paused, forKey: .paused)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(lastUsed, forKey: .lastUsed)
        try c.encode(keys, forKey: .keys)
        try c.encodeIfPresent(expiresAt, forKey: .expiresAt)
        try c.encodeIfPresent(limits, forKey: .limits)
        try c.encodeIfPresent(today, forKey: .today)
        try c.encodeIfPresent(kind, forKey: .kind)
        if remote { try c.encode(remote, forKey: .remote) }
        if !signIns.isEmpty { try c.encode(signIns, forKey: .signIns) }
        try c.encodeIfPresent(codeUntil, forKey: .codeUntil)
    }

    public init(name: String, scope: Scope, permissions: [Permission], paused: Bool, createdAt: Date, lastUsed: Date?, keys: Int,
                expiresAt: Date?, limits: AgentLimits? = nil, today: AgentUsage? = nil, kind: String? = nil, remote: Bool = false) {
        self.name = name
        self.scope = scope
        self.permissions = permissions
        self.paused = paused
        self.createdAt = createdAt
        self.lastUsed = lastUsed
        self.keys = keys
        self.expiresAt = expiresAt
        self.limits = limits
        self.today = today
        (self.kind, self.remote) = (kind, remote)
    }
}

public struct PendingDeviceInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var platform: DevicePlatform
    public var verification: String
    public var createdAt: Date
    public var expiresAt: Date
    public init(id: UUID, name: String, platform: DevicePlatform, verification: String, createdAt: Date, expiresAt: Date) {
        self.id = id
        self.name = name
        self.platform = platform
        self.verification = verification
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

public struct DeviceListRequest: Codable, Sendable, Equatable {
    public init() {}
}

public struct DeviceListResponse: Codable, Sendable, Equatable {
    /// Devices that can sync now. Revoked ones aren't listed.
    public var devices: [DeviceInfo]
    /// Agents not revoked.
    public var agents: [AgentInfo]
    /// Registrations waiting for approval.
    public var pending: [PendingDeviceInfo]
    /// The calling device's id.
    public var you: UUID
    /// Where agents on the web reach this server, such as `https://…/mcp`. nil: that's off.
    public var agentAddress: String?
    /// Whether that address is on, which `AgentWebRequest` changes. nil: the server has none to turn on, or is from before it could be.
    public var agentWeb: Bool?
    /// What the server can do for agents. nil from one before 0.5, which can't make the agents this version's Settings does;
    /// from 2 on, apps can sign in for them, and from 3 on what they may do is said as `Permission` is now.
    public var agentFeatures: Int?
    public init(devices: [DeviceInfo], agents: [AgentInfo], pending: [PendingDeviceInfo], you: UUID, agentAddress: String? = nil, agentWeb: Bool? = nil, agentFeatures: Int? = nil) {
        (self.agentAddress, self.agentWeb, self.agentFeatures) = (agentAddress, agentWeb, agentFeatures)
        self.devices = devices
        self.agents = agents
        self.pending = pending
        self.you = you
    }
}

public struct ApproveRequest: Codable, Sendable, Equatable {
    public var registration: UUID
    public var scope: Scope
    /// Overrides the name the device asked for.
    public var name: String?
    public init(registration: UUID, scope: Scope, name: String? = nil) { self.registration = registration; self.scope = scope; self.name = name }
}

public struct DenyRequest: Codable, Sendable, Equatable {
    public var registration: UUID
    public init(registration: UUID) { self.registration = registration }
}

public struct RevokeDeviceRequest: Codable, Sendable, Equatable {
    public var device: UUID
    public init(device: UUID) { self.device = device }
}

public struct CreateAgentKeyRequest: Codable, Sendable, Equatable {
    public var name: String
    /// When the agent exists, these and the scope must be the ones it has, or the server answers 409.
    public var permissions: [Permission]
    public var scope: Scope
    public var expiresAt: Date?
    /// Daily limits. nil leaves an existing agent's as they are, and gives a new one `AgentLimits.standard`.
    public var limits: AgentLimits?
    /// See `AgentInfo`. An existing agent's `remote` must be the same; its kind stays what it was.
    public var kind: String?
    public var remote: Bool?
    /// Its other keys stop working, as when one was lost.
    public var replaces: Bool?
    public init(name: String, permissions: [Permission], scope: Scope, expiresAt: Date? = nil, limits: AgentLimits? = nil, kind: String? = nil, remote: Bool? = nil, replaces: Bool? = nil) {
        (self.kind, self.remote, self.replaces) = (kind, remote, replaces)
        self.name = name
        self.permissions = permissions
        self.scope = scope
        self.expiresAt = expiresAt
        self.limits = limits
    }

    private enum CodingKeys: String, CodingKey { case name, permissions = "may", scope, expiresAt, limits, kind, remote, replaces }
}

public struct AgentKeyResponse: Codable, Sendable, Equatable {
    public var name: String
    /// `bur_…`, shown once. The server keeps only its hash.
    public var key: String
    public init(name: String, key: String) { self.name = name; self.key = key }
}

/// The access a new agent gets. One that exists must have the same, as for another key.
public struct AgentSignInCodeRequest: Codable, Sendable, Equatable {
    public var name: String
    public var permissions: [Permission]
    public var scope: Scope
    public var limits: AgentLimits?
    public init(name: String, permissions: [Permission], scope: Scope, limits: AgentLimits? = nil) {
        (self.name, self.permissions, self.scope, self.limits) = (name, permissions, scope, limits)
    }

    private enum CodingKeys: String, CodingKey { case name, permissions = "may", scope, limits }
}

public struct RevokeSignInRequest: Codable, Sendable, Equatable {
    public var name: String
    public var signIn: UUID
    public init(name: String, signIn: UUID) { (self.name, self.signIn) = (name, signIn) }
}

public struct AgentNameRequest: Codable, Sendable, Equatable {
    public var name: String
    public init(name: String) { self.name = name }
}

public struct AgentLimitsRequest: Codable, Sendable, Equatable {
    public var name: String
    public var limits: AgentLimits
    public init(name: String, limits: AgentLimits) { self.name = name; self.limits = limits }
}

/// Changes what an agent may do, from its next request on. Its keys stay.
public struct AgentAccessRequest: Codable, Sendable, Equatable {
    public var name: String
    public var permissions: [Permission]
    public var scope: Scope
    public init(name: String, permissions: [Permission], scope: Scope) { (self.name, self.permissions, self.scope) = (name, permissions, scope) }

    /// Not `permissions`, as apps before 0.11 say it: they can't see what there is now, and would take all of it away.
    private enum CodingKeys: String, CodingKey { case name, permissions = "may", scope }
}

public struct PauseAgentRequest: Codable, Sendable, Equatable {
    public var name: String
    public var paused: Bool
    public init(name: String, paused: Bool) { self.name = name; self.paused = paused }
}

public struct AgentWebRequest: Codable, Sendable, Equatable {
    public var on: Bool
    public init(on: Bool) { self.on = on }
}

/// An empty success body.
public struct Acknowledged: Codable, Sendable, Equatable {
    public var ok: Bool
    public init() { ok = true }
}
