import BureauClient
import BureauCore
import BureauEngine
import Foundation
import Synchronization
import Testing
@testable import BureauKit

/// What History says about each kind of change.
struct HistoryTextTests {
    let work = RecordRef(.area, .v7()), roadmap = RecordRef(.project, .v7()), review = RecordRef(.heading, .v7())
    let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    /// Monday 21 December 2026, noon.
    let now = ISO.date("2026-12-21T12:00:00Z")!

    var text: HistoryText {
        let titles = [work: "Work", roadmap: "Roadmap", review: "Review"]
        return HistoryText(me: .user(device: "mac"), now: now, calendar: calendar, locale: Locale(identifier: "en_US")) { titles[$0] }
    }

    func item(_ kind: HistoryEntry.Kind, _ changes: [HistoryChange], type: RecordType = .todo, id: UUID = .v7(), purged: Bool = false,
              actor: Actor = .user(device: "mac"), made: Date? = nil, received: Date? = nil) -> HistoryItem {
        text.item(HistoryEntry(id: .v7(), seq: 1, actor: actor, kind: kind, made: made ?? now, received: received ?? made ?? now, changes: changes),
                  of: RecordRef(type, id), purged: purged)
    }

    /// The lines for a set whose fields all took effect, from (old, new) values.
    func set(_ fields: [String: (Value, Value)], type: RecordType = .todo) -> [String] {
        item(.set, fields.map { HistoryChange(field: $0.key, from: $0.value.0, to: $0.value.1) }, type: type).lines.map(\.text)
    }

    @Test func fields() {
        #expect(set(["title": ("A", "B")]) == ["Renamed from “A” to “B”"])
        #expect(set(["state": ("open", "completed"), "completedAt": (nil, "2026-12-21T12:00:00Z"), "completedBy": (nil, "user/mac")]) == ["Completed"])
        #expect(set(["state": ("completed", "open"), "completedAt": ("2026-12-21T12:00:00Z", nil)]) == ["Reopened"])
        #expect(set(["state": ("open", "canceled")]) == ["Canceled"])
        #expect(set(["state": ("suggested", "open"), "sortKey": (nil, "V")]) == ["Added to my list"])
        #expect(set(["state": ("suggested", "dismissed")]) == ["Dismissed with Not Now"])
        #expect(set(["status": ("open", "completed")], type: .project) == ["Completed"])
        #expect(set(["deadline": (nil, "2026-12-24")]) == ["Deadline set to Thu, Dec 24"])
        #expect(set(["deadline": ("2026-12-24", "2027-01-09")]) == ["Deadline changed from Thu, Dec 24 to Jan 9, 2027"])
        #expect(set(["deadline": ("2026-12-24", nil)]) == ["Deadline removed"])
        #expect(set(["when": (nil, "2026-12-21")]) == ["Moved to Today"])
        #expect(set(["focus": (nil, true)]) == ["Added to Focus"] && set(["focus": (true, false)]) == ["Removed from Focus"])
        #expect(set(["when": (nil, "2026-12-21"), "evening": (nil, true)]) == ["Moved to This Evening"])
        #expect(set(["when": ("2026-12-21", "2026-12-23")]) == ["Scheduled for Wed, Dec 23"])
        #expect(set(["when": ("2026-12-21", "someday")]) == ["Moved to Someday"])
        #expect(set(["when": ("2026-12-21", nil)]) == ["Date cleared"])
        #expect(set(["notes": (nil, "n")]) == ["Added notes"] && set(["notes": ("n", "m")]) == ["Edited the notes"])
        #expect(set(["tags": (.array(["a"]), .array(["b", "c"]))]) == ["Added the tags b and c", "Removed the tag a"])
        #expect(set(["needsYou": (nil, true)]) == ["Flagged as Needs you"])
        #expect(set(["assignee": (nil, "Claude Code")]) == ["Assigned to Claude Code"])
        #expect(set(["repeat": (nil, RepeatRule.parse("every week")!.value)]) == ["Set to repeat: Every week"])
        #expect(set(["sortKey": ("A", "B")]) == ["Reordered"])
        #expect(set(["title": ("A", "B"), "sortKey": ("A", "B")]) == ["Renamed from “A” to “B”"])
        #expect(set(["somethingNew": ("A", "B")]) == ["Changed somethingNew"])
        #expect(set(["reminder": (nil, "2026-12-21T15:30:00Z")]).map(plain) == ["Reminder set for Today at 3:30 PM"])
    }

