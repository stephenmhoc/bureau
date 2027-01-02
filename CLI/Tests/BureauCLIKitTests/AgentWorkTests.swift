import BureauClient
import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
@testable import BureauAgent
@testable import BureauCLIKit
#if canImport(ImageIO)
import ImageIO
import UniformTypeIdentifiers
#endif

/// The owner and their agents working through Bureau: what each is told, what's added and what never is twice.
@MainActor
struct AgentWorkTests {
    let t: MCPTests

    init() throws { t = try MCPTests() }

    private func give(_ title: String, _ fields: Fields = [:], to agent: String = "scout") throws -> UUID {
        let id = UUID.v7()
        try t.mac.perform(.create(["title": .string(title), "state": "open", "when": "anytime", "assignee": .string(agent)].merging(fields) { $1 }), on: RecordRef(.todo, id))
        try t.syncMac()
        return id
    }

    /// Another agent, or this one in another conversation.
    private func other(_ name: String, session: String) throws -> AgentTools {
        AgentTools(try AgentLink(transport: LocalServer(t.store, AgentPolicy(name: name, permissions: Set(Permission.allCases), scope: .all), session: session), session: session))
    }

    @Test func aToDoIsStartedAskedAboutAnsweredAndHandedBack() async throws {
        let id = try give("Pick a hotel", ["notes": "In Rome, for three nights"])
        let first = try await t.call("catch_up")
        #expect(first["attention"] == "To-dos for you: 1 new. Do these first." && first["given_to_you"]?[0]?["status"] == "new")
        let short = try #require(first["given_to_you"]?[0]?["id"])
        #expect(try await t.call("start_todo", ["id": short, "progress": "Comparing\nthree"])["progress"] == "Comparing three")
        #expect(try await t.call("start_todo", ["id": short, "progress": .string(String(repeating: "x", count: 301))])["error"] != nil)
        #expect(try await t.call("ask", ["id": short, "question": "Near the station?"])["left_today"] == 4)
        let again = try await t.call("ask", ["id": short, "question": "By the station, or the centre?"])
        #expect(again["done"] == false && again["your_question"] == "Near the station?", "asked once, however it's put")
        #expect(try t.store.usage(of: "scout").needsYou == 1)
        let waiting = try await t.call("catch_up")
        #expect(waiting["given_to_you"] == nil && waiting["waiting_for_owner"]?[0]?["id"] == short && waiting["attention"]?.string?.hasPrefix("Nothing") == true)

        try t.syncMac()
        try t.mac.perform(.set(["reply": "The centre", "needsYou": false]), on: RecordRef(.todo, id))
        try t.syncMac()
        #expect(try await t.call("catch_up")["given_to_you"]?[0]?["owner_reply"] == "The centre")
        // By the next check-in, which is another conversation.
        #expect(try await other("scout", session: "s2").call("start_todo", ["id": short, "progress": "Back on it"])["owner_reply"] == "The centre")
        let on = try await t.call("start_todo", ["id": short, "progress": "Looking in the centre", "take_over": true])
        #expect(on["owner_reply"] == "The centre" && on["your_question"] == "Near the station?")
        let later = try await t.call("catch_up")
        #expect(later["given_to_you"]?[0]?["status"] == "started" && later["given_to_you"]?[0]?["owner_reply"] == "The centre", "another conversation can still read it")

        let done = try await t.call("finish_todo", ["id": short, "note": .object(["title": "Three hotels", "body": .string("For [this](bureau://show?id=\(short.string!)).")])])
        #expect(done["state"] == "completed")
        let note = try #require(done["result"]?["id"])
        #expect(try await t.call("read_note", ["id": note])["body"] == .string("For [this](\(RecordLink.url(id)))."), "a short id in a link is made whole")
        #expect(try await t.call("finish_todo", ["id": short, "note": .object(["title": "Three hotels", "body": "x"])])["message"] == "It was already done.")
        #expect(try t.store.usage(of: "scout").notes == 1)
    }

    @Test func whatAgentsFinishedComesFirstInTheLogbook() async throws {
        let id = try give("Pick a hotel"), mine = UUID.v7()
        try t.mac.perform(.create(["title": "Pay the rent", "state": "completed", "completedAt": .string(Date.now.ISO8601Format()), "completedBy": "user/mac"]), on: RecordRef(.todo, mine))
        try t.syncMac()
        _ = try await t.call("finish_todo", ["id": .string(ShortID.full(id))])
        let sections = try await t.call("list", ["list": "logbook"])["sections"]
        #expect(sections?[0]?["title"] == "Finished by Agents" && sections?[0]?["day"] == nil)
        let row = sections?[0]?["todos"]?[0]
        #expect(row?["title"] == "Pick a hotel" && row?["finished_by"] == "scout" && row?["completed"] == .string(t.link.library.today.description))
        #expect(sections?[1]?["todos"]?[0]?["title"] == "Pay the rent" && sections?[1]?["day"] != nil)
    }

