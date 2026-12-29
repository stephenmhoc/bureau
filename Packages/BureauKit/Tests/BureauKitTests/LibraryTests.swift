import BureauCore
import BureauEngine
import Foundation
import Observation
import Testing
@testable import BureauKit

@MainActor
struct LibraryTests {
    let library: Library
    let calendar: Calendar
    let today = Day(year: 2026, month: 12, day: 21)   // a Monday

    init() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        cal.firstWeekday = 2
        calendar = cal
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        library.calendar = cal
        let noon = today.date(calendar: cal).addingTimeInterval(12 * 3600)
        library.now = { noon }
    }

    func titles(_ id: ListID) -> [String] { library.list(id).allTodos.map(\.title) }

    @Test func inboxTodayEvening() throws {
        library.addArea("Personal")
        library.addTodo("loose", at: .inbox)
        library.addTodo("today", at: .today(evening: false))
        library.addTodo("tonight", at: .today(evening: true))
        library.addTodo("next week", at: .day(today.adding(days: 7, calendar: calendar)))
        #expect(titles(.inbox) == ["loose"])
        #expect(titles(.today) == ["today", "tonight"])
        #expect(library.list(.today).sections.map(\.kind) == [.plain, .evening])
        #expect(titles(.upcoming) == ["next week"])
        #expect(!titles(.anytime).contains("loose"))
        #expect(titles(.anytime).contains("today"))
        #expect(library.badge(.inbox) == 1)
        #expect(library.badge(.today) == 2)
    }

    @Test func deadlineTodayShowsInToday() throws {
        let p = try #require(library.addProject("P", area: nil))
        let id = try #require(library.addTodo("due", at: .project(p)))
        library.setDeadline(id, today)
        #expect(titles(.today) == ["due"])
    }

    /// There was a Someday list once, and an older app still writes it.
    @Test func whatWasForSomedayHasNoDate() throws {
        let p = try #require(library.addProject("One day", area: nil))
        library.addTodo("inside", at: .project(p))
        library.set(RecordRef(.project, p), ["when": "someday"])
        library.addTodo("loose", at: .inbox, fields: ["when": "someday"])
        #expect(titles(.anytime) == ["inside"] && titles(.inbox) == ["loose"])
        #expect(library.projectGroups().first?.active.map(\.id) == [p])
    }

    @Test func aProjectForLaterHidesItsTodos() throws {
        let p = try #require(library.addProject("Later project", area: nil))
        library.addTodo("inside", at: .project(p))
        #expect(titles(.anytime) == ["inside"])
        library.set(RecordRef(.project, p), ["when": .string(today.adding(days: 9, calendar: calendar).description)])
        #expect(titles(.anytime).isEmpty)
    }

    @Test func completedStaysUntilListIsLeft() throws {
        let session = ListSession(library: library)
        let id = try #require(library.addTodo("a", at: .today(evening: false)))
        library.complete(id)
        #expect(session.content.allTodos.map(\.title) == ["a"])
        #expect(titles(.today).isEmpty, "without a session, done to-dos aren't kept")
        session.list = .inbox
        session.list = .today
        #expect(session.content.allTodos.isEmpty)
        #expect(titles(.logbook) == ["a"])
        library.reopen(id)
        #expect(titles(.today) == ["a"])
    }

    @Test func addAfterAndReorder() throws {
        let p = try #require(library.addProject("P", area: nil))
        let a = try #require(library.addTodo("a", at: .project(p)))
        let c = try #require(library.addTodo("c", at: .project(p)))
        library.addTodo("b", at: .project(p), after: a)
        #expect(titles(.project(p)) == ["a", "b", "c"])
        library.reorder([c], after: nil, before: a, today: false)
        #expect(titles(.project(p)) == ["c", "a", "b"])
    }

    @Test func todayHasItsOwnOrder() throws {
        let p = try #require(library.addProject("P", area: nil))
        let a = try #require(library.addTodo("a", at: .project(p)))
        let b = try #require(library.addTodo("b", at: .project(p)))
        library.setWhen([a, b], .day(today))
        #expect(titles(.today) == ["a", "b"])
        library.reorder([b], after: nil, before: a, today: true)
        #expect(titles(.today) == ["b", "a"])
        #expect(titles(.project(p)) == ["a", "b"], "reordering Today leaves the project's order alone")
    }

    @Test func headingsSplitAProject() throws {
        let p = try #require(library.addProject("P", area: nil))
        let h = try #require(library.addHeading("Later", project: p))
        library.addTodo("top", at: .project(p))
        library.addTodo("under", at: .project(p, heading: h))
        let sections = library.list(.project(p)).sections
        #expect(sections.map(\.title) == [nil, "Later"])
        #expect(sections.map { $0.todos.map(\.title) } == [["top"], ["under"]])
        // A to-do under a heading still counts as in the project.
        #expect(library.progress(of: p).total == 2)
    }

    @Test func moveReplacesTheList() throws {
        let area = try #require(library.addArea("Work"))
        let p = try #require(library.addProject("P", area: area))
        let id = try #require(library.addTodo("x", at: .inbox))
        library.move([id], to: .project(p))
        #expect(titles(.inbox).isEmpty)
        #expect(titles(.project(p)) == ["x"])
        library.move([id], to: .area(area))
        #expect(titles(.project(p)).isEmpty)
        #expect(titles(.area(area)) == ["x"])
        library.move([id], to: .today(evening: false))
        #expect(titles(.area(area)) == ["x"], "a date keeps the list")
        #expect(titles(.today) == ["x"])
    }

    @Test func undoRevertsAChange() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        let id = try #require(library.addTodo("x", at: .inbox, undo: undo))
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        library.complete(id, undo: undo)
        undo.endUndoGrouping()
        #expect(library.snapshot.todo(id)?.state == .completed)
        undo.undo()
        #expect(library.snapshot.todo(id)?.state == .open)
        undo.undo()
        #expect(library.snapshot.todo(id) == nil)
        undo.redo()
        #expect(library.snapshot.todo(id) != nil)
    }

    @Test func checklistAndTagsRoundTrip() throws {
        let id = try #require(library.addTodo("x", at: .inbox))
        library.setChecklist(id, [ChecklistItem(title: "one"), ChecklistItem(title: "two", done: true)])
        library.setTags(id, ["errand", "home"])
        let t = try #require(library.snapshot.todo(id))
        #expect(t.checklist.map(\.title) == ["one", "two"])
        #expect(t.checklist.map(\.done) == [false, true])
        #expect(t.tags == ["errand", "home"])
        #expect(library.allTags == ["errand", "home"])
    }

    @Test func upcomingHasSevenDaysThenMonths() throws {
        library.addTodo("tomorrow", at: .day(today.adding(days: 1, calendar: calendar)))
        library.addTodo("february", at: .day(Day(year: 2027, month: 2, day: 3)))
        let sections = library.list(.upcoming).sections
        #expect(sections.count == 8)
        #expect(sections[0].todos.map(\.title) == ["tomorrow"])
        #expect(sections[7].title == "February 2027")
    }

    @Test func suggestionsWaitInTheTray() throws {
        let ref = RecordRef(.todo, .v7())
        try library.store.perform(.create(["title": "from an agent", "state": "suggested", "when": .string(today.description)]), on: ref)
        library.reload()
        #expect(library.list(.today).suggested.map(\.title) == ["from an agent"])
        #expect(titles(.today).isEmpty)
        library.accept(ref.id)
        #expect(titles(.today) == ["from an agent"])
        #expect(library.list(.today).suggested.isEmpty)
    }

    @Test func repeatingTodoMakesTheNextOne() throws {
        let rule = try #require(RepeatRule.parse("every monday"))
        let id = try #require(library.addTodo("weekly", at: .today(evening: false), fields: ["repeat": rule.value]))
        library.complete(id)
        let next = library.snapshot.todos.filter { $0.title == "weekly" && $0.isOpen }
        #expect(next.count == 1)
        #expect(next.first?.when == today.adding(days: 7, calendar: calendar))
    }
}

