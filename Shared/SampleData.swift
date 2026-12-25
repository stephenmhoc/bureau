#if DEBUG
import BureauClient
import BureauCore
import BureauEngine
import BureauKit
import Foundation

/// An in-memory library full of believable to-dos, for running the UI before it's connected:
/// `open Bureau.app --args -BureauSampleData YES`. Nothing here is real or synced.
enum SampleData {
    static func library() -> Library? {
        guard let store = try? ReplicaStore(actor: .user(device: "sample"), node: "sample") else { return nil }
        let library = Library(store: store)
        fill(library)
        markSynced(library)
        return library
    }

    static func fill(_ lib: Library) {
        let cal = lib.calendar
        let today = lib.today
        func day(_ n: Int) -> Day { today.adding(days: n, calendar: cal) }
        func iso(_ d: Date) -> Value { .string(ISO8601DateFormatter().string(from: d)) }
        func at(_ n: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            cal.date(bySettingHour: hour, minute: minute, second: 0, of: day(n).date(calendar: cal))!
        }

        guard let work = lib.addArea("Work"), let personal = lib.addArea("Personal"),
              let roadmap = lib.addProject("Q1 Roadmap", area: work),
              let website = lib.addProject("Website Refresh", area: work),
              let blog = lib.addProject("Blog", area: personal),
              let kitchen = lib.addProject("Kitchen Renovation", area: personal),
              let planning = lib.addHeading("Planning", project: roadmap),
              let review = lib.addHeading("Review", project: roadmap) else { return }
        lib.set(RecordRef(.project, kitchen), ["when": "someday"])
        lib.set(RecordRef(.project, roadmap), ["notes": "Goals, owners and dates for the first quarter. Review with the team before the offsite."])

        // Inbox
        lib.addTodo("Look into standing desk options", at: .inbox)
        lib.addTodo("Book a dentist appointment", at: .inbox, fields: ["tags": .array(["health"])])
        lib.addTodo("Reply to the landlord about the lease", at: .inbox, fields: ["notes": "Ask about renewing for another year."])

        // Today
        lib.addTodo("Roadmap review, bring the Q1 draft", at: .project(roadmap, heading: review),
                    fields: ["when": .string(today.description), "reminder": iso(at(0, 10, 30))])
        lib.addTodo("Renew passport", at: .area(personal),
                    fields: ["when": .string(today.description), "deadline": .string(today.description), "tags": .array(["errand"])])
        lib.addTodo("Finish the post about switching tools", at: .project(blog),
                    fields: ["when": .string(today.description), "notes": "Lead with the week I ran both apps. Keep it under 900 words.",
                             "checklist": .array([
                                 .object(["id": .ref(.v7()), "title": "Outline", "done": true]),
                                 .object(["id": .ref(.v7()), "title": "Screenshots", "done": false]),
                                 .object(["id": .ref(.v7()), "title": "Read it aloud", "done": false]),
                             ])])
        lib.addTodo("Clean up offsite notes", at: .area(work), fields: ["when": .string(today.description), "evening": true])
        lib.addTodo("Call Mom about the holidays", at: .area(personal), fields: ["when": .string(today.description), "evening": true])

        // Upcoming
        lib.addTodo("Pay the electricity bill", at: .area(personal),
                    fields: ["when": .string(day(1).description), "deadline": .string(day(4).description),
                             "repeat": RepeatRule.parse("every month")?.value ?? nil])
        lib.addTodo("Team lunch", at: .area(work), fields: ["when": .string(day(2).description), "reminder": iso(at(2, 12, 30))])
        lib.addTodo("Water the plants", at: .area(personal),
                    fields: ["when": .string(day(4).description), "repeat": RepeatRule.parse("every week")?.value ?? nil])
        lib.addTodo("Send the quarterly numbers", at: .project(roadmap, heading: planning),
                    fields: ["when": .string(day(6).description), "deadline": .string(day(9).description)])
        lib.addTodo("Renew the domain", at: .project(website), fields: ["when": .string(day(20).description)])
        lib.addTodo("Plan the spring trip", at: .area(personal), fields: ["when": .string(day(45).description), "tags": .array(["travel"])])

        // Anytime
        lib.addTodo("Draft goals for the quarter", at: .project(roadmap, heading: planning))
        lib.addTodo("Collect feedback from the team", at: .project(roadmap, heading: planning), fields: ["tags": .array(["people"])])
        lib.addTodo("Prepare the review slides", at: .project(roadmap, heading: review), fields: ["deadline": .string(day(3).description)])
        lib.addTodo("Book a room for the review", at: .project(roadmap))
        lib.addTodo("Audit page speed", at: .project(website))
        lib.addTodo("Update the footer links", at: .project(website))
        lib.addTodo("Expense report for December", at: .area(work), fields: ["deadline": .string(day(-1).description)])
        lib.addTodo("Sort the photo library", at: .area(personal))
        lib.addTodo("Ideas for the next post", at: .project(blog), fields: ["notes": "Offline-first sync; keyboard shortcuts."])

        // Someday
        lib.addTodo("Learn to play the piano", at: .someday)
        lib.addTodo("Get three quotes", at: .project(kitchen))

        // Logbook
        for (title, daysAgo, place) in [("Send the invoice", 0, TodoPlacement.area(work)),
                                        ("Fix the leaking tap", 1, .area(personal)),
                                        ("Write the weekly update", 1, .project(roadmap)),
                                        ("Publish the welcome post", 3, .project(blog))] {
            if let id = lib.addTodo(title, at: place) {
                lib.set(RecordRef(.todo, id), ["state": "completed", "completedAt": iso(at(-daysAgo, 9 + daysAgo))])
            }
        }

        // The Trash, newest deletion first.
        for title in ["Cancel the gym trial", "Old packing list", "Call the plumber back"] {
            if let id = lib.addTodo(title, at: .inbox) { lib.delete(RecordRef(.todo, id)) }
        }

        // A finished project, for the Logbook, and scheduled ones, for Upcoming.
        if let cards = lib.addProject("Holiday Cards", area: personal) {
            lib.addTodo("Order the cards", at: .project(cards))
            lib.completeProject(cards)
        }
        if let offsite = lib.addProject("Offsite Planning", area: work) {
            lib.set(RecordRef(.project, offsite), ["when": .string(day(3).description)])
        }
        if let garden = lib.addProject("Spring Garden", area: personal) {
            lib.set(RecordRef(.project, garden), ["when": .string(day(40).description)])
        }

        // Notes
        lib.addNote("Offsite", body: "Two days, twelve people, one goal: agree what we **won't** do this quarter.\n\n## Before we go\n\n- [x] Book the venue\n- [x] Ask about lunch\n- [ ] Send the agenda\n- [ ] Print the roadmap\n\n## Questions\n\n1. Who owns the website refresh?\n2. Do we need a *second* review?\n\n> Start with what worries people. The plan is easier after that.\n\nVenue details are on [their site](https://example.com/venue).\n", in: NotePlace(area: work))
        let books = lib.addNote("Reading list", body: "- The Design of Everyday Things\n- A Pattern Language\n  - chapters on light and windows first\n- Working in Public\n", in: NotePlace(area: personal))
        lib.addNote("Bread", body: "500 g flour, 350 g water, 10 g salt, a spoon of starter.\n\nFold every half hour, `4` times. Leave it overnight. The good books are on \(books.map { RecordLink.markdown("my list", $0) } ?? "my list").\n", in: NotePlace(area: personal))
        for (title, tags) in [("Offsite", ["work", "travel"]), ("Reading list", ["home"]), ("Bread", ["home"])] {
            if let id = lib.snapshot.notes.first(where: { $0.title == title })?.id { lib.setTags(id, tags) }
        }
        let post = lib.addNote("Why I switched tools", body: "Every tool I loved was an island. My to-dos lived in one app, my notes in another, my posts in a third. None of them came with me to my work laptop, and my agents couldn't reach any of them.\n\n| App | Work Mac | Agents |\n|---|---|---|\n| To-dos | No | URL scheme only |\n| Notes | No | This Mac only |\n\nSo I'm building one place for all three, with a sync server of my own.\n", in: NotePlace(project: blog))
        if let post {
            lib.setPinned([post], true)
            if let todo = lib.snapshot.todos.first(where: { $0.title.hasPrefix("Finish the post") }) { lib.link(todo.ref, to: RecordRef(.note, post)) }
        }

        // From agents, as a pull from the server would bring them.
        let agents: [(String, Fields)] = [
            ("Nightly", ["title": "Rotate the staging API token", "state": "open", "needsYou": true,
                         "when": .string(today.description), "deadline": .string(day(2).description), "project": .ref(blog), "todayKey": "A"]),
            ("Muse", ["title": "Prep the offsite agenda before 1pm", "state": "suggested", "when": .string(today.description),
                      "reminder": iso(at(0, 6, 55))]),
            ("Claude Code", ["title": "Merge PR #412 once CI passes", "state": "suggested", "when": .string(today.description),
                             "project": .ref(website)]),
        ]
        let states = agents.enumerated().map { i, a in
            var f = a.1
            f["sortKey"] = "U"
            return RecordState(ref: RecordRef(.todo, .v7()), fields: f, clocks: [:], deleted: false,
                               createdBy: .agent(agent: a.0, session: "sample-\(i)"), updatedBy: .agent(agent: a.0, session: "sample-\(i)"),
                               seq: Int64(i + 1))
        }
        let written: [(String, Fields)] = [
            ("Claude Code", ["kind": "note", "title": "Page speed: what I tried", "unreviewed": 1, "conflicts": 1, "project": .ref(website),
                             "body": "The home page went from 2.8 s to 1.1 s.\n\n- Images are now sized for the screen\n- The font loads after the text\n\nThe footer script is still slow. It needs a decision from you.\n"]),
            ("Nightly", ["kind": "journal", "title": "Sunday night",
                         "body": "A quiet weekend, a busy Monday ahead. Two threads.\n\n## Your Monday is front-loaded\n\nRoadmap at 10:30, offsite at 1. Muse suggested an agenda; it's waiting in From agents. Priya hasn't said whether IT allows your sync server.\n\n## Still following\n\nThe staging token, which expires this week.\n"]),
        ]
        let pulled = states + written.enumerated().map { i, w in
            RecordState(ref: RecordRef(.note, .v7()), fields: w.1, clocks: [:], deleted: false, createdBy: .agent(agent: w.0, session: "sample-n\(i)"),
                        updatedBy: .agent(agent: w.0, session: "sample-n\(i)"), seq: Int64(states.count + i + 1))
        }
        // As the server writes it (`noteMissedNightly`).
        let missed = RecordState(ref: RecordRef(.note, .v7(now: at(-2, 7))), fields: ["kind": "journal", "title": "Nightly didn't write an entry", "readAt": iso(at(-2, 9)),
                                                                                    "body": "There was no entry by 7:00. It may not have run, or it couldn't reach Bureau.\n\nThe note you left for it may not have been read."],
                                 clocks: [:], deleted: false, createdBy: .system(job: "nightly-check"), updatedBy: .system(job: "nightly-check"), seq: Int64(pulled.count + 1))
        try? lib.store.apply(PullResponse(records: pulled + [missed], cursor: Int64(pulled.count + 1), more: false))
        lib.reload()
    }

