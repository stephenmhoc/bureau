#if DEBUG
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
        try? lib.store.apply(PullResponse(records: states, cursor: Int64(states.count), more: false))
        lib.reload()
    }
}
#endif
