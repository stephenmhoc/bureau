import BureauCore
import Foundation
import GRDB

/// What my devices are told about at once: an agent that needs me, or that has done what I gave it.
public enum NoticeKind: String, Codable, Sendable { case ask, done }

/// The op log since a cursor, as far as notices go.
public struct NoticeChanges: Sendable {
    /// Up to where the log was read. Ask again from here if `more`.
    public var cursor: Int64
    public var more: Bool
    /// To-dos an agent asked about, flagged or finished, in order: the last word on each, whether or not it still stands.
    public var notices: [(todo: UUID, kind: NoticeKind, at: Date)]
    /// Every record that changed, once for each who changed it, and when the last of all that was.
    public var changed: [(ref: RecordRef, actor: Actor)]
    public var last = Date.distantPast
}

extension ServerStore {
    /// Reads the log rather than being told of each op, so it makes no difference which route a change came by, and a
    /// server that stopped straight after one still finds it. Only an agent's own changes count: one that a device sends
    /// back after a restore isn't news.
    public func noticeChanges(after cursor: Int64, limit: Int = 2000, _ db: Database) throws -> NoticeChanges {
        let rows = try Row.fetchAll(db, sql: "SELECT seq, record_type, record_id, actor, before, at FROM oplog WHERE seq > ? ORDER BY seq LIMIT ?", arguments: [cursor, limit])
        var out = NoticeChanges(cursor: rows.last?["seq"] ?? cursor, more: rows.count == limit, notices: [], changed: [])
        var seen: Set<String> = []
        for row in rows {
            guard let type = RecordType(rawValue: row["record_type"]), let id = UUID(uuidString: row["record_id"]), let actor = Actor(row["actor"] as String) else { continue }
            let before = try JSON.decode(Fields.self, row["before"]), ref = RecordRef(type, id)
            guard !before.isEmpty else { continue }
            let at = Date(timeIntervalSince1970: Double(row["at"] as Int64) / 1000)
            out.last = max(out.last, at)
            if seen.insert("\(ref) \(actor)").inserted { out.changed.append((ref, actor)) }
            guard type == .todo, actor.isAgent,
                  let text = try String.fetchOne(db, sql: "SELECT op FROM oplog WHERE seq = ?", arguments: [row["seq"] as Int64]) else { continue }
            let fields: Fields = switch try JSON.decode(Op.self, text).kind {
            case .create(let f), .set(let f): f
            default: [:]
            }
            /// What this op made of a field, if it changed it.
            func new(_ key: String) -> Value? { before[key] == nil ? nil : fields[key] }
            let asks = new("needsYou")?.bool == true || Self.isAsked(new("question")) || (new("reply")?.isNull == true && Self.isAsked(fields["question"]))
            guard asks || new("state")?.string == "completed" else { continue }
            out.notices.removeAll { $0.todo == id }
            out.notices.append((id, asks ? .ask : .done, at))
        }
        return out
    }

    /// Blank, the app takes it for none.
    private static func isAsked(_ question: Value?) -> Bool { question?.string.map { !$0.allSatisfy(\.isWhitespace) } ?? false }

    /// Whether what a notice says is still so: the agent still waits for me, or what I gave it is still done.
    public func stillStands(_ kind: NoticeKind, todo: UUID, _ db: Database) throws -> Bool {
        guard let state = try load(RecordRef(.todo, todo), db), !state.deleted, !state.purged else { return false }
        let f = state.fields
        switch kind {
        case .ask: return f["state"]?.string == "open" && (f["needsYou"]?.bool == true || (Self.isAsked(f["question"]) && f["reply"]?.string == nil))
        case .done:
            let agent = f["completedBy"]?.string.flatMap(Actor.init)?.agentName
            return f["state"]?.string == "completed" && agent != nil && f["assignee"]?.string == agent
        }
    }

    /// A record as a device with this scope may see it, or nil.
    public func visible(_ ref: RecordRef, in scope: Scope, _ db: Database) throws -> RecordState? {
        let device = Principal.device(name: "", scope: scope), lookup = { (ref: RecordRef) in self.current(ref, db) }
        guard let state = lookup(ref), device.mayRead(state, lookup: lookup),
              Placing.placements(of: ref, fields: state.fields, lookup: { lookup($0)?.fields }).allSatisfy(scope.contains) else { return nil }
        return state
    }

    /// One to-do, for a device that was told only its id.
    public func noticeTodo(_ id: UUID, in scope: Scope) throws -> RecordState? {
        try db.read { try visible(RecordRef(.todo, id), in: scope, $0) }
    }
}
