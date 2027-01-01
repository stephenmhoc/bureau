import BureauCore
import Foundation
import GRDB

/// A record's history, read from the op log.
///
/// The log keeps each op whole with its clock, and `before` for the fields it changed. What became of the other fields
/// it wrote isn't stored, but follows from the ops before it: replaying them through the reducer gives each field's
/// value and clock at that point, which is what the op met when it arrived.
extension ServerStore {
    /// A page stops early once its ops and what they replaced hold this much JSON, so long notes can't make one huge.
    static let historyPageBytes = 1 << 20

    /// The fields that name the list a record is in.
    private static let places: [String: RecordType] = ["area": .area, "project": .project, "folder": .folder, "heading": .heading]

    /// Throws `OpError.outOfScope` for a record that doesn't exist or that the caller can't read, exactly alike.
    public func history(_ request: HistoryRequest, as principal: Principal) throws -> HistoryResponse {
        if case .agent(let policy, _) = principal {
            if policy.revoked { throw PullError.revoked }
            if policy.paused { throw PullError.agentPaused }
        }
        let ref = request.record
        guard HistoryRequest.types.contains(ref.type) else { throw OpError.invalid("no history for that type") }
        let limit = max(1, min(request.limit, 200))
        return try db.read { db in
            let scope = principal.scope
            let lookup = { (ref: RecordRef) in self.current(ref, db)?.fields }
            guard let record = try load(ref, db), principal.mayRead(record, lookup: { self.current($0, db) }),
                  Placing.placements(of: ref, fields: record.fields, lookup: lookup).allSatisfy(scope.contains)
            else { throw OpError.outOfScope }
            // Nothing is left to say where a purged record was filed, so only a caller who sees everything gets its log.
            guard scope.everything || !record.purged else { throw OpError.outOfScope }
            var floor = scope.everything ? HistoryFloor() : try historyFloor(ref, scope: scope, db)
            if case .agent(let policy, _) = principal { floor.raise(to: try givenFloor(record, to: policy, db)) }

            var replay = HistoryReplay(redacted: record.purged)
            var page: [(entry: HistoryEntry, bytes: Int)] = [], bytes = 0, more = false
            let rows = try Row.fetchCursor(db, sql: """
                SELECT seq, op, before, at FROM oplog WHERE record_type = ? AND record_id = ? AND seq < ? ORDER BY seq
                """, arguments: [ref.type.rawValue, ref.id.uuidString, request.before ?? .max])
            while let row = try rows.next() {
                let text: String = row["op"], before: String = row["before"], seq: Int64 = row["seq"]
                let size = text.utf8.count + before.utf8.count
                let op = try JSON.decode(Op.self, text)
                var entry = try replay.entry(for: op, before: JSON.decode(Fields.self, before), seq: seq,
                                             received: Date(timeIntervalSince1970: Double(row["at"] as Int64) / 1000))
                guard floor.shows(seq, op.clock) else { continue }
                // Nor who made a change the caller can't see.
                for i in entry.changes.indices where replay.keptBy[entry.changes[i].field].map({ !floor.shows($0.seq, $0.clock) }) ?? false {
                    entry.changes[i].newer = nil
                }
                if !scope.everything {
                    // A move out of sight that lost never took the record out of scope, but it names where it was going.
                    entry.changes.removeAll { change in
                        guard change.outcome == .superseded, let type = Self.places[change.field],
                              let id = change.to.string.flatMap(UUID.init(uuidString:)) else { return false }
                        guard let fields = lookup(RecordRef(type, id)) else { return true }
                        return !Placing.placements(of: RecordRef(type, id), fields: fields, lookup: lookup).allSatisfy(scope.contains)
                    }
                    if entry.changes.isEmpty { continue }
                }
                page.append((entry, size))
                bytes += size
                while page.count > limit || (bytes > Self.historyPageBytes && page.count > 1) {
                    bytes -= page.removeFirst().bytes
                    more = true
                }
            }
            return HistoryResponse(entries: page.reversed().map(\.entry), next: more ? page.first?.entry.seq : nil, purged: record.purged)
        }
    }

