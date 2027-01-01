import Foundation

/// Asks for a note's revisions, newest first: every version of its text the server keeps, and the conflict copies.
public struct RevisionsRequest: Codable, Sendable, Equatable {
    public var note: UUID
    /// The last page's `next`. nil starts at the newest.
    public var before: Int64?
    public var limit: Int
    public init(note: UUID, before: Int64? = nil, limit: Int = 50) { (self.note, self.before, self.limit) = (note, before, limit) }
}

public struct Revision: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case edit
        /// Text a merge couldn't use, kept whole. It never was the note's text.
        case conflict
    }

    /// What I made of it.
    public enum Review: String, Codable, Sendable {
        case unreviewed, kept, undone
        /// I asked to undo it, but later changes overlap: the text from before it is a conflict copy.
        case conflict
    }

    /// The number a `review` op names it by: the note's revision, counting from 0. A conflict copy never was one, and has
    /// a negative number of its own.
    public var id: Int64
    public var kind: Kind
    public var actor: Actor
    /// When it was written, by the clock of the device that wrote it, and when the server got it.
    public var made: Date
    public var received: Date
    /// nil for my own changes, and for the text a note began with: there's nothing to review.
    public var review: Review?
    /// The size of its text.
    public var bytes: Int

    public init(id: Int64, kind: Kind, actor: Actor, made: Date, received: Date, review: Review?, bytes: Int) {
        (self.id, self.kind, self.actor, self.made) = (id, kind, actor, made)
        (self.received, self.review, self.bytes) = (received, review, bytes)
    }

    /// Whether Undo applies: an agent's change that hasn't been undone.
    public var canUndo: Bool { kind == .edit && review != nil && review != .undone }
}

public struct RevisionsResponse: Codable, Sendable, Equatable {
    public var revisions: [Revision]
    /// Ask for older ones with this. nil when there are none.
    public var next: Int64?
    public init(revisions: [Revision], next: Int64?) { (self.revisions, self.next) = (revisions, next) }
}

public struct RevisionRequest: Codable, Sendable, Equatable {
    public var note: UUID
    public var id: Int64
    public init(note: UUID, id: Int64) { (self.note, self.id) = (note, id) }
}

/// One revision's text, and the text before it to compare it with. For a conflict copy that's the note as it was when the
/// copy was set aside.
public struct RevisionResponse: Codable, Sendable, Equatable {
    public var revision: Revision
    public var body: String
    /// nil for a note's first text, and when the caller may not see it.
    public var previous: String?
    public init(revision: Revision, body: String, previous: String?) { (self.revision, self.body, self.previous) = (revision, body, previous) }
}

/// Who an agent's key stands for: what it may do, and where.
public struct AgentSelf: Codable, Sendable, Equatable {
    public var name: String
    public var permissions: Set<Permission>
    public var scope: Scope
    /// Its daily limits, and what it has used of them today. nil from a server that doesn't count yet.
    public var limits: AgentLimits?
    public var today: AgentUsage?
    /// The time zone in Settings, such as `Europe/London`: whose day it is, wherever the agent runs. nil: none is set.
    public var timeZone: String?
    /// What I want every agent to know, from Settings › Agents.
    public var rules: String?
    public init(name: String, permissions: Set<Permission>, scope: Scope, limits: AgentLimits? = nil, today: AgentUsage? = nil, timeZone: String? = nil, rules: String? = nil) {
        (self.name, self.permissions, self.scope) = (name, permissions, scope)
        (self.limits, self.today, self.timeZone, self.rules) = (limits, today, timeZone, rules)
    }

    public var policy: AgentPolicy { AgentPolicy(name: name, permissions: permissions, scope: scope, limits: limits ?? .standard) }

    private enum CodingKeys: String, CodingKey { case name, permissions, scope, limits, today, timeZone, rules }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name), permissions: Set(try c.decodePermissions(.permissions)),
                  scope: try c.decode(Scope.self, forKey: .scope), limits: try c.decodeIfPresent(AgentLimits.self, forKey: .limits),
                  today: try c.decodeIfPresent(AgentUsage.self, forKey: .today), timeZone: try c.decodeIfPresent(String.self, forKey: .timeZone),
                  rules: try c.decodeIfPresent(String.self, forKey: .rules))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(permissions.map(\.rawValue).sorted(), forKey: .permissions)
        try c.encode(scope, forKey: .scope)
        try c.encodeIfPresent(limits, forKey: .limits)
        try c.encodeIfPresent(today, forKey: .today)
        try c.encodeIfPresent(timeZone, forKey: .timeZone)
        try c.encodeIfPresent(rules, forKey: .rules)
    }
}
