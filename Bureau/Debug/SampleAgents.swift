#if DEBUG
import BureauClient
import BureauCore
import BureauEngine
import BureauKit
import Foundation

/// Agents at work in the sample library, with `-BureauSampleData YES -BureauSampleAgents <mode>`: `work` as it usually is, or
/// in Settings `off` (no address for agents on the web), `old` (a server that can't make agents), `limited` (this device has only
/// some lists), `waiting` (a key made and not used), `none`.
@MainActor
enum SampleAgents {
    enum Mode: String { case work, off, old, limited, waiting, none }

    static let mode: Mode? = UserDefaults.standard.bool(forKey: "BureauSampleData") ? UserDefaults.standard.string(forKey: "BureauSampleAgents").flatMap(Mode.init) : nil

    static func list(_ real: DeviceListResponse) -> DeviceListResponse? {
        guard let mode else { return nil }
        var list = real
        if let i = list.agents.firstIndex(where: { $0.name == "nightly" }) { list.agents[i].permissions = [.readTodos, .readNotes, .readJournal, .writeJournal, .flagNeedsYou] }
        func add(_ kind: AgentKind, used: Date?) {
            list.agents.append(AgentInfo(name: kind.rawValue, scope: .all, permissions: Array(AgentAccess.help.permissions(journal: false)), paused: false, createdAt: .now,
                                         lastUsed: used, keys: 1, expiresAt: nil, limits: AgentAccess.limits, today: nil, kind: kind.rawValue, remote: true))
        }
        switch mode {
        case .work: add(.muse, used: Date.now.addingTimeInterval(-7200))
        case .waiting: add(.claudeDuet, used: nil)
        case .off: list.agentAddress = nil
        case .old: list.agentFeatures = nil
        case .none: list.agents = []
        case .limited: break
        }
        return list
    }

    private static var isFilled = false

    static func fill(_ library: Library) {
        guard mode != nil, !isFilled else { return }
        isFilled = true
        if let list = list(SampleData.devices) { AgentRoster.shared.learn(list) }
        let today = Value.string(library.today.description), s = library.snapshot
        let website = s.projects.first { $0.title == "Website Refresh" }?.id, offsite = s.projects.first { $0.title == "Offsite Planning" }?.id
        func iso(_ ago: TimeInterval) -> Value { .string(Date.now.addingTimeInterval(-ago).ISO8601Format()) }
        let venues = UUID.v7(), me = Actor.user(device: "sample")
        func agent(_ name: String, _ session: String) -> Actor { .agent(agent: name, session: session) }
        var records: [RecordState] = []
        func add(_ type: RecordType, id: UUID = .v7(), _ fields: Fields, by: Actor, last: Actor? = nil) {
            records.append(RecordState(ref: RecordRef(type, id), fields: fields, clocks: [:], deleted: false, createdBy: by, updatedBy: last ?? by, seq: Int64(1000 + records.count)))
        }
        func given(_ title: String, to name: String, _ more: Fields, last: Actor? = nil) {
            add(.todo, ["title": .string(title), "state": "open", "assignee": .string(name), "when": today, "sortKey": "V"].merging(more) { $1 }, by: me, last: last)
        }
        let code = agent("claude-code", "a2"), earlier = agent("claude-code", "a1")
        given("Compare three venues for the offsite", to: "claude-code", ["question": "Is one night enough, or should I price two? Two of the three are cheaper for two nights.", "needsYou": true, "todayKey": "0A"], last: code)
        given("Move the old posts to the new site", to: "claude-code", ["progress": "Two of three checked. Waiting on the last export.", "todayKey": "0B"], last: code)
        given("Find a quieter dishwasher", to: "muse", ["todayKey": "0C"])
        given("Book flights for March", to: "claude-duet", ["question": "Morning or evening?", "reply": "Morning, if it’s direct.", "todayKey": "0D"])
        given("Shortlist venues with parking", to: "claude-code", ["state": "completed", "completedAt": iso(60), "completedBy": .string(code.description), "result": .ref(venues)], last: code)
        add(.note, id: venues, ["kind": "note", "title": "Venue comparison", "body": "| Venue | Nights | Parking |\n|---|---|---|\n| The Mill | 1 | 40 |\n| Harbour House | 2 | 25 |\n| Old School | 2 | 12 |\n"], by: code)
        // Straight into my lists, with no place of their own in them.
        for title in ["Fix the broken links on Pricing", "Compress the header images"] {
            add(.todo, ["title": .string(title), "state": "open"].merging(website.map { ["project": .ref($0)] } ?? [:]) { $1 }, by: code)
        }
        add(.todo, ["title": "Ask Priya about the API limits", "state": "open"], by: agent("muse", "m1"))
        add(.todo, ["title": "Confirm the caterer", "state": "open", "when": today].merging(offsite.map { ["project": .ref($0)] } ?? [:]) { $1 }, by: earlier)
        for (name, id, ago, more) in [("claude-code", "a2", 5400, [:]), ("claude-code", "a1", 100_000, [:]),
                                      ("claude-code", "a0", 200_000, ["undoneAt": iso(190_000), "undone": 6, "skipped": .array([.string("\(RecordRef(.note, venues)) changed since")])])] as [(String, String, Double, Fields)] {
            add(.session, id: RecordRef.session(id, of: name).id, ["agent": .string(name), "session": .string(id), "startedAt": iso(ago)].merging(more) { $1 }, by: agent(name, id))
        }
        do { try library.store.apply(PullResponse(records: records, cursor: Int64(2000), more: false)) } catch { assertionFailure("\(error)") }
        library.reload()
    }
}
#endif