extension LibraryTests {
    @Test func searchUsesTheIndex() throws {
        let a = try #require(library.addTodo("Roadmap review", at: .inbox))
        library.addTodo("Groceries", at: .inbox, fields: ["notes": "milk, eggs"])
        #expect(library.search("ro rev").map(\.title) == ["Roadmap review"])
        #expect(library.search("milk").map(\.title) == ["Groceries"])
        library.complete(a)
        library.addTodo("Review the roadmap again", at: .inbox)
        #expect(library.search("roadmap").map(\.title) == ["Review the roadmap again", "Roadmap review"])
    }
}

final class Told: @unchecked Sendable { var isTold = false }

/// The time zone in Settings: this device's until one is chosen here or arrives.
@MainActor @Test func theHomeTimeZoneShowsAsItChanges() throws {
    let library = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac"))
    #expect(library.chosenTimeZone == nil && library.homeTimeZone == library.calendar.timeZone)
    #expect(library.setHomeTimeZone(TimeZone(identifier: "Asia/Tokyo")!))
    #expect(library.chosenTimeZone?.identifier == "Asia/Tokyo")
    let ops = try library.store.pending()
    try library.store.acknowledge(Dictionary(uniqueKeysWithValues: ops.map { ($0.id, .applied(seq: 8)) }))
    try library.store.apply(PullResponse(records: [RecordState(ref: Schema.settings, fields: ["timeZone": "Europe/Paris"], clocks: [:], deleted: false,
                                                               createdBy: .user(device: "phone"), updatedBy: .user(device: "phone"), seq: 9)], cursor: 9, more: false))
    let told = Told()
    withObservationTracking { _ = library.homeTimeZone } onChange: { told.isTold = true }
    library.reload()
    #expect(library.homeTimeZone.identifier == "Europe/Paris" && told.isTold)
}