    @Test func aToDoItAddsCanComeRoundAgain() async throws {
        let id = try #require(try await t.call("add_todo", ["title": "Water plants", "repeat": "every 2 weeks on mon"])["id"])
        let made = try #require(t.link.library.snapshot.todos.first)
        #expect(made.rule == RepeatRule.parse("every 2 weeks on mon") && made.when == t.link.library.today, "the first is today, as in the apps")
        #expect(try await t.call("list", ["list": "repeating"])["sections"]?[0]?["todos"]?[0]?["repeats"] == made.rule.map { .string($0.summary) })
        for bad in ["now and then", "every day at 9am", "every 5000 years"] {
            #expect(try await t.call("update_todo", ["id": id, "repeat": .string(bad)])["error"] != nil)
        }
        #expect(try await t.call("update_todo", ["id": id, "repeat": "daily", "when": "anytime"])["error"] != nil, "it needs a first day")
        #expect(try await t.call("update_todo", ["id": id, "repeat": ""])["repeats"] == nil)
        #expect(t.link.library.snapshot.todos.first?.isRepeating == false)

        // One of the owner's keeps the time they're reminded at.
        let mine = RecordRef(.todo, .v7())
        let nine = try #require(RepeatRule.parse("daily at 9am"))
        try t.mac.perform(.create(["title": "Stretch", "state": "open", "when": "2026-01-01", "repeat": nine.value]), on: mine)
        try t.syncMac()
        #expect(try await t.call("tidy", ["changes": .array([.object(["id": .ref(mine.id), "repeat": "every weekday"])])])["done"] == true)
        try t.syncMac()
        let rule = try #require(t.mac.record(mine)?.fields["repeat"].flatMap { RepeatRule($0) })
        #expect(rule.reminder != nil && rule.reminder == nine.reminder && rule.weekdays?.count == 5)
    }

    @Test func finishingOneThatRepeatsLeavesTheNext() async throws {
        let daily = try #require(RepeatRule.parse("every day")).value
        let id = try give("Check the mail", ["when": .string(t.link.library.today.adding(days: -1).description), "repeat": daily])
        let words: Fields = ["id": .ref(id), "note": .object(["title": "Mail", "body": "Nothing new"])]
        #expect(try await t.call("finish_todo", words)["error"] != nil, "whose day it is isn't known")
        #expect(try t.store.usage(of: "scout").notes == 0)

        try t.mac.perform(.create(["timeZone": "Asia/Tokyo"]), on: Schema.settings)
        try t.syncMac()
        _ = try await t.link.identify()
        let done = try await t.call("finish_todo", words)
        #expect(done["state"] == "completed" && done["next"]?["when"] == .string(t.link.library.today.adding(days: 1, calendar: t.link.library.calendar).description))
        let next = try #require(done["next"]?["id"])
        #expect(try await t.call("finish_todo", ["id": next])["error"] != nil, "or it would never be done")
        #expect(try await t.call("catch_up")["given_to_you"] == nil)
        #expect(try await t.call("read_todo", ["id": next])["given_to"] == "scout")

        // Undoing the session reopens it, and takes the next one back.
        try t.syncMac()
        try t.mac.perform(.undoSession("s1"), on: .session("s1", of: "scout"))
        try t.syncMac()
        #expect(try t.store.allRecords().filter { $0.ref.type == .todo && !$0.deleted }.map(\.ref.id) == [id])
        #expect(try t.mac.record(RecordRef(.todo, id))?.fields["state"] == "open")
    }