    /// Where a scoped caller's view of a record's history begins. The record may have come into scope from somewhere
    /// private, and what it said there stays there: only changes since it was last out of scope are shown, and not
    /// ones made (by their clock) before it came in. A project or heading it has been in counts too, since those move.
    func historyFloor(_ ref: RecordRef, scope: Scope, _ db: Database) throws -> HistoryFloor {
        var known: [RecordRef: HistoryFloor] = [:]
        return try historyFloor(ref, scope: scope, db, depth: 0, &known)
    }

    /// An agent that reads a to-do only because I gave it that one doesn't see what it said before.
    private func givenFloor(_ record: RecordState, to agent: AgentPolicy, _ db: Database) throws -> HistoryFloor {
        guard record.ref.type == .todo, !agent.mayRead(.todo, [:], createdBy: record.createdBy) else { return HistoryFloor() }
        let rows = try Row.fetchCursor(db, sql: """
            SELECT seq, op FROM oplog WHERE record_type = ? AND record_id = ? AND json_type(before, '$.assignee') IS NOT NULL ORDER BY seq DESC
            """, arguments: [record.ref.type.rawValue, record.ref.id.uuidString])
        while let row = try rows.next() {
            let op = try JSON.decode(Op.self, row["op"])
            if case .set(let f) = op.kind, f["assignee"]?.string == agent.name { return HistoryFloor(seq: row["seq"], clock: op.clock) }
        }
        return HistoryFloor()
    }

    /// - Parameter known: those worked out already: folders that moved about have often been in the same ones.
    private func historyFloor(_ ref: RecordRef, scope: Scope, _ db: Database, depth: Int, _ known: inout [RecordRef: HistoryFloor]) throws -> HistoryFloor {
        if let floor = known[ref] { return floor }
        // Where a purged project or heading was filed is gone too, so all of a record's time in it counts as private.
        guard depth < Placing.maxDepth, let record = try load(ref, db), !record.purged else { return .never }
        let lookup = { (ref: RecordRef) in self.current(ref, db)?.fields }
        var floor = HistoryFloor()
        var fields: Fields = [:], wasOut = false
        /// The projects, folders and headings it has been in: since which op, and until which if it has left.
        var parents: [RecordRef: Int64] = [:], stays: [(ref: RecordRef, from: Int64, until: HistoryFloor?)] = []
        let rows = try Row.fetchCursor(db, sql: "SELECT seq, op, before FROM oplog WHERE record_type = ? AND record_id = ? ORDER BY seq",
                                       arguments: [ref.type.rawValue, ref.id.uuidString])
        while let row = try rows.next() {
            let op = try JSON.decode(Op.self, row["op"]), changed = try JSON.decode(Fields.self, row["before"])
            switch op.kind {
            case .create(let f), .set(let f):
                for key in changed.keys where Placing.placementKeys.contains(key) { fields[key] = f[key] }
            default: break
            }
            let here = HistoryFloor(seq: (row["seq"] as Int64) + 1, clock: op.clock)
            let isOut = !Placing.placements(of: ref, fields: fields, lookup: lookup).allSatisfy(scope.contains)
            if wasOut || isOut { floor.raise(to: here) }
            wasOut = isOut
            let now = Set([("project", RecordType.project), ("folder", .folder), ("heading", .heading)].compactMap { key, type in
                fields[key]?.string.flatMap(UUID.init(uuidString:)).map { RecordRef(type, $0) }
            })
            for (gone, from) in parents where !now.contains(gone) { stays.append((gone, from, here)); parents[gone] = nil }
            for new in now where parents[new] == nil { parents[new] = row["seq"] }
        }
        stays += parents.map { ($0.key, $0.value, nil) }
        for stay in stays {
            // Only the time it was there counts: not what that project was before it came, or did after it left.
            let theirs = try historyFloor(stay.ref, scope: scope, db, depth: depth + 1, &known)
            guard stay.from < theirs.seq else { continue }
            guard let until = stay.until else { floor.raise(to: theirs); continue }
            floor.raise(to: HistoryFloor(seq: min(theirs.seq, until.seq), clock: min(theirs.clock, until.clock)))
        }
        known[ref] = floor
        return floor
    }
}

