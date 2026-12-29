#if DEBUG
import BureauCore
import BureauEngine
import BureauKit
import Foundation

/// History for `-BureauSampleData`, which has no server: a made-up past for whatever is asked about, played into an
/// in-memory `ServerStore`, so what it shows is worked out exactly as for a real one. It ends at the present title.
extension SampleData {
    static func history(of library: Library) -> HistoryModel.Fetch {
        let store = library.store, now = Date()
        return { request in
            let server = try ServerStore()
            guard let state = try store.record(request.record), case .string(let title)? = state.fields["title"] else {
                return HistoryResponse(entries: [])
            }
            let isTodo = request.record.type == .todo
            let agent = AgentPolicy(name: "Claude Code", permissions: Set(Permission.allCases), scope: .all)
            /// - Parameters: days ago it was made, and days ago the server got it.
            func play(_ kind: Op.Kind, as principal: Principal, _ actor: Actor, made: Double, received: Double? = nil) throws {
                let at = now.addingTimeInterval(-made * 86_400)
                let clock = HLC(millis: UInt64(at.timeIntervalSince1970 * 1000), counter: 0, node: actor.description)
                _ = try server.push([Op(actor: actor, record: request.record, kind: kind, clock: clock)], as: principal,
                                    now: now.addingTimeInterval(-(received ?? made) * 86_400))
            }
            func mac(_ kind: Op.Kind, _ made: Double) throws {
                guard case .user(let name) = store.actor else { return }
                try play(kind, as: .device(name: name, scope: .all), store.actor, made: made)
            }
            func phone(_ kind: Op.Kind, _ made: Double, received: Double? = nil) throws {
                try play(kind, as: .device(name: "iphone", scope: .all), .user(device: "iphone"), made: made, received: received)
            }

            var first: Fields = ["title": .string("Draft: " + title)]
            for key in ["project", "area", "folder", "heading"] { first[key] = state.fields[key] }
            if isTodo { first["state"] = "open" }
            try mac(.create(first), 9)
            if isTodo {
                try mac(.set(["assignee": "Claude Code"]), 6.2)
                try play(.set(["checklist": .array([.object(["id": .ref(.v7()), "title": "Find last year's version", "done": false])]),
                               "notes": "Last year's version is in the shared folder."]),
                         as: .agent(agent, session: "sample"), .agent(agent: "Claude Code", session: "sample"), made: 6.1)
            }
            let deadline = Day(now).adding(days: 12).description
            if request.record.type != .area { try phone(.set(["deadline": .string(deadline)]), 4) }
            try mac(.set(["title": .string(title)]), 2)
            // Made on the phone before the Mac's rename, while it was offline; it reached the server after.
            try phone(.set(isTodo ? ["title": .string("Old: " + title), "tags": .array(["errand"])] : ["title": .string("Old: " + title)]), 3, received: 1)
            try phone(.set(["title": .string(title + "?")]), 2.5, received: 1)
            // Through JSON, as from a real server.
            return try JSONDecoder().decode(HistoryResponse.self, from: JSONEncoder().encode(
                server.history(request, as: .device(name: "sample", scope: .all))))
        }
    }

    /// Marks everything in the sample library as already sent, so only changes made since show as not synced.
    static func markSynced(_ library: Library) {
        guard let ops = try? library.store.pending(limit: .max) else { return }
        _ = try? library.store.acknowledge(Dictionary(uniqueKeysWithValues: ops.map { ($0.id, OpResult.applied(seq: .max)) }))
    }
}

/// Made-up revisions for a sample note, ending at its present text: mine, an agent's change to its last line, and, when
/// the note says it has one, a change of mine from another device that lost to it.
struct SampleRevisions: RevisionSource {
    let state: @Sendable (UUID) -> RecordState?
    let me: Actor

    @MainActor init(library: Library) {
        let store = library.store
        me = store.actor
        state = { try? store.record(RecordRef(.note, $0)) }
    }

    private func server(for note: UUID) throws -> ServerStore {
        let server = try ServerStore(), now = Date(), ref = RecordRef(.note, note)
        guard let state = state(note), let body = state.fields[Schema.body]?.string else { return server }
        func push(_ kind: Op.Kind, _ actor: Actor, daysAgo: Double) throws {
            let at = now.addingTimeInterval(-daysAgo * 86_400)
            let principal: Principal = switch actor {
            case .agent(let name, let session): .agent(AgentPolicy(name: name, permissions: Set(Permission.allCases), scope: .all), session: session)
            default: .device(name: actor == me ? me.description.replacingOccurrences(of: "user/", with: "") : "iphone", scope: .all)
            }
            _ = try server.push([Op(actor: actor, record: ref, kind: kind, clock: HLC(millis: UInt64(at.timeIntervalSince1970 * 1000), counter: 0, node: actor.description))],
                                as: principal, now: at)
        }
        var lines = body.components(separatedBy: "\n")
        let last = lines.lastIndex { !$0.isEmpty } ?? 0, agent = state.createdBy.isAgent ? state.createdBy : Actor.agent(agent: "Claude Code", session: "sample")
        let words = lines[last].split(separator: " ")
        lines[last] = (words.prefix(max(1, words.count / 2)) + ["for", "now."]).joined(separator: " ")
        let before = lines.joined(separator: "\n")
        try push(.create(["title": state.fields["title"] ?? "", "kind": "note"]), me, daysAgo: 6)
        try push(.noteEdit(baseRevision: 0, body: before, baseBody: ""), me, daysAgo: 5)
        let reviewed = (state.fields[Schema.unreviewed]?.int ?? 0) > 0
        try push(.noteEdit(baseRevision: 1, body: body, baseBody: before), reviewed ? agent : me, daysAgo: 0.1)
        if (state.fields[Schema.conflicts]?.int ?? 0) > 0 {
            lines[last] = "Leave this until next week."
            try push(.noteEdit(baseRevision: 1, body: lines.joined(separator: "\n"), baseBody: before), .user(device: "iphone"), daysAgo: 0.05)
        }
        return server
    }

    private var principal: Principal { .device(name: "sample", scope: .all) }
    func revisions(_ request: RevisionsRequest) async throws -> RevisionsResponse { try server(for: request.note).revisions(request, as: principal) }
    func revision(_ request: RevisionRequest) async throws -> RevisionResponse { try server(for: request.note).revision(request, as: principal) }
}
#endif
