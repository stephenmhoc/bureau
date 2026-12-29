import BureauCore
import Foundation
import GRDB

/// Agents' daily limits, counted per agent and day of mine, whichever keys and sessions it used.
extension ServerStore {
    /// The time zone in Settings, or the server's own setting until there's one. nil: nobody has said, and it goes by UTC.
    public func timeZone() throws -> TimeZone? { try db.read { try knownZone($0) } }

    /// What I want every agent to know, from Settings. nil for nothing.
    public func agentRules() throws -> String? {
        try db.read { try load(Schema.settings, $0)?.fields[Schema.agentRules]?.string }.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    }

    func timeZone(known db: Database) throws -> TimeZone? { try knownZone(db) }

    private func knownZone(_ db: Database) throws -> TimeZone? {
        try load(Schema.settings, db)?.fields["timeZone"]?.string.flatMap(TimeZone.init(identifier:)) ?? fallbackZone
    }

    func timeZone(_ db: Database) throws -> TimeZone { try knownZone(db) ?? .gmt }

    /// An agent names records by id, and nothing stops it from making one up: a heading has to be in the to-do's project, a
    /// folder has to be there, and what it hands over is a note that it may read, or wrote.
    func checkPointers(_ op: Op, _ after: Fields, by agent: String, as principal: Principal, _ db: Database) throws {
        let written: Fields
        switch op.kind {
        case .create(let f), .set(let f): written = f
        default: return
        }
        func id(_ key: String) -> UUID? { after[key]?.string.flatMap(UUID.init(uuidString:)) }
        if op.record.type == .note, written[Schema.folder] != nil, let folder = id(Schema.folder) {
            guard try load(RecordRef(.folder, folder), db)?.deleted == false else { throw OpError.invalid("that folder isn't there") }
        }
        guard op.record.type == .todo else { return }
        if written["heading"] != nil || written["project"] != nil, let heading = id("heading") {
            guard let h = try load(RecordRef(.heading, heading), db), !h.deleted, let its = h.fields["project"]?.string.flatMap(UUID.init(uuidString:)),
                  id("project").map({ $0 == its }) ?? true else { throw OpError.invalid("that heading isn't in that project") }
        }
        if written["result"] != nil, let result = id("result") {
            guard let note = try load(RecordRef(.note, result), db), !note.deleted,
                  note.createdBy.agentName == agent || principal.mayRead(note, lookup: { self.current($0, db) }),
                  Placing.placements(of: note.ref, fields: note.fields, lookup: { self.current($0, db)?.fields }).allSatisfy(principal.scope.contains)
            else { throw OpError.invalid("the result must be a note that's there") }
        }
    }

    /// When an agent finished a to-do, and that it did, which it can't claim itself.
    static func finished(_ op: Op, _ before: Fields?, now: Date) -> Op {
        guard op.record.type == .todo, case .set(var f) = op.kind, f["state"] == "completed", before?["state"] != "completed" else { return op }
        (f["completedAt"], f["completedBy"]) = (.string(now.formatted(.iso8601)), .string(op.actor.description))
        return Op(id: op.id, actor: op.actor, record: op.record, kind: .set(f), clock: op.clock, protocolVersion: op.protocolVersion)
    }

    /// Agents can't say where in a list something goes, so it goes last, as a new to-do of mine does.
    func placedLast(_ op: Op, _ db: Database) throws -> Op {
        guard case .create(var f) = op.kind, [.todo, .project, .heading].contains(op.record.type), f["sortKey"] == nil, f["state"] != "suggested" else { return op }
        let keys = op.record.type == .todo ? ["project", "heading", "area"] : op.record.type == .project ? ["area"] : ["project"]
        var sql = "SELECT MAX(json_extract(fields, '$.sortKey')) FROM record WHERE type = ? AND deleted = 0", arguments: StatementArguments = [op.record.type.rawValue]
        for key in keys {
            guard let id = f[key]?.string else { sql += " AND json_extract(fields, '$.\(key)') IS NULL"; continue }
            sql += " AND \(Self.reference(key)) = ?"
            arguments += [id.lowercased()]
        }
        let last = try String.fetchOne(db, sql: sql, arguments: arguments).flatMap { SortKey.isValid($0) ? $0 : nil }
        f["sortKey"] = .string(try SortKey.between(last, nil))
        return Op(id: op.id, actor: op.actor, record: op.record, kind: .create(f), clock: op.clock, protocolVersion: op.protocolVersion)
    }

    /// What an agent has used of its limits today.
    public func usage(of agent: String, now: Date = Date()) throws -> AgentUsage { try db.read { try usage(of: agent, now: now, $0) } }

    func usage(of agent: String, now: Date, _ db: Database) throws -> AgentUsage {
        var out = AgentUsage(day: LocalDay.of(now, in: try timeZone(db)))
        for row in try Row.fetchAll(db, sql: "SELECT kind, used, blocked FROM agent_usage WHERE agent = ? AND day = ?", arguments: [agent, out.day]) {
            switch AgentLimits.Kind(rawValue: row["kind"]) {
            case .suggestions: (out.suggestions, out.blockedSuggestions) = (row["used"], row["blocked"])
            case .needsYou: (out.needsYou, out.blockedNeedsYou) = (row["used"], row["blocked"])
            case .notes: (out.notes, out.blockedNotes) = (row["used"], row["blocked"])
            case .changes: (out.changes, out.blockedChanges) = (row["used"], row["blocked"])
            case nil: break
            }
        }
        return out
    }

    func count(_ agent: String, _ kind: AgentLimits.Kind, blocked: Bool, now: Date, _ db: Database) throws {
        let column = blocked ? "blocked" : "used"
        try db.execute(sql: """
            INSERT INTO agent_usage (agent, day, kind, \(column)) VALUES (?, ?, ?, 1)
            ON CONFLICT (agent, day, kind) DO UPDATE SET \(column) = \(column) + 1
            """, arguments: [agent, LocalDay.of(now, in: try timeZone(db)), kind.rawValue])
    }
}