    /// For Settings › Devices.
    static let devices: DeviceListResponse = {
        let now = Date(), day = LocalDay.of(now, in: .current), me = UUID()
        return DeviceListResponse(
            devices: [DeviceInfo(id: me, name: "macbook", platform: .mac, scope: .all, createdAt: now, lastSeen: now),
                      DeviceInfo(id: UUID(), name: "iphone", platform: .iphone, scope: .all, createdAt: now, lastSeen: now.addingTimeInterval(-3600))],
            agents: [AgentInfo(name: "claude-code", scope: .all, permissions: Array(AgentAccess.work.permissions(journal: false)), paused: false, createdAt: now, lastUsed: now.addingTimeInterval(-900), keys: 1, expiresAt: nil,
                               limits: .standard, today: AgentUsage(day: day, suggestions: 7, blockedNeedsYou: 2, notes: 20, blockedNotes: 3), kind: "claude-code"),
                     AgentInfo(name: "nightly", scope: .all, permissions: [], paused: false, createdAt: now, lastUsed: now.addingTimeInterval(-50_000), keys: 1, expiresAt: nil,
                               limits: AgentLimits(suggestions: 0, needsYou: 3), today: AgentUsage(day: day))],
            pending: [], you: me, agentAddress: "https://your-server.your-tailnet.ts.net/mcp", agentFeatures: 1)
    }()
}
#endif