    /// An agent may write a checklist without ids; checking one off here writes them, derived from the to-do.
    @Test func checkingOffAnAgentsChecklist() {
        let id = UUID.v7(), plain = Value.array([.object(["title": "a"]), .object(["title": "b"])])
        var items = ChecklistItem.list(plain, of: id)
        items[1].done = true
        #expect(item(.set, [HistoryChange(field: "checklist", from: plain, to: ChecklistItem.value(items))], id: id).lines.map(\.text)
                == ["Checked off “b”"])
    }

    @Test func moves() {
        #expect(set(["area": (nil, .ref(work.id)), "when": (nil, "anytime"), "sortKey": ("A", "B")]) == ["Moved to Work"])
        #expect(set(["area": (.ref(work.id), nil), "project": (nil, .ref(roadmap.id)), "heading": (nil, .ref(review.id))]) == ["Moved to Roadmap › Review"])
        #expect(set(["area": (nil, .ref(.v7()))]) == ["Moved to another area"])
        #expect(set(["area": (.ref(work.id), nil)]) == ["Removed from Work"])
        #expect(set(["area": (.ref(work.id), nil), "project": (nil, nil)]) == ["Moved to the Inbox"], "the date stays, so it isn't written")
        #expect(set(["area": (.ref(work.id), nil), "project": (nil, nil), "when": (nil, "anytime")]) == ["Removed from Work"], "as older apps wrote Anytime")
        // From a heading to the top of the same project: the project was written too, but didn't change.
        #expect(item(.set, [HistoryChange(field: "area", to: nil, outcome: .unchanged),
                      HistoryChange(field: "project", to: .ref(roadmap.id), outcome: .unchanged),
                      HistoryChange(field: "heading", from: .ref(review.id), to: nil)]).lines.map(\.text) == ["Moved to Roadmap"])
        #expect(item(.set, ["area", "heading", "when"].map { HistoryChange(field: $0, to: nil, outcome: .unchanged) }
                     + [HistoryChange(field: "project", from: .ref(roadmap.id), to: nil)]).lines.map(\.text) == ["Moved to the Inbox"])
    }

    @Test func checklists() {
        let a = ChecklistItem(title: "Outline"), b = ChecklistItem(title: "Draft")
        var done = a
        done.done = true
        #expect(set(["checklist": (nil, ChecklistItem.value([a, b]))]) == ["Added a checklist: “Outline” and “Draft”"])
        #expect(set(["checklist": (ChecklistItem.value([a]), ChecklistItem.value([done, b]))])
            == ["Checked off “Outline”", "Added “Draft” to the checklist"])
        #expect(set(["checklist": (ChecklistItem.value([a, b]), ChecklistItem.value([a]))]) == ["Removed “Draft” from the checklist"])
        #expect(set(["checklist": (ChecklistItem.value([a]), nil)]) == ["Removed the checklist"])
    }

    @Test func createdDeletedAndPurged() {
        let made = ["title": "Buy milk", "state": "open", "area": .ref(work.id), "sortKey": "V", "deadline": "2026-12-24"] as Fields
        #expect(item(.create, made.map { HistoryChange(field: $0.key, from: .null, to: $0.value) }).lines.map(\.text)
            == ["Created “Buy milk” in Work", "Deadline set to Thu, Dec 24"])
        #expect(item(.create, [HistoryChange(field: "title", from: .null, to: "X"), HistoryChange(field: "state", from: .null, to: "suggested")],
                     actor: .agent(agent: "Muse", session: "s")).lines.map(\.text) == ["Suggested “X”"])
        #expect(item(.delete, [HistoryChange(field: Schema.deleted, from: false, to: true)]).lines.map(\.text) == ["Moved to the Trash"])
        #expect(item(.restore, [HistoryChange(field: Schema.deleted, from: true, to: false)]).lines.map(\.text) == ["Put back from the Trash"])
        #expect(item(.purge, [HistoryChange(field: Schema.purged, to: true)], purged: true).lines.map(\.text) == ["Deleted for good"])
        #expect(item(.set, [HistoryChange(field: "title", from: .null, to: .null), HistoryChange(field: "notes", from: .null, to: .null)],
                     purged: true).lines.map(\.text) == ["Changed its notes and title"])
        #expect(item(.create, [HistoryChange(field: "title", from: .null, to: .null)], purged: true).lines.map(\.text) == ["Created"])
    }

    @Test func whatDidntTakeEffectSaysSo() {
        let newer = HistoryAuthor(actor: .user(device: "phone"), made: now.addingTimeInterval(-86_400))
        let lost = HistoryChange(field: "title", to: "Old idea", outcome: .superseded, newer: newer)
        let all = item(.set, [lost], made: now.addingTimeInterval(-3 * 86_400), received: now)
        #expect(all.superseded)
        #expect(all.lines.map(\.text) == ["Renamed to “Old idea”"])
        #expect(plain(all.lines[0].note) == "Didn't take effect: a newer change from phone (Yesterday at 12:00 PM) was kept.")
        #expect(plain(all.synced) == "Synced Today at 12:00 PM" && plain(all.time) == "Dec 18, 2026 at 12:00 PM")

        // Only part of it lost: both parts show, each with what became of it.
        let part = item(.set, [lost, HistoryChange(field: "deadline", from: nil, to: "2026-12-24")])
        #expect(!part.superseded && part.synced == nil)
        #expect(part.lines.map(\.status) == [.applied, .superseded] && part.lines[0].note == nil)
        #expect(part.lines.map(\.text) == ["Deadline set to Thu, Dec 24", "Renamed to “Old idea”"])

        // Completed on two devices: nothing was lost.
        let again = item(.set, [HistoryChange(field: "state", to: "completed", outcome: .unchanged),
                          HistoryChange(field: "completedAt", to: "2026-12-21T12:00:00Z", outcome: .superseded, newer: newer)])
        #expect(again.lines.map(\.text) == ["Completed"] && again.lines[0].status == .unchanged && !again.superseded)
    }

    @Test func eachLostPartNamesWhatItLostTo() {
        func by(_ actor: Actor, _ hours: Double) -> HistoryAuthor { HistoryAuthor(actor: actor, made: now.addingTimeInterval(-hours * 3600)) }
        let two = item(.set, [HistoryChange(field: "deadline", to: "2026-12-24", outcome: .superseded, newer: by(.agent(agent: "Claude Code", session: "s"), 1)),
                              HistoryChange(field: "title", to: "X", outcome: .superseded, newer: by(.user(device: "mac"), 2))])
        #expect(two.lines.map(\.text) == ["Renamed to “X”", "Deadline set to Thu, Dec 24"])
        #expect(two.lines[0].note?.contains("from mac") == true && two.lines[1].note?.contains("from Claude Code") == true)
        // Today, while another device made it This Evening: the date is the same, but it lost.
        let today = item(.set, [HistoryChange(field: "evening", to: false, outcome: .superseded), HistoryChange(field: "when", to: "2026-12-21", outcome: .unchanged)])
        #expect(today.lines.map(\.text) == ["Moved to Today"] && today.superseded)
        // A lost move still says where to.
        let move = item(.set, [HistoryChange(field: "project", to: .ref(roadmap.id), outcome: .unchanged), HistoryChange(field: "area", to: nil, outcome: .unchanged),
                               HistoryChange(field: "heading", to: .ref(review.id), outcome: .superseded), HistoryChange(field: "sortKey", to: "V", outcome: .superseded)])
        #expect(move.lines.map(\.text) == ["Moved to Roadmap › Review"])
        let filed = item(.set, ["area", "project", "heading"].map { HistoryChange(field: $0, to: $0 == "area" ? .ref(work.id) : nil, outcome: .superseded) }
                         + [HistoryChange(field: "when", to: "anytime", outcome: .superseded)])
        #expect(filed.lines.map(\.text) == ["Moved to Work"])
        #expect(set(["area": (.ref(work.id), nil), "project": (.ref(roadmap.id), nil), "when": ("anytime", nil), "evening": (nil, false)]) == ["Moved to the Inbox"])
    }

    @Test func names() {
        #expect(item(.set, []).isThisDevice && item(.set, []).name == "mac")
        let agent = item(.set, [], actor: .agent(agent: "Claude Code", session: "s1"))
        #expect(!agent.isThisDevice && agent.name == "Claude Code")
        #expect(HistoryText.name(.system(job: "nightly")) == "Bureau")
    }

    /// en_US puts a narrow no-break space before AM and PM.
    func plain(_ s: String?) -> String { (s ?? "").replacingOccurrences(of: "\u{202F}", with: " ") }
}

