import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// When, Anytime, Today's order, deleting lists, repeats, undo and the list shapes, as Things has them.
extension LibraryTests {
    func stored(_ id: UUID) throws -> RecordState { try #require(try library.store.record(RecordRef(.todo, id))) }
    func todo(_ id: UUID) throws -> Todo { try #require(library.snapshot.todo(id)) }

    // MARK: When and Anytime

    @Test func clearingWhenStoresNull() throws {
        let area = try #require(library.addArea("Home"))
        let id = try #require(library.addTodo("tonight", at: .area(area)))
        library.setWhen([id], .day(today, evening: true))
        #expect(titles(.today) == ["tonight"])
        library.setWhen([id], nil)
        #expect(try stored(id).fields["when"] == nil, "the date is gone, not left as it was")
        #expect(try stored(id).clocks["when"] != nil, "clearing is a write of null")
        #expect(try todo(id).evening == false)
        #expect(titles(.today).isEmpty)
        #expect(titles(.anytime) == ["tonight"])
    }

    @Test func clearingTheDateOfAListlessToDoKeepsItOutOfTheInbox() throws {
        let id = try #require(library.addTodo("call", at: .today(evening: false)))
        library.setWhen([id], nil)
        #expect(try stored(id).fields["when"] == "anytime")
        #expect(titles(.inbox).isEmpty)
        #expect(titles(.anytime) == ["call"])
        // Still in the Inbox: clearing leaves it there.
        let loose = try #require(library.addTodo("loose", at: .inbox))
        library.setWhen([loose], nil)
        #expect(titles(.inbox) == ["loose"])
    }

    @Test func anytimeIsAPlaceOutOfTheInbox() throws {
        let made = try #require(library.addTodo("made in Anytime", at: .anytime))
        #expect(try stored(made).fields["when"] == "anytime")
        let started = try #require(library.addTodo("started", at: .inbox))
        library.setWhen([started], .anytime)
        let moved = try #require(library.addTodo("moved", at: .inbox))
        library.move([moved], to: .anytime)
        #expect(titles(.inbox).isEmpty)
        #expect(Set(titles(.anytime)) == ["made in Anytime", "started", "moved"])
        #expect(titles(.today).isEmpty)

        // Moving out of the Inbox into a list marks it too; back to the Inbox clears it.
        let p = try #require(library.addProject("P", area: nil))
        let filed = try #require(library.addTodo("filed", at: .inbox))
        library.move([filed], to: .project(p))
        #expect(try stored(filed).fields["when"] == "anytime")
        library.move([filed], to: .inbox)
        #expect(try stored(filed).fields["when"] == nil)
        #expect(titles(.inbox) == ["filed"])
    }

    // MARK: Today's and Upcoming's order

    @Test func todayReorderWorksBesideToDosWithoutAKey() throws {
        // Quick Entry, the CLI and repeats make Today's to-dos without a Today key.
        let keyed = try #require(library.addTodo("keyed", at: .today(evening: false)))
        let u1 = try #require(library.addTodo("u1", at: .day(today)))
        let u2 = try #require(library.addTodo("u2", at: .day(today)))
        #expect(titles(.today) == ["keyed", "u1", "u2"])
        library.reorder([keyed], after: u1, before: u2, today: true)
        #expect(titles(.today) == ["u1", "keyed", "u2"])
        library.reorder([u2], after: nil, before: u1, today: true)
        #expect(titles(.today) == ["u2", "u1", "keyed"])
        let u3 = try #require(library.addTodo("u3", at: .day(today)))
        library.reorder([u3], after: u2, before: u1, today: true)
        #expect(titles(.today) == ["u2", "u3", "u1", "keyed"])
    }

    @Test func upcomingLaterMonthsCanBeReordered() throws {
        let feb3 = Day(year: 2027, month: 2, day: 3), feb9 = Day(year: 2027, month: 2, day: 9)
        let a = try #require(library.addTodo("a", at: .day(feb3)))
        let b = try #require(library.addTodo("b", at: .day(feb3)))
        let c = try #require(library.addTodo("c", at: .day(feb9)))
        let session = ListSession(library: library, list: .upcoming)
        let month = ListSection.Kind.later("2027-02")
        func february() -> [String] { session.content.sections.first { $0.kind == month }?.todos.map(\.title) ?? [] }
        #expect(february() == ["a", "b", "c"])
        #expect(session.drop([b], into: month, at: 0))
        #expect(february() == ["b", "a", "c"])
        // Dropped among another day's to-dos, it takes that day.
        #expect(session.drop([c], into: month, at: 1))
        #expect(try todo(c).when == feb3)
        #expect(february() == ["b", "c", "a"])
        _ = a
    }

    @Test func upcomingShowsADeadlineOnItsDayOnce() throws {
        let in3 = today.adding(days: 3, calendar: calendar)
        let due = try #require(library.addTodo("Prepare the review slides", at: .anytime))
        library.setDeadline(due, in3)
        let both = try #require(library.addTodo("both", at: .day(today.adding(days: 2, calendar: calendar))))
        library.setDeadline(both, in3)
        let farDue = try #require(library.addTodo("far", at: .anytime))
        library.setDeadline(farDue, Day(year: 2027, month: 3, day: 1))
        let sections = library.list(.upcoming).sections
        #expect(sections.first { $0.kind == .day(in3) }?.todos.map(\.title) == ["Prepare the review slides"])
        #expect(sections.first { $0.kind == .day(today.adding(days: 2, calendar: calendar)) }?.todos.map(\.title) == ["both"])
        #expect(sections.flatMap(\.todos).filter { $0.id == both }.count == 1, "never twice")
        #expect(sections.first { $0.kind == .later("2027-03") }?.todos.map(\.title) == ["far"])
    }

    // MARK: Deleting lists

    @Test func deletingAnAreaTakesEverythingInItAndUndoBringsItBack() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let area = try #require(library.addArea("Work"))
        let p = try #require(library.addProject("P", area: area))
        let h = try #require(library.addHeading("H", project: p))
        library.addTodo("in area", at: .area(area))
        library.addTodo("in project", at: .project(p))
        let done = try #require(library.addTodo("under heading", at: .project(p, heading: h)))
        library.complete(done)
        let other = try #require(library.addProject("Other", area: nil))
        library.addTodo("elsewhere", at: .project(other))

        undo.beginUndoGrouping()
        library.deleteList(RecordRef(.area, area), undo: undo)
        undo.endUndoGrouping()
        #expect(library.snapshot.areas.isEmpty)
        #expect(library.snapshot.projects.map(\.title) == ["Other"])
        #expect(library.snapshot.headings.isEmpty)
        #expect(library.snapshot.todos.map(\.title) == ["elsewhere"])
        #expect(Set(library.trash().allTodos.map(\.title)) == ["in area", "in project", "under heading"])

        undo.undo()
        #expect(library.snapshot.areas.count == 1)
        #expect(library.snapshot.projects.count == 2)
        #expect(library.snapshot.headings.count == 1)
        #expect(library.snapshot.todos.count == 4)
        #expect(library.trash().allTodos.isEmpty)
    }

    @Test func deletingAProjectTakesItsHeadingsAndToDos() throws {
        let p = try #require(library.addProject("P", area: nil))
        let h = try #require(library.addHeading("H", project: p))
        library.addTodo("a", at: .project(p))
        library.addTodo("b", at: .project(p, heading: h))
        library.addTodo("loose", at: .inbox)
        library.deleteList(RecordRef(.project, p))
        #expect(library.snapshot.headings.isEmpty)
        #expect(library.snapshot.todos.map(\.title) == ["loose"])
    }

    // MARK: Undo

    @Test func undoingACreationLeavesNothingInTheTrash() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        let id = try #require(library.addTodo("oops", at: .inbox, undo: undo))
        undo.endUndoGrouping()
        undo.undo()
        #expect(library.snapshot.todo(id) == nil)
        #expect(library.trash().allTodos.isEmpty)
        undo.redo()
        #expect(library.snapshot.todo(id)?.title == "oops")
        // Deleting on purpose still goes to the Trash.
        library.delete(RecordRef(.todo, id))
        #expect(library.trash().allTodos.map(\.title) == ["oops"])
    }