/// The note I leave Nightly.
@MainActor @Suite struct NightlyNotes {
    /// Settings are for devices with the whole library: another's would only be refused.
    @Test func aDeviceWithPartOfTheLibraryMakesNoSettings() throws {
        for scope in [Scope.all, Scope(areas: [.v7()], journal: true)] {
            let store = try ReplicaStore(actor: .user(device: "work"), node: "work")
            try store.apply(PullResponse(records: [], hidden: [], cursor: 1, more: false, scope: scope))
            let library = Library(store: store)
            library.leaveNightlyNote("look at this")
            #expect(library.nightlyNote?.body == "look at this")
            #expect(try (store.record(Schema.settings) != nil) == scope.everything)
        }
    }

    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))

    @Test func thereIsOneANightAndItCanBeTakenBack() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York")), evening = try Date("2026-12-22T03:00:00Z", strategy: .iso8601)
        library.setHomeTimeZone(zone)
        library.now = { evening }
        library.leaveNightlyNote("first")
        library.leaveNightlyNote("second")
        let note = try #require(library.nightlyNote)
        #expect(note.body == "second" && note.id == Nightly.noteID("2026-12-22") && library.snapshot.notes.count == 1)
        library.now = { evening.addingTimeInterval(8 * 3600) }
        #expect(library.nightlyNote?.id == note.id, "six in the morning")
        library.leaveNightlyNote(" ")
        #expect(library.nightlyNote == nil)
        library.leaveNightlyNote("third")
        #expect(library.nightlyNote?.body == "third" && library.nightlyNote?.id == note.id)
        library.now = { evening.addingTimeInterval(10 * 3600) }
        #expect(library.nightlyNote == nil, "eight in the morning: that night is over")
        library.leaveNightlyNote("next")
        #expect(library.snapshot.notes.count == 2)
        // One made some other way, as an older app might.
        library.now = { evening.addingTimeInterval(40 * 3600) }
        try library.store.perform(.create(["kind": "nightly_note", "body": "other"]), on: RecordRef(.note, .v7(now: evening.addingTimeInterval(39 * 3600))))
        library.reload()
        #expect(library.nightlyNote?.body == "other")
        #expect(library.homeTimeZone == zone)
        library.setHomeTimeZone(.gmt)
        #expect(library.homeTimeZone == .gmt)
    }
}
