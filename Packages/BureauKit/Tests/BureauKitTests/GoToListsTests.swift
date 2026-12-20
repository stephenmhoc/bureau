import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// The lists Things keeps under View › Go To rather than in the sidebar: Deadlines, Repeating and All Projects.
extension LibraryTests {
    // MARK: Deadlines

    @Test func deadlinesGroupTodayAndOverdueThenByMonth() throws {
        let p = try #require(library.addProject("P", area: nil))
        func due(_ title: String, _ day: Day, at placement: TodoPlacement = .anytime) throws -> UUID {
            let id = try #require(library.addTodo(title, at: placement))
            library.setDeadline(id, day)
            return id
        }
        _ = try due("feb", Day(year: 2027, month: 2, day: 3))
        _ = try due("dec 30", today.adding(days: 9, calendar: calendar), at: .project(p))
        _ = try due("today", today)
        _ = try due("overdue", today.adding(days: -2, calendar: calendar))
        _ = try due("dec 23", today.adding(days: 2, calendar: calendar), at: .someday)
        _ = try due("jan", Day(year: 2027, month: 1, day: 15))
        let done = try due("done", today.adding(days: 1, calendar: calendar))
        library.complete(done)
        library.addTodo("no deadline", at: .anytime)

        let sections = library.list(.deadlines).sections
        #expect(sections.map(\.kind) == [ListSection.deadlinesToday, .later("2026-12"), .later("2027-01"), .later("2027-02")])
        #expect(sections.map(\.title) == ["Today", "December", "January 2027", "February 2027"])
        #expect(sections.map { $0.todos.map(\.title) } == [["overdue", "today"], ["dec 23", "dec 30"], ["jan"], ["feb"]])
    }

    @Test func deadlinesHasNoTodaySectionWhenNothingIsDue() throws {
        let id = try #require(library.addTodo("later", at: .anytime))
        library.setDeadline(id, today.adding(days: 3, calendar: calendar))
        #expect(library.list(.deadlines).sections.map(\.kind) == [.later("2026-12")])
        library.setDeadline(id, nil)
        #expect(library.list(.deadlines).sections.isEmpty)
    }

    @Test func goToListsMakeNoToDosAndKeepTheirOrder() throws {
        let session = ListSession(library: library, list: .deadlines)
        #expect(session.defaultPlacement == nil)
        #expect(!session.canReorder)
        for id in [ListID.repeating, .allProjects] {
            session.list = id
            #expect(session.defaultPlacement == nil)
            #expect(!session.canReorder)
        }
    }

    // MARK: Repeating

    @Test func repeatingListsEachSeriesOnceByNextDate() throws {
        let weekly = try #require(RepeatRule.parse("every week"))
        let daily = try #require(RepeatRule.parse("every day"))
        let w = try #require(library.addTodo("weekly", at: .day(today.adding(days: 3, calendar: calendar)), fields: ["repeat": weekly.value]))
        library.addTodo("daily", at: .today(evening: false), fields: ["repeat": daily.value])
        library.addTodo("once", at: .today(evening: false))
        #expect(titles(.repeating) == ["daily", "weekly"])
        // Completing an instance leaves its next copy in its place, not both.
        library.complete(w)
        let shown = library.list(.repeating).allTodos
        #expect(shown.map(\.title) == ["daily", "weekly"])
        #expect(shown.last?.id != w)
        #expect(shown.last?.when == today.adding(days: 10, calendar: calendar))
    }

    // MARK: All Projects

    @Test func allProjectsGroupsByAreaThenNoArea() throws {
        let work = try #require(library.addArea("Work"))
        let home = try #require(library.addArea("Home"))
        _ = try #require(library.addArea("Empty"))
        let launch = try #require(library.addProject("Launch", area: work))
        let garden = try #require(library.addProject("Garden", area: home))
        let free = try #require(library.addProject("Free", area: nil))
        let groups = library.projectGroups()
        #expect(groups.map(\.area?.title) == ["Work", "Home", nil], "areas with no projects are left out")
        #expect(groups.map { $0.active.map(\.id) } == [[launch], [garden], [free]])
        #expect(library.list(.allProjects).sections.isEmpty)
    }

    @Test func allProjectsHidesLaterAndLoggedProjects() throws {
        let work = try #require(library.addArea("Work"))
        let now = try #require(library.addProject("Now", area: work))
        let scheduled = try #require(library.addProject("Scheduled", area: work))
        library.set(RecordRef(.project, scheduled), ["when": .string(today.adding(days: 5, calendar: calendar).description)])
        let started = try #require(library.addProject("Started", area: work))
        library.set(RecordRef(.project, started), ["when": .string(today.description)])
        let someday = try #require(library.addProject("Someday", area: work))
        library.set(RecordRef(.project, someday), ["when": "someday"])
        let finished = try #require(library.addProject("Finished", area: work))
        library.completeProject(finished)
        let dropped = try #require(library.addProject("Dropped", area: nil))
        library.addTodo("x", at: .project(dropped))
        library.completeProject(dropped, cancelRemaining: true)

        let groups = library.projectGroups()
        #expect(groups.count == 2)
        let w = groups[0]
        #expect(w.active.map(\.id) == [now, started])
        #expect(w.later.map(\.id) == [scheduled, someday])
        #expect(w.logged.map(\.id) == [finished])
        #expect(groups[1].area == nil)
        #expect(groups[1].active.isEmpty && groups[1].later.isEmpty)
        #expect(groups[1].logged.map(\.id) == [dropped], "a group with only logged projects still shows, to show them")
    }

    @Test func aProjectWhoseAreaIsGoneIsInNoArea() throws {
        let ghost = UUID.v7()
        let p = try #require(library.addProject("Orphan", area: nil))
        library.set(RecordRef(.project, p), ["area": .string(ghost.uuidString)])
        #expect(library.projectGroups().map(\.area) == [nil])
        #expect(library.projectGroups().first?.active.map(\.id) == [p])
    }
}