    // MARK: Repeating to-dos

    func weekly() throws -> UUID {
        let rule = try #require(RepeatRule.parse("every monday"))
        return try #require(library.addTodo("weekly", at: .today(evening: false), fields: ["repeat": rule.value]))
    }

    func openCopies() -> [Todo] { library.snapshot.todos.filter { $0.title == "weekly" && $0.isOpen } }

    @Test func theNextCopyHasAnIdDerivedFromTheOriginal() throws {
        let id = try weekly()
        library.complete(id)
        let copy = try #require(openCopies().first)
        #expect(copy.id == UUID.derived(from: id, "repeat/2"))
        #expect(copy.id.uuidString.dropFirst(14).first == "5", "a valid version 5 UUID")
        #expect(UUID.derived(from: id, "repeat/2") != UUID.derived(from: id, "repeat/3"))
    }

    @Test func checkUncheckCheckMakesOneCopy() throws {
        let id = try weekly()
        library.complete(id)
        library.reopen(id)
        #expect(openCopies().map(\.id) == [id], "reopening takes back the untouched copy")
        #expect(library.trash().allTodos.isEmpty, "and not to the Trash")
        library.complete(id)
        #expect(openCopies().count == 1)
        library.reopen(id)
        library.complete(id)
        #expect(openCopies().count == 1)
    }