    @Test func aCheckInWithNothingNewCostsAlmostNothing() async throws {
        for i in 0..<8 { try t.mac.perform(.create(["title": .string("Mine \(i)"), "state": "open", "when": "2026-01-01"]), on: RecordRef(.todo, .v7())) }
        try t.syncMac()
        let now = try #require(try await t.call("catch_up")["next_since"])
        let later = try await t.call("catch_up", ["since": now])
        #expect(later["today"] == nil && later["new_in_today"] == nil && later["today_count"] == 8 && later["changed"] == nil)
        #expect(MCPServer.json(later).utf8.count < 700)
        // Changed on a device that was offline, before the last check-in.
        let late = RecordRef(.todo, .v7()), op = Op(actor: .user(device: "phone"), record: late, kind: .create(["title": "New one", "state": "open", "when": "2026-01-01", "assignee": "scout"]),
                                                  clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000) - 7_200_000, counter: 0, node: "phone"))
        _ = try t.store.push([op], as: .device(name: "phone", scope: .all))
        let new = try await t.call("catch_up", ["since": now])
        #expect(new["new_in_today"]?[0]?["title"] == "New one" && new["new_in_today"]?[1] == nil)
        #expect(MCPServer.json(new).hasPrefix(#"{"attention":"To-dos for you: 1 new"#), "read first")
    }

    @Test func catchingUpStaysShortInALargeLibrary() async throws {
        t.server.rules = "Be brief."
        let areas = (0..<6).map { _ in UUID.v7() }
        for (i, a) in areas.enumerated() { try t.mac.perform(.create(["title": .string("Area \(i)")]), on: RecordRef(.area, a)) }
        for i in 0..<400 {
            var f: Fields = ["title": .string("Something to be done about matter number \(i)"), "state": "open", "area": .ref(areas[i % 6]), "tags": .array(["home"])]
            f["when"] = i < 60 ? "2026-01-01" : "anytime"
            if i % 16 == 0 { f["assignee"] = "scout"; f["notes"] = .string(String(repeating: "Words about it. ", count: 60)) }
            try t.mac.perform(.create(f), on: RecordRef(.todo, .v7()))
        }
        try t.syncMac()
        let start = ContinuousClock.now
        let c = try await t.call("catch_up"), took = ContinuousClock.now - start, size = MCPServer.json(c).utf8.count
        print("catch_up of 400 to-dos: \(size) bytes, \(took)")
        #expect(size < 16_000)
        #expect(c["owner_rules"] == "Be brief." && c["more_given_to_you"] == 15 && c["more_today"] == 40)
        guard case .array(let tools)? = try await t.rpc("tools/list")["result"]?["tools"] else { return }
        print("tools/list: \(MCPServer.json(.array(tools)).utf8.count) bytes for \(tools.count)")
        #expect(tools.allSatisfy { ($0["description"]?.string?.utf8.count ?? 0) < 2048 })
        let words = try #require(try await t.rpc("server/discover")["result"]?["instructions"]?.string)
        print("instructions: \(words.utf8.count) bytes")
        #expect(words.utf8.count < 2048 && words.contains("Be brief."))
    }

    @Test func twoAgentsDontDoOrAddTheSameThing() async throws {
        let duet = try other("duet", session: "d"), again = try other("scout", session: "s2")
        #expect(try await t.call("add_todo", ["title": "Call the bank"])["done"] == true)
        for agent in [duet, again] {
            let r = try await agent.call("add_todo", ["title": "call the bank "])
            #expect(r["duplicate"] == true && r["message"]?.string?.contains("already") == true)
        }
        #expect(try t.store.allRecords().count { $0.ref.type == .todo } == 1)

        let id = try give("For one", to: "duet")
        #expect(try await t.call("start_todo", ["id": .ref(id), "progress": "On it"])["error"] != nil)
        let mine = try await t.call("add_todo", ["title": "Made here"])["id"]!
        try t.syncMac()
        let made = try #require(t.mac.records().first { $0.fields["title"] == "Made here" })
        try t.mac.perform(.set(["assignee": "duet"]), on: made.ref)
        try t.syncMac()
        #expect(try await t.call("start_todo", ["id": mine, "progress": "On it"])["error"]?.string?.contains("gave that to-do to duet") == true)

        // The same agent, in two conversations.
        let both = try give("Once only")
        #expect(try await t.call("start_todo", ["id": .ref(both), "progress": "On it"])["message"] == nil)
        #expect(try await t.call("start_todo", ["id": .ref(both), "progress": "Halfway"])["message"] == nil)
        let second = try await again.call("start_todo", ["id": .ref(both), "progress": "Me too"])
        #expect(second["done"] == false && second["progress"] == "Halfway", "and the first one's line stays")
        #expect(try await again.call("start_todo", ["id": .ref(both), "progress": "Me too", "take_over": true])["progress"] == "Me too")
        // At the same moment.
        let host = AgentTools(t.link)
        async let x = host.call("add_todo", ["title": "Both at once"]), y = host.call("add_todo", ["title": "Both at once!"]), z = host.call("add_todo", ["title": "both at once"])
        #expect(try await [x, y, z].count { $0["duplicate"] == true } == 1)

        #expect(try await t.call("add_project", ["title": "Trip"])["done"] == true)
        await #expect(throws: ToolFailure.self) { try await duet.call("add_project", ["title": "trip"]) }
    }

    @Test func whatItMayNotReadIsntSaidToBeEmpty() async throws {
        t.server.policy.permissions = may("read.todos", "read.notes")
        #expect(try await t.call("list", ["list": "Journal"])["error"]?.string?.contains("doesn't let this agent read the journal") == true)
        #expect(try await t.call("find", ["query": "x", "type": "journal"])["error"] != nil)
        #expect(try await t.call("list", ["list": "inbox"])["error"] == nil)
        let taught = try await t.call("skill", ["name": "bureau"])["skill"]?.string ?? ""
        #expect(taught.contains("## Habits") && !taught.contains("--agent"), "nothing on a command it can't run")
        let onAMac = AgentTools(t.link, tool: "/opt/bureau")
        #expect(try await onAMac.call("skill", ["name": "bureau"])["skill"]?.string?.contains("/opt/bureau catch-up --agent scout") == true)
    }

    /// Checked in last night: what was planned for today is new this morning, though nobody touched it.
    @Test func whatCameIntoTodayOvernightIsNew() async throws {
        let today = t.link.library.today
        try t.mac.perform(.create(["title": "Planned", "state": "open", "when": .string(today.description)]), on: RecordRef(.todo, .v7()))
        try t.mac.perform(.create(["title": "Old", "state": "open", "when": .string(today.adding(days: -3).description)]), on: RecordRef(.todo, .v7()))
        try t.syncMac()
        let mark = try #require(try await t.call("catch_up")["next_since"]?.string?.split(separator: "#").last)
        let later = try await t.call("catch_up", ["since": .string("\(today.adding(days: -1))T21:00:00Z#\(mark)")])
        #expect(later["new_in_today"]?[0]?["title"] == "Planned" && later["new_in_today"]?[1] == nil)
    }

    // MARK: Projects

    private let brief: Fields = [
        "title": "Move house", "notes": "By spring.", "deadline": "2027-03-01",
        "todos": .array((0..<30).map { i in .object(["title": .string("Step \(i)"), "heading": .string(["Before", "On the day", "After"][i / 10]), "checklist": .array(["a", "b"])]) }),
        "documents": .array([.object(["title": "The brief", "body": "All of it."])]),
    ]

    @Test func aProjectIsAddedWholeInOrderAndOnce() async throws {
        let area = UUID.v7()
        try t.mac.perform(.create(["title": "Home"]), on: RecordRef(.area, area))
        try t.syncMac()
        t.server.policy.limits = AgentLimits(suggestions: 100, needsYou: 1)
        let args = brief.merging(["area": "Home"]) { $1 }
        t.server.requests = []
        let made = try await t.call("add_project", args)
        #expect(made["done"] == true && made["added"] == .object(["projects": 1, "headings": 3, "todos": 30, "notes": 1]))
        #expect(t.server.requests.count { $0 == "push" } == 2)
        try t.syncMac()
        let mac = Library(store: t.mac), s = mac.snapshot
        let project = try #require(s.projects.first { $0.title == "Move house" })
        #expect(project.area == area && s.notes.contains { $0.project == project.id })
        let sections = mac.list(.project(project.id)).sections
        #expect(sections.compactMap(\.title) == ["Before", "On the day", "After"])
        #expect(sections.flatMap(\.todos).map(\.title) == (0..<30).map { "Step \($0)" })

        // Sent again, by a client that didn't get the answer.
        let again = try await t.call("add_project", args)
        #expect(again["done"] == true && again["there_already"] == 32 && again["added"] == .object([:]) && again["id"] == made["id"])
        #expect(try t.store.usage(of: "scout").suggestions == 34, "headings too")
        #expect(try await t.call("start_todo", ["id": again["todos"]![0]!, "progress": "On it"])["done"] == true)
        // More of it, some there already.
        let more = try await t.call("add_todos", ["list": "Move house", "todos": .array([.object(["title": "Step 3", "heading": "before"]), .object(["title": "New", "heading": "Later"])])])
        #expect(more["there_already"] == 1 && more["added"] == .object(["headings": 1, "todos": 1]))
    }

    @Test func aProjectThatDoesntFitAddsNothing() async throws {
        t.server.policy.limits = AgentLimits(suggestions: 20, needsYou: 1)
        let r = try await t.call("add_project", brief)["error"]?.string
        #expect(r?.contains("needs 34") == true && r?.contains("20 more today") == true)
        #expect(try await t.call("add_project", brief.merging(["todos": .array([.object(["title": "ok"]), .object(["title": "x", "when": "whenever"])])]) { $1 })["error"]?.string?.hasPrefix("To-do 2: ") == true)
        #expect(t.server.pushes == 0)
    }

    @Test func idsKeepTheirOrderWithinAMillisecond() {
        var ids = OrderedIDs(now: Date(timeIntervalSince1970: 1_800_000_000))
        let all = (0..<5000).map { _ in ids.next().uuidString }
        #expect(all == all.sorted() && Set(all).count == all.count && all.allSatisfy { Array($0)[14] == "7" })
    }

    // MARK: Tidying

    @Test func tidiesTheOwnersToDosAllOrNone() async throws {
        let area = UUID.v7(), a = UUID.v7(), b = UUID.v7(), reminded = UUID.v7()
        try t.mac.perform(.create(["title": "Home"]), on: RecordRef(.area, area))
        try t.mac.perform(.create(["title": "A", "state": "open"]), on: RecordRef(.todo, a))
        try t.mac.perform(.create(["title": "B", "state": "open", "area": .ref(area)]), on: RecordRef(.todo, b))
        try t.mac.perform(.create(["title": "C", "state": "open", "when": "2027-01-05", "reminder": "2027-01-05T09:00:00Z"]), on: RecordRef(.todo, reminded))
        try t.syncMac()
        func tidy(_ changes: Fields...) async throws -> Value { try await t.call("tidy", ["changes": .array(changes.map(Value.object))]) }
        #expect(try await tidy(["id": .ref(a), "list": "home"], ["id": .ref(b), "list": "nowhere"])["error"]?.string?.hasPrefix("Change 2: ") == true)
        #expect(try await tidy(["id": .ref(reminded), "when": "2027-01-06"])["error"]?.string?.contains("reminder") == true)
        #expect(t.server.pushes == 0)
        #expect(try await tidy(["id": .ref(a), "list": "home", "tags": .array(["errand"])], ["id": .ref(b), "list": "inbox", "deadline": "2027-02-01"])["changed"] == 2)
        try t.syncMac()
        let s = Library(store: t.mac).snapshot
        #expect(s.todo(a)?.area == area && s.todo(a)?.inInbox == false && s.todo(a)?.tags == ["errand"])
        #expect(s.todo(b)?.inInbox == true && s.todo(b)?.deadline?.description == "2027-02-01")
        t.server.policy.permissions.subtract(may("update.todos.yours", "update.todos.others"))
        try await t.link.identify()
        #expect(try await tidy(["id": .ref(a), "tags": .array(["x"])])["error"]?.string?.contains("doesn't let this agent") == true)
    }

    @Test func setsAndClearsTheFocusOfTheDay() async throws {
        let a = UUID.v7(), b = UUID.v7(), today = t.link.library.today
        try t.mac.perform(.create(["title": "Yesterday's", "state": "open", "when": .string(today.description), "focus": true]), on: RecordRef(.todo, a))
        try t.mac.perform(.create(["title": "Today's", "state": "open"]), on: RecordRef(.todo, b))
        try t.syncMac()
        func tidy(_ changes: Fields...) async throws -> Value { try await t.call("tidy", ["changes": .array(changes.map(Value.object))]) }
        #expect(try await tidy(["id": .ref(b), "focus": true])["error"]?.string?.contains("when: today") == true, "it'd be nowhere to be seen")
        #expect(try await tidy(["id": .ref(a), "focus": false], ["id": .ref(b), "focus": true, "when": "today"])["changed"] == 2)
        let rows = try await t.call("today")
        #expect(rows["sections"]?[0]?["title"] == "Focus" && rows["sections"]?[0]?["todos"]?[0]?["title"] == "Today's"
            && rows["sections"]?[0]?["todos"]?[0]?["focus"] == true && rows["sections"]?[1]?["todos"]?[0]?["focus"] == nil, "\(rows)")
        #expect(try await t.call("update_todo", ["id": .ref(a), "focus": true])["focus"] == true)
        // Put off, it leaves.
        #expect(try await tidy(["id": .ref(a), "when": "tomorrow"])["changed"] == 1)
        try t.syncMac()
        #expect(Library(store: t.mac).snapshot.todos.filter(\.focus).map(\.id) == [b])
        // One that's as it should be already is no reason to refuse the rest.
        #expect(try await tidy(["id": .ref(b), "focus": true], ["id": .ref(a), "tags": .array(["x"])])["done"] == true)
        #expect(try await t.call("update_todo", ["id": .ref(b), "focus": true])["focus"] == true)
        func offers(_ tool: String) async throws -> Bool {
            let input = try #require(try await AgentTools(t.link).tools().first { $0.name == tool }).input
            return String(decoding: try JSONEncoder().encode(input), as: UTF8.self).contains("\"focus\":")
        }
        for tool in ["tidy", "update_todo"] { #expect(try await offers(tool)) }
        t.server.policy.permissions.subtract(may("update.todos.yours", "update.todos.others"))
        try await t.link.identify()
        for tool in ["tidy", "update_todo"] { #expect(try await !offers(tool)) }
        #expect(try await t.call("update_todo", ["id": .ref(b), "focus": false])["error"] != nil)
    }

    @Test func aListThatLeavesSomeOutSaysSo() async throws {
        func says(_ tool: String) async throws -> String { try #require(try await AgentTools(t.link).tools().first { $0.name == tool }).description }
        #expect(try await !says("list").contains("more than this shows"))
        t.server.policy.permissions = may("read.todos.own", "read.notes", "ask")
        try await t.link.identify()
        #expect(try await says("list").contains("todos: your own"))
        // Notifying the owner is enough to flag one, and to nothing else.
        #expect(try await AgentTools(t.link).offers("flag_for_me"))
        #expect(try await !AgentTools(t.link).offers("add_todo"))
        #expect(try await t.call("flag_for_me", ["title": "The boiler is leaking"])["done"] == true)
    }

    @Test func changesAnyToDoOnlyWhenItMay() async throws {
        let id = UUID.v7()
        try t.mac.perform(.create(["title": "Wash the car", "state": "open"]), on: RecordRef(.todo, id))
        try t.syncMac()
        t.server.policy.permissions.subtract(may("update.todos.yours", "update.todos.others", "complete.todos.yours", "complete.todos.others", "delete.todos.yours", "delete.todos.others", "delete.notes.yours", "delete.notes.others"))
        try await t.link.identify()
        #expect(try await t.call("update_todo", ["id": .ref(id), "title": "Wash and wax the car"])["error"]?.string?.contains("doesn't let this agent update the owner's to-dos") == true)
        t.server.policy.permissions.insert(.update(.todos, .yours))
        try await t.link.identify()
        #expect(try await t.call("update_todo", ["id": .ref(id), "title": "Wash and wax the car", "checklist": .array([.object(["title": "Wax"])])])["error"] == nil)
        #expect(try await t.call("finish_todo", ["id": .ref(id)])["error"] != nil, "still mine to do")
        try t.syncMac()
        let now = Library(store: t.mac).snapshot.todo(id)
        #expect(now?.title == "Wash and wax the car" && now?.checklist.map(\.title) == ["Wax"] && now?.isOpen == true)
    }

    @Test func finishesAndDeletesAnyOnlyWhenItMay() async throws {
        let done = UUID.v7(), gone = UUID.v7(), note = UUID.v7(), entry = UUID.v7()
        for id in [done, gone] { try t.mac.perform(.create(["title": .string(id == done ? "Wash" : "Wax"), "state": "open"]), on: RecordRef(.todo, id)) }
        for (id, kind) in [(note, "note"), (entry, "journal")] { try t.mac.perform(.create(["kind": .string(kind), "title": "Old", "body": "x"]), on: RecordRef(.note, id)) }
        try t.syncMac()
        #expect(try await t.call("finish_todo", ["id": .ref(done), "note": .object(["title": "How", "body": "With soap"])])["state"] == "completed")
        #expect(try await t.call("delete_todo", ["id": .ref(gone)])["done"] == true)
        #expect(try await t.call("delete_note", ["id": .ref(note)])["done"] == true)
        #expect(try await t.call("delete_note", ["id": .ref(entry)])["error"] != nil, "the journal stays the owner's")
        try t.syncMac()
        let s = Library(store: t.mac).snapshot
        #expect(s.todo(done)?.state == .completed && s.todo(gone) == nil && s.note(note) == nil && s.note(entry) != nil)
        t.server.policy.permissions.subtract(may("complete.todos.yours", "complete.todos.others", "delete.todos.yours", "delete.todos.others", "delete.notes.yours", "delete.notes.others"))
        try await t.link.identify()
        #expect(try await t.call("delete_todo", ["id": .ref(done)])["error"]?.string?.contains("doesn't let this agent delete the owner's") == true)
        t.server.policy.permissions.remove(.delete(.todos, .own))
        try await t.link.identify()
        #expect(try await t.tools().contains("delete_todo") == false)
    }

    // MARK: Reading

    @Test func searchShowsTheLineThatMatched() async throws {
        let project = UUID.v7()
        try t.mac.perform(.create(["title": "Garden"]), on: RecordRef(.project, project))
        try t.mac.perform(.create(["kind": "note", "title": "Plan", "body": "First\nThe greenhouse needs glass\nLast", "project": .ref(project)]), on: RecordRef(.note, .v7()))
        try t.mac.perform(.create(["title": "Buy glass", "state": "open", "notes": "Measure\nGreenhouse panes, 4 mm"]), on: RecordRef(.todo, .v7()))
        try t.syncMac()
        let found = try await t.call("find", ["query": "greenh"])
        #expect(found["notes"]?[0]?["match"] == "The greenhouse needs glass" && found["todos"]?[0]?["match"] == "Greenhouse panes, 4 mm")
        let filed = try await t.call("find", ["query": "greenh", "list": "garden", "type": "notes"])
        #expect(filed["todos"] == nil && filed["notes"]?[0] != nil)
        #expect(try await t.call("find", ["query": "greenh", "list": "garden"])["todos"] == .array([]))
    }

    @Test func aLongNoteComesInParts() async throws {
        let body = String(repeating: "é", count: 90_000)
        let note = UUID.v7()
        try t.mac.perform(.create(["kind": "note", "title": "Long", "body": .string(body)]), on: RecordRef(.note, note))
        try t.syncMac()
        var read = "", from: Int64? = 1
        while let at = from {
            let part = try await t.call("read_note", ["id": .ref(note), "from": .int(at)])
            read += part["body"]?.string ?? ""
            from = part["next_from"]?.int
        }
        #expect(read == body)
    }

    /// What it may see now was never sent, and what it may no longer see has to go.
    @Test func whatItSeesFollowsItsPermissions() async throws {
        try t.mac.perform(.create(["title": "Secret", "state": "open"]), on: RecordRef(.todo, .v7()))
        try t.mac.perform(.create(["kind": "note", "title": "Paper", "body": "x"]), on: RecordRef(.note, .v7()))
        try t.syncMac()
        t.server.policy.permissions = may("read.notes")
        t.link.identityLife = .zero
        func seen() async throws -> [Int] { _ = try await t.call("catch_up"); return [t.link.library.snapshot.todos.count, t.link.library.snapshot.notes.count] }
        #expect(try await seen() == [0, 1])
        t.server.policy.permissions = may("read.todos")
        #expect(try await seen() == [1, 0])
        t.server.policy.permissions = may("read.notes", "read.todos")
        #expect(try await seen() == [1, 1])
    }

    @Test func aNewKeyIsPickedUpWhileRunning() async throws {
        _ = try await t.call("today")
        t.server.isRevoked = true
        let new = LocalServer(t.store, t.server.policy, session: "s1")
        t.link.renew = { new }
        #expect(try await t.call("add_todo", ["title": "After"])["done"] == true)
    }

    #if canImport(ImageIO)
    @Test func imagesComeSmallEnoughToLookAt() async throws {
        func png(_ width: Int, _ height: Int) throws -> Data {
            let c = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
            let out = NSMutableData(), to = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(to, try #require(c.makeImage()), nil)
            #expect(CGImageDestinationFinalize(to))
            return out as Data
        }
        let small = try #require(ImageForModel.make(try png(4000, 1000), mime: "image/png", width: 4000, height: 1000))
        let source = try #require(CGImageSourceCreateWithData(small.data as CFData, nil)), p = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?)
        #expect(small.mime == "image/jpeg" && p[kCGImagePropertyPixelWidth] as? Int == 2000 && small.data.count <= ImageForModel.maxBytes)
        #expect(ImageForModel.make(Data("nope".utf8), mime: "image/png", width: 1, height: 1) == nil)
    }
    #endif

    @Test func anImageIsDecryptedAndGivenBesideTheText() async throws {
        // A whole PNG of one opaque pixel.
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4//8/AAX+Av4N70a4AAAAAElFTkSuQmCC"))
        let sealed = try Blob.seal(png), id = UUID.v7(), note = UUID.v7()
        try t.mac.perform(.create(["kind": "note", "title": "Pic", "body": .string("![x](\(AttachmentLink.url(id)))")]), on: RecordRef(.note, note))
        try t.mac.perform(.create(["owner": .string("note/\(note.uuidString.lowercased())"), "blob": .string(sealed.id), "key": .string(sealed.key), "mime": "image/png", "size": .int(Int64(png.count)), "width": 1, "height": 1]), on: RecordRef(.attachment, id))
        try t.syncMac()
        #expect(try await t.call("view_images", ["id": .ref(note)])["error"]?.string?.contains("hasn't sent it yet") == true)
        t.server.files[id] = sealed.ciphertext
        let r = try #require(try await t.rpc("tools/call", ["name": "view_images", "arguments": .object(["id": .ref(note)])])["result"])
        #expect(r["structuredContent"] == nil && r["content"]?[1]?["type"] == "image" && r["content"]?[1]?["data"]?.string.flatMap { Data(base64Encoded: $0) } == png)
    }

    // MARK: Commands

    @Test func aProjectIsReadFromMarkdown() async throws {
        let f = try ToDoText.read("# Trip\nTo Rome.\n\n## Before\n- [ ] Book\n  when: 2027-01-04\n  tags: errand, home\n  By phone.\n  - Ask price\n## There\n* Eat\n")
        #expect(f["title"] == "Trip" && f["notes"] == "To Rome." && f["todos"]?[1] == .object(["title": "Eat", "heading": "There"]))
        #expect(f["todos"]?[0] == .object(["title": "Book", "heading": "Before", "when": "2027-01-04", "tags": .array(["errand", "home"]), "notes": "By phone.", "checklist": .array(["Ask price"])]))
        #expect(try await t.call("add_project", f)["done"] == true)
        let dated = try ToDoText.read("# Trip\ndue: 2027-03-01\nOne.\n\nTwo.\n- Book\n  First.\n\n  Second.\n")
        #expect(dated["deadline"] == "2027-03-01" && dated["notes"] == "One.\n\nTwo." && dated["todos"]?[0]?["notes"] == "First.\n\nSecond.")
        for bad in ["* [x] done", "# A\n# B", "  - x", "- a\nloose words", "- [x] done"] { #expect(throws: CLIError.self) { try ToDoText.read(bad) } }
        #expect(Outline.text(.object(["a": .array([.object(["id": "1", "title": "T", "by": "x"])]), "b": "one\ntwo"])) == "a:\n- 1 | T | by: x\nb:\n  one\n  two")
    }

    #if os(macOS)
    @Test func skillsAreKeptUpToDateButNeverOverYourChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = SkillFiles(folder: folder, tool: "/opt/bureau", agent: "codex"), core = AgentSkill.all[0], file = files.file(core.id)
        #expect(try files.install(core) == .missing && files.state(core) == .current && files.hasCore)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("/opt/bureau catch-up --agent codex") && !text.contains(AgentSkill.tool) && text.hasPrefix("---\nname: bureau\n"))
        // As an older version wrote it.
        var older = core
        older.text = core.text.replacing("Bureau holds", with: "Bureau has")
        #expect(try files.install(older) == .outdated)
        SkillFiles(folder: folder, tool: "/elsewhere/bureau", agent: "codex").refresh()
        #expect(files.state(core) == .outdated, "another copy of the CLI leaves it")
        files.refresh()
        #expect(files.state(core) == .current && files.state(AgentSkill.all[1]) == .missing)
        try Data(text.replacing("Start with", with: "Begin with").utf8).write(to: file)
        #expect(files.state(core) == .edited)
        #expect(try files.install(core) == .edited && files.remove(core.id) == .edited)
        try Data("mine".utf8).write(to: file)
        #expect(try files.install(core) == .foreign && String(contentsOf: file, encoding: .utf8) == "mine")
    }

    @Test func onlyOurOwnEntryInClaudeCodeIsReplaced() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let code = ClaudeCode(environment: ["HOME": home.path, "PATH": ""])
        #expect(code.current() == .none)
        for (json, entry) in [(#"{"command":"/x/bureau","args":["mcp"]}"#, ClaudeCode.Entry.ours(agent: nil)), (#"{"command":"bureau","args":["mcp","--agent","a"]}"#, .ours(agent: "a")),
                              (#"{"command":"npx","args":["bureau"]}"#, .other), (#"{"type":"http","url":"https://example.com"}"#, .other)] {
            try Data(#"{"mcpServers":{"bureau":\#(json)}}"#.utf8).write(to: home.appending(path: ".claude.json"))
            #expect(code.current() == entry)
        }
        #expect(ClaudeCode.quoted(["a b", "it's", "ok"]) == #"'a b' 'it'\''s' ok"#)
    }
    #endif
}