/// The first change a scoped caller may see: by sequence number, and by the clock it was made at.
struct HistoryFloor {
    static let never = HistoryFloor(seq: .max, clock: HLC(millis: .max, counter: .max, node: ""))

    var seq: Int64 = 0
    var clock: HLC = .zero

    func shows(_ seq: Int64, _ clock: HLC) -> Bool { seq >= self.seq && clock >= self.clock }

    mutating func raise(to other: HistoryFloor) {
        seq = max(seq, other.seq)
        clock = max(clock, other.clock)
    }
}

/// Replays a record's ops in the order the server applied them, saying what each one did to every field it wrote.
struct HistoryReplay {
    /// The record was purged: its ops' values are gone, so equal values prove nothing.
    let redacted: Bool
    private var state: RecordState?
    /// Who wrote each field last.
    private var authors: [String: (author: HistoryAuthor, seq: Int64, clock: HLC)] = [:]
    /// For each change the last entry lost, the op that was kept.
    private(set) var keptBy: [String: (seq: Int64, clock: HLC)] = [:]

    init(redacted: Bool) { self.redacted = redacted }

    /// - Parameter before: the op log's before-image: exactly the fields the op changed.
    mutating func entry(for op: Op, before: Fields, seq: Int64, received: Date) throws -> HistoryEntry {
        let author = HistoryAuthor(actor: op.actor, made: op.clock.date)
        var changes: [HistoryChange] = []
        var kind = HistoryEntry.Kind.set
        let deleted = Value.bool(state?.deleted ?? false)
        switch op.kind {
        case .create(let fields), .set(let fields):
            if case .create = op.kind { kind = .create }
            for key in fields.keys.sorted() {
                changes.append(change(key, to: fields[key] ?? .null, now: state?.fields[key] ?? .null, op, before))
            }
        case .delete:
            kind = .delete
            changes = [change(Schema.deleted, to: true, now: deleted, op, before)]
        case .restore:
            kind = .restore
            changes = [change(Schema.deleted, to: false, now: deleted, op, before)]
        case .purge:
            kind = .purge
            var c = HistoryChange(field: Schema.purged, to: true)
            if before[Schema.purged] == nil {
                // Either it was purged already, or something put it back from the Trash first.
                c.outcome = state?.purged == true ? .unchanged : .superseded
                if c.outcome == .superseded { c.newer = authors[Schema.deleted]?.author }
            }
            changes = [c]
        case .noteEdit, .review, .undoSession:
            throw OpError.invalid("no history for that type")
        }

        keptBy = [:]
        for c in changes where c.outcome == .superseded {
            keptBy[c.field] = authors[state?.purged == true ? Schema.purged : c.field == Schema.purged ? Schema.deleted : c.field].map { ($0.seq, $0.clock) }
        }

        let clocks = state?.clocks ?? [:]
        if let out = try? Reducer.reduce(op, state, bodyAt: { _ in nil }) { state = out.state }
        for (key, clock) in state?.clocks ?? [:] where clocks[key] != clock { authors[key] = (author, seq, op.clock) }
        return HistoryEntry(id: op.id, seq: seq, actor: op.actor, kind: kind, made: author.made, received: received, changes: changes)
    }

    private func change(_ field: String, to value: Value, now: Value, _ op: Op, _ before: Fields) -> HistoryChange {
        if let old = before[field] { return HistoryChange(field: field, from: old, to: value) }
        if state?.purged == true {
            return HistoryChange(field: field, to: value, outcome: .superseded, newer: authors[Schema.purged]?.author)
        }
        let lost = op.clock <= (state?.clocks[field] ?? .zero)
        // Writing the value it already has loses nothing, whichever is newer. A purged record's values are gone, but
        // whether it's deleted isn't.
        guard lost, now != value || (redacted && field != Schema.deleted) else {
            return HistoryChange(field: field, to: value, outcome: .unchanged)
        }
        return HistoryChange(field: field, to: value, outcome: .superseded, newer: authors[field]?.author)
    }
}
