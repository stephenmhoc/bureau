import Foundation

/// The protocol version every request carries. The server refuses clients below its minimum.
public enum ProtocolVersion {
    public static let current = 1
    public static let minimumSupported = 1
}

/// One change to one record, from any writer: a device, the CLI, MCP or a server job.
public struct Op: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: Codable, Sendable, Hashable {
        case create(Fields)
        case set(Fields)
        case delete
        case restore
        /// Deletes a record in the Trash for good: its fields are dropped everywhere, leaving a tombstone that no later
        /// op can write to. Only user devices may send it. See "Emptying the Trash" in ARCHITECTURE.md.
        case purge
        /// The note's whole new body and what it was edited from. The server merges it into the current text.
        /// Devices send `baseBody`, the exact text the person started from, which may include their own edits the
        /// server has but the device hasn't pulled yet. From an agent the server ignores it and uses its own copy of the
        /// revision, if the agent may read that.
        case noteEdit(baseRevision: Int64, body: String, baseBody: String? = nil)
        case review(revision: Int64, decision: ReviewDecision)
        case undoSession(String)
    }

    public enum ReviewDecision: String, Codable, Sendable { case keep, undo }

    /// Idempotency key, made by the client.
    public let id: UUID
    public let actor: Actor
    public let record: RecordRef
    public let kind: Kind
    public let clock: HLC
    public let protocolVersion: Int

    public init(id: UUID = .v7(), actor: Actor, record: RecordRef, kind: Kind, clock: HLC,
                protocolVersion: Int = ProtocolVersion.current) {
        self.id = id
        self.actor = actor
        self.record = record
        self.kind = kind
        self.clock = clock
        self.protocolVersion = protocolVersion
    }
}

public extension Op {
    /// The op with its content taken out: every value it writes becomes null and a note edit's text empty. What's left
    /// says who changed which fields of which record, and when. Kept in place of ops on a record that was purged.
    var redacted: Op {
        let kind: Kind = switch self.kind {
        case .create(let f): .create(f.mapValues { _ in .null })
        case .set(let f): .set(f.mapValues { _ in .null })
        case .noteEdit(let base, _, _): .noteEdit(baseRevision: base, body: "", baseBody: nil)
        default: self.kind
        }
        return Op(id: id, actor: actor, record: record, kind: kind, clock: clock, protocolVersion: protocolVersion)
    }

    /// The same op under another actor.
    func signed(by actor: Actor) -> Op {
        actor == self.actor ? self : Op(id: id, actor: actor, record: record, kind: kind, clock: clock, protocolVersion: protocolVersion)
    }

    /// A note edit without the sender's word for the text it was made on.
    var withoutBaseBody: Op {
        guard case .noteEdit(let base, let body, .some) = kind else { return self }
        return Op(id: id, actor: actor, record: record, kind: .noteEdit(baseRevision: base, body: body), clock: clock, protocolVersion: protocolVersion)
    }

    /// Whether it carries content (titles, notes, bodies, any field's value) rather than only deleting or restoring.
    var carriesContent: Bool {
        switch kind {
        case .create, .set, .noteEdit: true
        default: false
        }
    }
}

public enum OpError: Error, Hashable, Sendable, CustomStringConvertible {
    case invalid(String)
    case forbidden(String)
    case outOfScope
    case agentPaused
    case limitReached(String)
    /// An agent suggested the same thing again within minutes: a retry. The to-do is the first one.
    case duplicate(UUID)
    case notFound
    case unsupportedVersion

    public var description: String {
        switch self {
        case .invalid(let why): "invalid: \(why)"
        case .forbidden(let why): "forbidden: \(why)"
        case .outOfScope: "not found"   // the same words too
        case .agentPaused: "agent paused"
        case .limitReached(let what): "limit reached: \(what)"
        case .duplicate(let first): "duplicate of \(first.uuidString.lowercased())"
        case .notFound: "not found"
        case .unsupportedVersion: "unsupported protocol version"
        }
    }

    /// The machine-readable code sent to clients.
    public var code: String {
        switch self {
        case .invalid: "invalid"
        case .forbidden: "forbidden"
        case .outOfScope: "not_found"   // out of scope looks the same as missing
        case .agentPaused: "agent_paused"
        case .limitReached: "limit_reached"
        case .duplicate: "duplicate"
        case .notFound: "not_found"
        case .unsupportedVersion: "unsupported_version"
        }
    }
}

/// Shape checks that need no database: field names, types, required fields, which writes go through which kind.
public enum OpValidator {
    public static func validate(_ op: Op) throws(OpError) {
        guard op.protocolVersion >= ProtocolVersion.minimumSupported else { throw .unsupportedVersion }
        guard let specs = Schema.fields[op.record.type] else { throw .invalid("unknown record type") }

        switch op.kind {
        case .create(let fields):
            for spec in specs where spec.required && (fields[spec.name] ?? .null) == .null {
                throw .invalid("\(spec.name) is required")
            }
            try checkFields(fields, type: op.record.type, allowBody: true)
            if op.record.type == .attachment {
                guard Blob.isValidID(fields["blob"]?.string ?? "") else { throw .invalid("blob isn't a blob id") }
                guard Blob.isValidKey(fields["key"]?.string ?? "") else { throw .invalid("key isn't a blob key") }
                guard (0...Int64(Blob.maxPlainBytes)).contains(fields["size"]?.int ?? -1) else { throw .invalid("size is missing or too large") }
            }
        case .set(let fields):
            guard !fields.isEmpty else { throw .invalid("nothing to change") }
            try checkFields(fields, type: op.record.type, allowBody: false)
            // Which bytes it is and whose never change: another image is another attachment.
            if op.record.type == .attachment, let fixed = fields.keys.sorted().first(where: Schema.fixedAttachmentFields.contains) {
                throw .invalid("\(fixed) can't change")
            }
        case .delete, .restore:
            break
        case .purge:
            guard Schema.purgeable.contains(op.record.type) else { throw .invalid("only things that go to the Trash can be deleted for good") }
        case .noteEdit(let base, _, _):
            guard op.record.type == .note else { throw .invalid("only notes have bodies") }
            guard base >= 0 else { throw .invalid("bad base revision") }
        case .review:
            guard op.record.type == .note else { throw .invalid("only note revisions are reviewed") }
        case .undoSession(let session):
            guard op.record.type == .session, !session.isEmpty else { throw .invalid("undo needs a session") }
        }
    }

    static func checkFields(_ fields: Fields, type: RecordType, allowBody: Bool) throws(OpError) {
        for (name, value) in fields {
            guard let spec = Schema.spec(type, name) else { throw .invalid("unknown field \(name)") }
            if spec.serverOnly { throw .invalid("\(name) is set by the server") }
            if name == Schema.body && type == .note && !allowBody { throw .invalid("change a note's body with noteEdit") }
            if let problem = Schema.check(value, against: spec) { throw .invalid(problem) }
        }
    }
}
