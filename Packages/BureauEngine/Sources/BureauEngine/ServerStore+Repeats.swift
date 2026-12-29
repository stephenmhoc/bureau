import BureauCore
import Foundation
import GRDB

/// Works out what follows a repeating to-do completed at a moment: the id its next copy always has, and the copy's
/// fields but for its place in the list. nil when the rule has ended. The rules live in BureauKit, which this can't see:
/// see `NextCopy.onServer`.
/// - Throws: an `OpError` when it can't be sure to come to what my own devices would.
public typealias NextCopyMaker = @Sendable (RecordState, TimeZone?, Date) throws(OpError) -> (id: UUID, fields: Fields)?

/// When I complete a repeating to-do, my device makes the next one. When an agent does, the server makes it, in the same
/// transaction. It has the id my devices would give it, so one of mine that completes the same to-do can't add another.
extension ServerStore {
    func makeNextCopy(of done: RecordState, was: RecordState, _ op: Op, now: Date, _ db: Database) throws {
        guard let nextCopy, done.ref.type == .todo, !(done.fields["repeat"] ?? .null).isNull else { return }
        guard was.fields["state"] == "open" else { throw OpError.forbidden("the owner hasn't accepted it yet") }
        guard var (id, fields) = try nextCopy(done, try timeZone(known: db), now) else { return }
        if try isCopyMadeToday(done.ref.id, now: now, db) { throw OpError.forbidden("it repeats, and this one only came round today") }
        var there = try load(RecordRef(.todo, id), db)
        // A copy deleted for good keeps its id forever: the next takes one derived from it, as on my devices.
        while there?.purged == true { id = .derived(from: id, "after-purge"); there = try load(RecordRef(.todo, id), db) }
        fields["sortKey"] = .string(try key(after: done, db))

        guard let there else {
            let make = Op(id: .derived(from: op.id, "next-copy"), actor: op.actor, record: RecordRef(.todo, id), kind: .create(fields), clock: op.clock)
            try OpValidator.validate(make)
            var outcome = try Reducer.reduce(make, nil) { _ in nil }
            // The next of my to-dos is mine too, not one the agent thought of.
            outcome.state.createdBy = try owner(of: was, not: op.actor, db)
            _ = try commit(make, outcome, isNew: true, now: now, db)
            return
        }
        // Made already, by a device of mine that had completed it before.
        guard there.deleted else { return }
        // Taken back when I reopened the to-do: it comes back, with every field written afresh.
        for key in there.clocks.keys where key != Schema.deleted && fields[key] == nil { fields[key] = .null }
        var state = there, clock = max(op.clock, there.clocks.values.max() ?? .zero)
        for (name, kind) in [("next-copy-back", Op.Kind.restore), ("next-copy", .set(fields))] {
            clock = HLC(millis: clock.millis, counter: clock.counter &+ 1, node: op.clock.node)
            let step = Op(id: .derived(from: op.id, name), actor: op.actor, record: there.ref, kind: kind, clock: clock)
            try OpValidator.validate(step)
            state = try commit(step, Reducer.reduce(step, state) { _ in nil }, isNew: false, now: now, db).state
        }
    }

    /// Whether an agent finishing the one before brought this about today. It could otherwise date each copy back and finish
    /// that too, without end.
    private func isCopyMadeToday(_ id: UUID, now: Date, _ db: Database) throws -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        if let zone = try timeZone(known: db) { calendar.timeZone = zone }
        let midnight = Int64(calendar.startOfDay(for: now).timeIntervalSince1970 * 1000)
        return try String.fetchAll(db, sql: "SELECT op FROM oplog WHERE record_type = 'todo' AND record_id = ? AND actor LIKE 'agent/%' AND at >= ?",
                                   arguments: [id.uuidString, midnight]).contains { row in
            // The server's own create of a copy: one an agent makes itself is the first of its series.
            guard case .create(let f) = try JSON.decode(Op.self, row).kind, case .object(let rule)? = f["repeat"] else { return false }
            return rule["occurrence"]?.int ?? 1 > 1
        }
    }

    /// Who the copy is from: whoever made the to-do, or me if the agent did and I've changed it since.
    private func owner(of todo: RecordState, not agent: Actor, _ db: Database) throws -> Actor {
        guard let name = agent.agentName, todo.createdBy.agentName == name else { return todo.createdBy }
        return try String.fetchOne(db, sql: """
            SELECT actor FROM oplog WHERE record_type = 'todo' AND record_id = ? AND before != '{}' AND actor LIKE 'user/%' ORDER BY seq DESC LIMIT 1
            """, arguments: [todo.ref.id.uuidString]).flatMap { Actor($0) } ?? agent
    }

    /// Just under the to-do it follows, as my devices put it.
    private func key(after todo: RecordState, _ db: Database) throws -> String {
        guard let own = todo.fields["sortKey"]?.string, SortKey.isValid(own) else { return try SortKey.between(nil, nil) }
        var sql = "SELECT MIN(json_extract(fields, '$.sortKey')) FROM record WHERE type = 'todo' AND deleted = 0 AND json_extract(fields, '$.sortKey') > ?"
        var arguments: StatementArguments = [own]
        for key in ["project", "heading", "area"] {
            guard let id = todo.fields[key]?.string else { sql += " AND json_extract(fields, '$.\(key)') IS NULL"; continue }
            sql += " AND \(Self.reference(key)) = ?"
            arguments += [id.lowercased()]
        }
        return try SortKey.between(own, String.fetchOne(db, sql: sql, arguments: arguments).flatMap { SortKey.isValid($0) ? $0 : nil })
    }
}
