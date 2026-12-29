import Foundation

/// The protocol version every request carries. The server refuses clients below its minimum.
public enum ProtocolVersion {
    /// 2 has folders.
    public static let current = 2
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
    // After a server was restored from a backup, `baseRevision` holds the sequence number that what's sent back had in the
    // history it lost, and the id is made from it: so the server can tell it apart, find what both sides started from, and take
    // the same from several devices once. Any other op's id is version 7.

    /// The text a note had, seen here, that the server lost.
    static func recovered(_ body: String, seq: Int64, over shown: String, of note: RecordRef, restore: Int64?, clock: HLC, actor: Actor) -> Op {
        Op(id: restore.map { recoveredID(note, restore: $0, seq: seq) } ?? .derived(from: .v7(), "recovered"), actor: actor, record: note,
           kind: .noteEdit(baseRevision: seq, body: body, baseBody: shown), clock: clock)
    }

    static func recoveredID(_ note: RecordRef, restore: Int64, seq: Int64) -> UUID { .derived(from: note.id, "recovered/\(restore)/\(seq)") }

    /// Whether it only sends back a text, whoever wrote it.
    var isRecovered: Bool { if case .noteEdit = kind { !actor.isAgent && id.uuid.6 >> 4 == 5 } else { false } }

    /// This edit of mine, which the server had taken as `seq` and lost, to be taken again unless it comes back in a `recovered` text.
    func retaken(restore: Int64, seq: Int64) -> Op {
        guard case .noteEdit(_, let body, let base) = kind else { return self }
        return Op(id: Self.retakenID(record, restore: restore, seq: seq), actor: actor, record: record, kind: .noteEdit(baseRevision: seq, body: body, baseBody: base), clock: clock)
    }

    static func retakenID(_ note: RecordRef, restore: Int64, seq: Int64) -> UUID {
        var id = UUID.derived(from: note.id, "retaken/\(restore)/\(seq)").uuid
        id.6 = (id.6 & 0x0F) | 0x80   // version 8: made our own way
        return UUID(uuid: id)
    }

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
    /// A device made a record again that's there already, where it can't see it.
    case elsewhere
    case notFound
    case unsupportedVersion

    public static let elsewhereReason = "not found: it's no longer on this device's lists"

    public var description: String {
        switch self {
        case .invalid(let why): "invalid: \(why)"
        case .forbidden(let why): "forbidden: \(why)"
        case .outOfScope: "not found"   // the same words too
        case .agentPaused: "agent paused"
        case .limitReached(let what): "limit reached: \(what)"
        case .duplicate(let first): "duplicate of \(first.uuidString.lowercased())"
        case .elsewhere: OpError.elsewhereReason
        case .notFound: "not found"
        case .unsupportedVersion: "unsupported protocol version"
        }
    }

    /// The machine-readable code sent to clients.
    public var code: String {
        switch self {
        case .invalid: "invalid"
        case .forbidden: "forbidden"
        case .elsewhere: "not_found"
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