    @Test func reopeningKeepsAnEditedCopy() throws {
        let id = try weekly()
        library.complete(id)
        let copy = try #require(openCopies().first)
        library.rename(copy.ref, "weekly")   // no change: still untouched
        library.set(copy.ref, ["notes": "bring the forms"])
        library.reopen(id)
        #expect(library.snapshot.todo(copy.id)?.notes == "bring the forms")
        // Completing the original again doesn't make a second.
        library.complete(id)
        #expect(library.snapshot.todos.filter { $0.title == "weekly" && $0.isOpen }.count == 1)
    }

    @Test func cancelingContinuesTheSeries() throws {
        let id = try weekly()
        library.complete(id, canceled: true)
        #expect(openCopies().count == 1)
        #expect(openCopies().first?.when == today.adding(days: 7, calendar: calendar))
    }

    @Test func completingAProjectMakesNoCopies() throws {
        let p = try #require(library.addProject("P", area: nil))
        let rule = try #require(RepeatRule.parse("every day"))
        library.addTodo("daily", at: .project(p), fields: ["repeat": rule.value])
        library.addTodo("once", at: .project(p))
        library.completeProject(p, cancelRemaining: true)
        #expect(library.snapshot.todos.allSatisfy { $0.state == .canceled })
        #expect(library.snapshot.project(p)?.status == .completed)
    }

    @Test func theCopysChecklistHasDerivedIds() throws {
        let id = try weekly()
        library.setChecklist(id, [ChecklistItem(title: "one", done: true)])
        library.complete(id)
        let copy = try #require(openCopies().first)
        #expect(copy.checklist.map(\.id) == [UUID.derived(from: copy.id, "checklist/0")])
        #expect(copy.checklist.map(\.done) == [false])
    }

    // MARK: Lists

    @Test func anytimeGroupsProjectsUnderTheirArea() throws {
        let work = try #require(library.addArea("Work"))
        let home = try #require(library.addArea("Home"))
        let wp = try #require(library.addProject("Launch", area: work))
        let free = try #require(library.addProject("Free", area: nil))
        let hp = try #require(library.addProject("Garden", area: home))
        library.addTodo("w", at: .project(wp))
        library.addTodo("f", at: .project(free))
        library.addTodo("h", at: .project(hp))
        library.addTodo("home chore", at: .area(home))
        library.addTodo("loose", at: .anytime)
        let sections = library.list(.anytime).sections
        #expect(sections.map(\.kind) == [.plain, .project(free), .area(work), .project(wp), .area(home), .project(hp)])
        #expect(sections.map(\.todos.count) == [1, 1, 0, 1, 1, 1])
        #expect(sections.map(\.area) == [nil, nil, nil, work, nil, home])
    }

    /// As in Things: a to-do for later stays in place, and only Someday to-dos wait at the end.
    @Test func aProjectKeepsLaterToDosInPlace() throws {
        let p = try #require(library.addProject("P", area: nil))
        library.addTodo("now", at: .project(p))
        let soon = try #require(library.addTodo("soon", at: .project(p)))
        library.setWhen([soon], .day(today.adding(days: 3, calendar: calendar)))
        let someday = try #require(library.addTodo("one day", at: .project(p)))
        library.setWhen([someday], .someday)
        let today = try #require(library.addTodo("today", at: .project(p)))
        library.setWhen([today], .day(self.today))
        let sections = library.list(.project(p)).sections
        #expect(sections.map(\.kind) == [.plain, ListSection.projectSomeday])
        #expect(sections.map { $0.todos.map(\.title) } == [["now", "soon", "today"], ["one day"]])
        #expect(library.later(inProject: p).map(\.title) == ["soon"])
    }

    @Test func aProjectsLoggedToDos() throws {
        let p = try #require(library.addProject("P", area: nil))
        let a = try #require(library.addTodo("a", at: .project(p)))
        let b = try #require(library.addTodo("b", at: .project(p)))
        library.addTodo("c", at: .project(p))
        library.complete(a)
        library.complete(b, canceled: true)
        #expect(library.loggedCount(inProject: p) == 2)
        #expect(Set(library.logged(inProject: p).map(\.title)) == ["a", "b"])
        #expect(library.list(.project(p)).allTodos.map(\.title) == ["c"])
    }

    @Test func aSomedayToDoDueTodayIsInToday() throws {
        let id = try #require(library.addTodo("tax", at: .someday))
        #expect(titles(.today).isEmpty)
        library.setDeadline(id, today)
        #expect(titles(.today) == ["tax"])
    }

    // MARK: Records and the snapshot