/// Loading History: pages, what's waiting on this device, and what goes wrong.
@MainActor
struct HistoryModelTests {
    let server: ServerStore
    let library: Library
    let me = Principal.device(name: "mac", scope: .all)

    init() throws {
        server = try ServerStore()
        library = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac"))
    }

    func sync() throws {
        try library.store.acknowledge(server.push(library.store.pending(), as: me))
        try library.store.apply(server.pull(PullRequest(since: library.store.cursor()), as: me))
    }

    func model(_ id: UUID, pageSize: Int = 50) -> HistoryModel {
        HistoryModel(record: RecordRef(.todo, id), library: library, pageSize: pageSize) { [server, me] in
            // Through JSON, as from a real server.
            try JSONDecoder().decode(HistoryResponse.self, from: JSONEncoder().encode(server.history($0, as: me)))
        }
    }

    @Test func pagesAndUnsyncedChanges() async throws {
        let id = try #require(library.addTodo("one", at: .inbox))
        library.rename(RecordRef(.todo, id), "two")
        library.rename(RecordRef(.todo, id), "three")
        try sync()
        library.rename(RecordRef(.todo, id), "four")
        let m = model(id, pageSize: 2)
        #expect(m.phase == .loading && m.items.map(\.notSynced) == [true])
        await m.load()
        #expect(m.phase == .loaded && m.hasMore)
        #expect(m.items.map(\.notSynced) == [true, false, false])
        #expect(m.items[0].lines.map(\.text) == ["Renamed to “four”"])
        await m.loadMore()
        #expect(!m.hasMore && m.items.count == 4 && m.items.last?.lines.first?.text == "Created “one”")

        // On the server already, but the answer hasn't reached this device: shown once, as synced.
        _ = try server.push(library.store.pending(), as: me)
        await m.load()
        #expect(!m.hasMore && m.items.map(\.notSynced) == [false, false, false, false], "older pages stay")
        #expect( m.items[0].lines.map(\.text) == ["Renamed from “three” to “four”"])
    }

    @Test func offlineAndErrors() async throws {
        let id = try #require(library.addTodo("one", at: .inbox))
        let ref = RecordRef(.todo, id)
        let none = HistoryModel(record: ref, library: library, fetch: nil)
        await none.load()
        #expect(none.phase == .offline && none.items.count == 1)

        let error = Mutex<any Error>(URLError(.cannotConnectToHost))
        let m = HistoryModel(record: ref, library: library) { _ in throw error.withLock { $0 } }
        await m.load()
        #expect(m.phase == .offline && m.items.count == 1)
        error.withLock { $0 = SealedClient.Failure.server(status: 404, error: HistoryRequest.noRecord) }
        await m.load()
        #expect(m.phase == .loaded && m.items.map(\.notSynced) == [true], "made here, not on the server yet")
        error.withLock { $0 = SealedClient.Failure.server(status: 404, error: "not found") }
        await m.load()
        #expect(m.phase == .failed("The server needs an update before it can show History."))
        error.withLock { $0 = SealedClient.Failure.rateLimited(retryAfter: 3) }
        await m.load()
        if case .failed = m.phase {} else { Issue.record("not failed") }
    }
}
