import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// Which reminders get scheduled, and snoozing.
@MainActor
struct ReminderPlanTests {
    let library: Library
    let calendar: Calendar
    let today = Day(year: 2026, month: 12, day: 21)
    let noon: Date

    init() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        calendar = cal
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        library.calendar = cal
        let noon = today.date(calendar: cal).addingTimeInterval(12 * 3600)
        self.noon = noon
        library.now = { noon }
    }

    func at(_ hours: Double, day: Day? = nil) -> Date {
        (day ?? today).date(calendar: calendar).addingTimeInterval(hours * 3600)
    }

    func remind(_ id: UUID, _ date: Date) {
        library.set(RecordRef(.todo, id), ["reminder": .string(ISO.string(date))])
    }

    @Test func onlyOpenToDosWithAFutureReminder() throws {
        let later = try #require(library.addTodo("later", at: .today(evening: false)))
        let past = try #require(library.addTodo("past", at: .today(evening: false)))
        let done = try #require(library.addTodo("done", at: .today(evening: false)))
        let deleted = try #require(library.addTodo("deleted", at: .today(evening: false)))
        library.addTodo("no reminder", at: .today(evening: false))
        remind(later, at(18))
        remind(past, at(9))
        remind(done, at(15))
        remind(deleted, at(16))
        library.complete(done)
        library.delete(RecordRef(.todo, deleted))

        let plan = library.reminderPlan()
        #expect(plan.items.map(\.id) == [later])
        #expect(plan.items.first?.date == at(18))
        #expect(plan.items.first?.title == "later")
        #expect(plan.nextOmitted == nil)
    }

    @Test func reopeningAndChangingTheTimeFollow() throws {
        let id = try #require(library.addTodo("call", at: .today(evening: false)))
        remind(id, at(18))
        library.complete(id)
        #expect(library.reminderPlan().isEmpty)
        library.reopen(id)
        #expect(library.reminderPlan().items.map(\.date) == [at(18)])
        remind(id, at(19))
        #expect(library.reminderPlan().items.map(\.date) == [at(19)])
        library.set(RecordRef(.todo, id), ["reminder": nil])
        #expect(library.reminderPlan().isEmpty)
    }

    @Test func soonestFirstUpToTheLimit() throws {
        var ids: [UUID] = []
        for i in 0..<70 {
            let id = try #require(library.addTodo("t\(i)", at: .anytime))
            // Out of order, an hour apart from 1pm.
            remind(id, at(13 + Double((i * 37) % 70)))
            ids.append(id)
        }
        let plan = library.reminderPlan()
        #expect(plan.items.count == ReminderPlan.systemLimit)
        #expect(plan.items.map(\.date) == plan.items.map(\.date).sorted())
        #expect(plan.items.first?.date == at(13))
        #expect(plan.items.last?.date == at(13 + 63))
        #expect(plan.nextOmitted == at(13 + 64))

        let small = library.reminderPlan(limit: 3)
        #expect(small.items.map(\.date) == [at(13), at(14), at(15)])
    }

    @Test func showsTheProjectOrArea() throws {
        let area = try #require(library.addArea("Home"))
        let project = try #require(library.addProject("Garden", area: area))
        let inProject = try #require(library.addTodo("water", at: .project(project)))
        let inArea = try #require(library.addTodo("bins", at: .area(area)))
        let loose = try #require(library.addTodo("  ", at: .inbox))
        remind(inProject, at(13)); remind(inArea, at(14)); remind(loose, at(15))
        let items = library.reminderPlan().items
        #expect(items.map(\.list) == ["Garden", "Home", nil])
        #expect(items.map(\.title) == ["water", "bins", "New To-Do"])
    }

    @Test func finishedProjectsDoNotRemind() throws {
        let project = try #require(library.addProject("Trip", area: nil))
        let id = try #require(library.addTodo("pack", at: .project(project)))
        remind(id, at(13))
        #expect(library.reminderPlan().items.count == 1)
        library.set(RecordRef(.project, project), ["status": "canceled"])
        #expect(library.reminderPlan().isEmpty)
    }

    @Test func changesFromSyncArePlanned() async throws {
        // A reminder set, moved and then completed on the phone reaches the Mac's plan through sync.
        let server = try ServerStore()
        let mac = try SyncDevice("mac", server: server), phone = try SyncDevice("phone", server: server)
        let synced = Library(store: mac.store)
        synced.calendar = calendar
        synced.now = { [noon] in noon }
        func sync() async { await phone.engine.syncNow(); await mac.engine.syncNow(); synced.reload() }

        let todo = RecordRef(.todo, .v7())
        try phone.store.perform(.create(["title": "from the phone", "state": "open", "reminder": .string(ISO.string(at(20)))]), on: todo)
        await sync()
        #expect(synced.reminderPlan().items.map(\.date) == [at(20)])
        try phone.store.perform(.set(["reminder": .string(ISO.string(at(21)))]), on: todo)
        await sync()
        #expect(synced.reminderPlan().items.map(\.date) == [at(21)])
        try phone.store.perform(.set(["state": "completed"]), on: todo)
        await sync()
        #expect(synced.reminderPlan().isEmpty)
    }

    @Test func aRepeatingToDosNextCopyCarriesItsReminder() throws {
        let id = try #require(library.addTodo("stand-up", at: .today(evening: false)))
        let rule = RepeatRule(mode: .schedule, interval: 1, unit: .day, reminder: TimeOfDay(hour: 9, minute: 30))
        library.set(RecordRef(.todo, id), ["repeat": rule.value, "reminder": .string(ISO.string(at(9.5)))])
        #expect(library.reminderPlan().isEmpty, "today's has passed")
        library.complete(id)
        let plan = library.reminderPlan()
        let tomorrow = today.adding(days: 1, calendar: calendar)
        #expect(plan.items.map(\.date) == [at(9.5, day: tomorrow)])
        #expect(plan.items.first?.id != id)
    }

    // MARK: Snoozing

    @Test func snoozeFifteenMinutes() throws {
        let id = try #require(library.addTodo("call", at: .today(evening: false)))
        remind(id, at(11.5))
        library.snoozeReminder(id, .fifteenMinutes)
        let t = try #require(library.snapshot.todo(id))
        #expect(t.reminder == noon.addingTimeInterval(15 * 60))
        #expect(t.when == today)
        #expect(library.reminderPlan().items.map(\.id) == [id])
    }

    @Test func snoozeTomorrowKeepsTheTimeAndMovesTheDay() throws {
        let id = try #require(library.addTodo("call", at: .today(evening: true)))
        remind(id, at(11.5))
        library.snoozeReminder(id, .tomorrow)
        let t = try #require(library.snapshot.todo(id))
        let tomorrow = today.adding(days: 1, calendar: calendar)
        #expect(t.reminder == at(11.5, day: tomorrow))
        #expect(t.when == tomorrow)
        #expect(!library.list(.today).allTodos.contains { $0.id == id })
    }

    @Test func snoozeTomorrowCountsFromToday() {
        // A reminder from two days ago, delivered late, comes back tomorrow at its time.
        let old = at(8, day: today.adding(days: -2, calendar: calendar))
        let date = ReminderPlan.snoozed(.tomorrow, reminder: old, now: noon, calendar: calendar)
        #expect(date == at(8, day: today.adding(days: 1, calendar: calendar)))
    }

    @Test func snoozeAnHour() throws {
        let id = try #require(library.addTodo("call", at: .today(evening: false)))
        library.snoozeReminder(id, .hour)
        #expect(library.snapshot.todo(id)?.reminder == at(13))
    }

    @Test func snoozeTonightMovesToThisEvening() throws {
        let id = try #require(library.addTodo("call", at: .inbox))
        library.snoozeReminder(id, .tonight)
        let t = try #require(library.snapshot.todo(id))
        #expect(t.reminder == at(19))
        #expect(t.when == today && t.evening)
    }

    @Test func snoozeTonightLateInTheEveningIsAnHourAway() {
        #expect(ReminderPlan.snoozed(.tonight, reminder: nil, now: at(18.5), calendar: calendar) == at(19.5))
        #expect(ReminderPlan.snoozed(.tonight, reminder: nil, now: at(22), calendar: calendar) == at(23))
    }

    @Test func snoozingADoneToDoDoesNothing() throws {
        let id = try #require(library.addTodo("call", at: .today(evening: false)))
        remind(id, at(11.5))
        library.complete(id)
        library.snoozeReminder(id, .fifteenMinutes)
        #expect(library.snapshot.todo(id)?.reminder == at(11.5))
    }
}