    @Test func checklistItemsWithoutIdsKeepTheSameIds() throws {
        let ref = RecordRef(.todo, .v7())
        try library.store.perform(.create(["title": "x", "state": "open",
                                           "checklist": .array([.object(["title": "a"]), .object(["title": "b"])])]), on: ref)
        library.reload()
        let first = try todo(ref.id).checklist
        try library.store.perform(.set(["notes": "n"]), on: ref)
        library.reload()
        #expect(try todo(ref.id).checklist == first)
        #expect(first.map(\.id) == [UUID.derived(from: ref.id, "checklist/0"), UUID.derived(from: ref.id, "checklist/1")])
    }

    @Test func changesFromElsewhereArriveAndNeverGoBack() async throws {
        let ref = RecordRef(.todo, .v7())
        // As sync would write: straight to the replica, not through the library.
        try library.store.perform(.create(["title": "one", "state": "open"]), on: ref)
        try library.store.perform(.set(["title": "two"]), on: ref)
        for _ in 0..<50 where library.snapshot.todo(ref.id) == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(library.snapshot.todo(ref.id)?.title == "two")
        // Two local changes in a row: the snapshot holds the latest, and late notifications never put the first back.
        library.rename(ref, "three")
        library.rename(ref, "four")
        for _ in 0..<5 {
            #expect(library.snapshot.todo(ref.id)?.title == "four")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func errorsGoToWhoeverAsked() throws {
        var mine: String?
        library.reportingErrors(to: { mine = $0 }) {
            _ = library.addTodo("x", at: .inbox, fields: ["when": "tomorrow"])
        }
        #expect(mine != nil)
        #expect(library.lastError == nil)
        library.addTodo("x", at: .inbox, fields: ["when": "tomorrow"])
        #expect(library.lastError != nil)
    }

    @Test func reorderingBetweenRowsWithTheSameKey() throws {
        // Two devices appending while apart give the same key; an agent's to-dos have none.
        for key: Value in ["V", .null] {
            let l = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
            for title in ["a", "b", "c"] {
                try l.store.perform(.create(["title": .string(title), "state": "open", "sortKey": key].filter { !$0.value.isNull }), on: RecordRef(.todo, .v7()))
            }
            l.reload()
            l.addTodo("after", at: .inbox)
            let moved = try #require(l.addTodo("moved", at: .inbox))
            let before = l.list(.inbox).allTodos.filter { $0.id != moved }
            for i in 0...before.count {
                l.reorder([moved], after: i > 0 ? before[i - 1].id : nil, before: i < before.count ? before[i].id : nil, today: false)
                var expected = before.map(\.id)
                expected.insert(moved, at: i)
                #expect(l.list(.inbox).allTodos.map(\.id) == expected)
            }
        }
    }

    @Test func reorderingProjectsWithTheSameKey() throws {
        for key: Value in ["V", .null] {
            let l = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
            for title in ["a", "b"] {
                try l.store.perform(.create(["title": .string(title), "sortKey": key].filter { !$0.value.isNull }), on: RecordRef(.project, .v7()))
            }
            l.reload()
            let others = l.snapshot.projects, moved = try #require(l.addProject("moved", area: nil))
            for slot in 0...2 {
                l.reorderRecord(RecordRef(.project, moved), to: slot, among: l.snapshot.projects.filter { $0.id != moved }.map { ($0.ref, $0.sortKey) })
                var expected = others.map(\.id)
                expected.insert(moved, at: slot)
                #expect(l.snapshot.projects.map(\.id) == expected)
            }
        }
    }

    @Test func undoAndRedoLeaveARepeatsCopyUntouched() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let id = try weekly()
        undo.beginUndoGrouping()
        library.complete(id, undo: undo)
        undo.endUndoGrouping()
        undo.undo()
        undo.redo()
        library.reopen(id)
        #expect(openCopies().map(\.id) == [id])
    }

    @Test func aNewToDoGoesBelowTodaysOthersWithoutAKey() throws {
        library.addTodo("keyed", at: .today(evening: false))
        library.addTodo("u1", at: .day(today))
        library.addTodo("u2", at: .day(today))
        library.addTodo("new", at: .today(evening: false))
        let moved = try #require(library.addTodo("moved", at: .inbox))
        library.setWhen([moved], .day(today))
        #expect(titles(.today) == ["keyed", "u1", "u2", "new", "moved"])
    }

    @Test func aNewTimeZoneTurnsTheDay() async throws {
        #expect(Library(store: library.store).calendar == .autoupdatingCurrent)
        let changed = Flag()
        withObservationTracking { _ = library.today } onChange: { changed.set() }
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        for _ in 0..<50 where !changed.isSet { try await Task.sleep(for: .milliseconds(10)) }
        #expect(changed.isSet)
    }
}
