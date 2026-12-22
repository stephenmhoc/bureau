import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// A window's view of the library: kept rows, errors and the list commands, each window on its own.
@MainActor
struct ListSessionTests {
    let library: Library
    let today: Day

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        today = library.today
    }

    func titles(_ s: ListSession) -> [String] { s.content.allTodos.map(\.title) }

    @Test func eachWindowKeepsItsOwnCheckedRows() throws {
        let a = ListSession(library: library, list: .inbox)
        let b = ListSession(library: library, list: .inbox)
        let id = try #require(library.addTodo("x", at: .inbox))
        a.toggleDone(id)
        #expect(titles(a) == ["x"])
        #expect(titles(b) == ["x"], "checked elsewhere while shown here stays too")
        a.list = .today
        a.list = .inbox
        #expect(titles(a).isEmpty, "leaving the list logs it")
        #expect(titles(b) == ["x"], "another window's list is left alone")
    }

    @Test func checkedRowsAreLoggedAfterAMoment() async throws {
        let s = ListSession(library: library, list: .inbox)
        // Long enough that a loaded machine can't log the rows between the two checks below.
        s.logDelay = .milliseconds(1500)
        let first = try #require(library.addTodo("a", at: .inbox))
        let second = try #require(library.addTodo("b", at: .inbox))
        library.complete(first)   // straight through the library, as a row's checkbox may
        try await Task.sleep(for: .milliseconds(60))
        s.toggleDone(second)
        try await Task.sleep(for: .milliseconds(60))
        #expect(titles(s) == ["a", "b"], "a run of checks goes together")
        for _ in 0..<250 where !titles(s).isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(titles(s).isEmpty)
        #expect(library.list(.logbook).allTodos.count == 2)
    }

    @Test func midnightLogsCheckedRows() async throws {
        var now = Date()
        library.now = { now }
        let s = ListSession(library: library, list: .anytime)
        let id = try #require(library.addTodo("x", at: .anytime))
        s.toggleDone(id)
        #expect(titles(s) == ["x"])
        now = now.addingTimeInterval(86_400)
        library.refreshDay()
        for _ in 0..<50 where !titles(s).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(titles(s).isEmpty)
    }

    @Test func theDefaultWaitIsThingsOneAndAHalfSeconds() {
        let s = ListSession(library: library, list: .inbox)
        #expect(s.logMode == .immediately)
        #expect(s.logDelay == .milliseconds(1500))
    }

    @Test func dailyKeepsCheckedRowsWhenLeavingTheListAndLogsThemAtMidnight() async throws {
        var now = Date()
        library.now = { now }
        let s = ListSession(library: library, list: .inbox)
        s.logMode = .daily
        s.logDelay = .milliseconds(20)
        let id = try #require(library.addTodo("x", at: .inbox))
        s.toggleDone(id)
        try await Task.sleep(for: .milliseconds(150))
        #expect(titles(s) == ["x"], "no timed log")
        s.list = .today
        s.list = .inbox
        #expect(titles(s) == ["x"], "leaving the list keeps it")
        now = now.addingTimeInterval(86_400)
        library.refreshDay()
        for _ in 0..<50 where !titles(s).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(titles(s).isEmpty)
    }

    @Test func dailyBringsBackWhatWasCompletedEarlierToday() throws {
        let id = try #require(library.addTodo("x", at: .inbox))
        library.complete(id)
        let s = ListSession(library: library, list: .inbox)
        #expect(titles(s).isEmpty)
        s.logMode = .daily
        #expect(titles(s) == ["x"])
    }

    @Test func manuallyKeepsCheckedRowsUntilLogCompleted() async throws {
        var now = Date()
        library.now = { now }
        let s = ListSession(library: library, list: .inbox)
        s.logMode = .manually
        s.logDelay = .milliseconds(20)
        let id = try #require(library.addTodo("x", at: .inbox))
        s.toggleDone(id)
        s.list = .today
        s.list = .inbox
        now = now.addingTimeInterval(86_400)
        library.refreshDay()
        try await Task.sleep(for: .milliseconds(150))
        #expect(titles(s) == ["x"], "neither time, leaving nor midnight logs it")
        s.logCompleted()
        #expect(titles(s).isEmpty)
    }

    @Test func manuallyKeepsCheckedRowsAcrossARelaunch() throws {
        let defaults = try #require(UserDefaults(suiteName: "bureau-test-\(UUID().uuidString)"))
        library.logbookDefaults = defaults
        let first = ListSession(library: library, list: .inbox)
        first.logMode = .manually
        let id = try #require(library.addTodo("x", at: .inbox))
        first.toggleDone(id)
        #expect(titles(first) == ["x"])

        // A relaunch: a fresh library reads back where logging got to, then the window takes the saved mode.
        let relaunched = Library(store: library.store)
        relaunched.logbookDefaults = defaults
        let second = ListSession(library: relaunched, list: .inbox)
        #expect(second.content.allTodos.isEmpty, "Immediately until the setting is applied")
        second.logMode = .manually
        #expect(second.content.allTodos.map(\.title) == ["x"], "still kept after the relaunch")

        second.logCompleted()
        let third = ListSession(library: Library(store: library.store), list: .inbox)
        third.library.logbookDefaults = defaults
        third.logMode = .manually
        #expect(third.content.allTodos.isEmpty, "Log Completed holds across launches")
    }

    @Test func logCompletedInOneWindowLogsInTheOthers() async throws {
        let a = ListSession(library: library, list: .inbox)
        let b = ListSession(library: library, list: .inbox)
        a.logMode = .manually
        b.logMode = .manually
        let id = try #require(library.addTodo("x", at: .inbox))
        a.toggleDone(id)
        #expect(titles(a) == ["x"] && titles(b) == ["x"])
        a.logCompleted()
        #expect(titles(a).isEmpty)
        for _ in 0..<50 where !titles(b).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(titles(b).isEmpty)
    }

    @Test func dailyLeavesWhatWasLoggedByHandInTheLogbook() throws {
        let s = ListSession(library: library, list: .inbox)
        s.logMode = .daily
        let id = try #require(library.addTodo("x", at: .inbox))
        s.toggleDone(id)
        s.logCompleted()
        let later = ListSession(library: library, list: .inbox)
        later.logMode = .daily
        #expect(titles(later).isEmpty)
    }

    @Test func switchingBackToImmediatelyLogsKeptRowsAfterTheWait() async throws {
        let s = ListSession(library: library, list: .inbox)
        s.logMode = .manually
        s.logDelay = .milliseconds(20)
        let id = try #require(library.addTodo("x", at: .inbox))
        s.toggleDone(id)
        try await Task.sleep(for: .milliseconds(100))
        #expect(titles(s) == ["x"])
        s.logMode = .immediately
        for _ in 0..<50 where !titles(s).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(titles(s).isEmpty)
    }

    @Test func eachWindowHasItsOwnErrors() {
        let a = ListSession(library: library)
        let b = ListSession(library: library)
        a.perform { _ = library.addTodo("x", at: .inbox, fields: ["when": "tomorrow"]) }
        #expect(a.lastError != nil)
        #expect(b.lastError == nil)
        #expect(library.lastError == nil)
    }

    @Test func newToDosInAnytimeStayOutOfTheInbox() throws {
        let s = ListSession(library: library, list: .anytime)
        let d = try #require(s.defaultPlacement)
        let ids = s.add(["new"], at: d.placement, section: d.section)
        #expect(ids.count == 1)
        #expect(library.list(.inbox).allTodos.isEmpty)
        #expect(titles(s) == ["new"])
    }

    @Test func droppingOnAnytimeStartsAnytime() throws {
        let s = ListSession(library: library, list: .inbox)
        let id = try #require(library.addTodo("x", at: .inbox))
        #expect(s.drop([id], onSidebar: .anytime))
        #expect(library.snapshot.todo(id)?.isAnytime == true)
        #expect(library.list(.inbox).allTodos.isEmpty)
        #expect(library.list(.anytime).allTodos.map(\.title) == ["x"])
    }

    @Test func newToDoBesideOneInTodayGoesBelowIt() throws {
        let a = try #require(library.addTodo("a", at: .today(evening: false)))
        _ = try #require(library.addTodo("quick entry", at: .day(today)))   // no Today key
        let s = ListSession(library: library, list: .today)
        let t = try #require(library.snapshot.todo(a))
        let p = s.placement(beside: t)
        s.add(["new"], at: p.placement, after: a, section: p.section)
        #expect(titles(s) == ["a", "new", "quick entry"])
    }

    @Test func placementBesideFollowsTheGroup() throws {
        let p = try #require(library.addProject("P", area: nil))
        let h = try #require(library.addHeading("H", project: p))
        let under = try #require(library.addTodo("under", at: .project(p, heading: h)))
        let evening = try #require(library.addTodo("evening", at: .today(evening: true)))
        let s = ListSession(library: library, list: .project(p))
        #expect(s.placement(beside: try #require(library.snapshot.todo(under))).placement == .project(p, heading: h))
        s.list = .today
        #expect(s.placement(beside: try #require(library.snapshot.todo(evening))).section == .evening)
        let loose = try #require(library.addTodo("loose", at: .inbox))
        s.list = .inbox
        #expect(s.placement(beside: try #require(library.snapshot.todo(loose))).placement == .inbox)
    }

    @Test func aNewToDoInAProjectsSomedaySectionIsSomeday() throws {
        let p = try #require(library.addProject("P", area: nil))
        let later = try #require(library.addTodo("later", at: .project(p)))
        library.setWhen([later], .someday)
        let s = ListSession(library: library, list: .project(p))
        let place = s.placement(beside: try #require(library.snapshot.todo(later)))
        let id = try #require(s.add(["also later"], at: place.placement, after: later, section: place.section).first)
        let t = try #require(library.snapshot.todo(id))
        #expect(t.isSomeday)
        #expect(t.project == p)
        // Dropping it among the active ones makes it active again.
        #expect(s.drop([id], into: .plain, at: 0))
        #expect(library.snapshot.todo(id)?.isSomeday == false)
        #expect(s.content.sections.first?.todos.map(\.title) == ["also later"])
    }

    @Test func revealFindsTheHome() throws {
        let s = ListSession(library: library)
        let a = try #require(library.addTodo("a", at: .anytime))
        let b = try #require(library.addTodo("b", at: .inbox))
        let c = try #require(library.addTodo("c", at: .someday))
        #expect(s.home(of: a) == .anytime)
        #expect(s.home(of: b) == .inbox)
        #expect(s.home(of: c) == .someday)
        library.complete(a)
        #expect(s.home(of: a) == .logbook)
    }

    @Test func duplicateCopiesBelowWithNewChecklistIds() throws {
        let p = try #require(library.addProject("P", area: nil))
        let a = try #require(library.addTodo("a", at: .project(p)))
        library.addTodo("b", at: .project(p))
        library.setChecklist(a, [ChecklistItem(title: "step")])
        let s = ListSession(library: library, list: .project(p))
        let copy = try #require(s.duplicate([a]).first)
        #expect(titles(s) == ["a", "a", "b"])
        let original = try #require(library.snapshot.todo(a)), dup = try #require(library.snapshot.todo(copy))
        #expect(dup.checklist.map(\.title) == ["step"])
        #expect(dup.checklist.map(\.id) != original.checklist.map(\.id))
    }

    @Test func completingAProjectAsksWhenToDosAreLeftThenLeavesIt() throws {
        let area = try #require(library.addArea("A"))
        let p = try #require(library.addProject("P", area: area))
        library.addTodo("open", at: .project(p))
        let s = ListSession(library: library, list: .project(p))
        #expect(!s.completeProject(p))
        #expect(library.snapshot.project(p)?.status == .open)
        s.completeProject(p, cancelRemaining: false)
        #expect(library.snapshot.project(p)?.status == .completed)
        #expect(s.list == .area(area))
    }

    @Test func deletingTheAreaOfTheProjectShownLeavesIt() throws {
        let area = try #require(library.addArea("A"))
        let p = try #require(library.addProject("P", area: area))
        let s = ListSession(library: library, list: .project(p))
        s.deleteList(RecordRef(.area, area))
        #expect(s.list == .today)
        #expect(library.snapshot.projects.isEmpty)
    }

    @Test func droppingAndMovingInAFilteredListGoByTheRowsShown() throws {
        func make() throws -> (ListSession, [UUID]) {
            let l = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
            let ids = ["x1", "t1", "x2", "t2", "x3", "t3", "x4"].map {
                l.addTodo($0, at: .today(evening: false), fields: $0.hasPrefix("t") ? ["tags": .array(["w"])] : [:])!
            }
            let s = ListSession(library: l, list: .today)
            s.shows = { $0.tags.contains("w") }
            return (s, ids)
        }
        let (s, ids) = try make()
        s.drop([ids[5]], into: .plain, at: 1)
        #expect(titles(s) == ["x1", "t1", "t3", "x2", "t2", "x3", "x4"])
        s.drop([ids[3]], into: .plain, at: 0)
        #expect(titles(s) == ["x1", "t2", "t1", "t3", "x2", "x3", "x4"])
        s.drop([ids[3]], into: .plain, at: 3)
        #expect(titles(s) == ["x1", "t1", "t3", "t2", "x2", "x3", "x4"])

        let (m, moved) = try make()
        m.move([moved[5]], up: true)
        #expect(titles(m) == ["x1", "t1", "t3", "x2", "t2", "x3", "x4"])
        m.move([moved[0], moved[5]], up: false)   // x1 was selected before it was hidden
        #expect(titles(m) == ["x1", "t1", "x2", "t2", "t3", "x3", "x4"])
    }

    @Test func aCopyKeepsTheReminder() throws {
        let id = try #require(library.addTodo("r", at: .today(evening: false), fields: ["reminder": "2099-01-01T18:00:00Z"]))
        let copy = try #require(ListSession(library: library).duplicate([id]).first)
        #expect(library.snapshot.todo(copy)?.reminder == ISO.date("2099-01-01T18:00:00Z"))
    }

    @Test func cancelingCompletedToDos() throws {
        let s = ListSession(library: library, list: .inbox)
        let done = try #require(library.addTodo("done", at: .inbox)), open = try #require(library.addTodo("open", at: .inbox))
        s.complete([done])
        let at = library.snapshot.todo(done)?.completedAt
        s.complete([done], canceled: true)
        #expect(library.snapshot.todo(done)?.state == .canceled && library.snapshot.todo(done)?.completedAt == at)
        s.complete([done, open], canceled: true)
        #expect(library.snapshot.todos.allSatisfy { $0.state == .canceled })
        s.complete([done, open], canceled: true)
        #expect(library.snapshot.todos.allSatisfy { $0.isOpen })
    }

    @Test func aCopyInTodayGoesJustBelow() throws {
        let ids = ["a", "b", "c"].map { library.addTodo($0, at: .inbox)! }
        library.setWhen([ids[1], ids[0], ids[2]], .day(today))   // Today's order isn't the list's
        let s = ListSession(library: library, list: .today)
        s.duplicate([ids[1]])
        #expect(titles(s) == ["b", "b", "a", "c"])
    }

    @Test func aToDoCompletedOnAFastClockDoesntLogTheNextCheck() throws {
        let s = ListSession(library: library, list: .inbox)
        let theirs = try #require(library.addTodo("theirs", at: .inbox)), mine = try #require(library.addTodo("mine", at: .inbox))
        library.set(RecordRef(.todo, theirs), ["state": "completed", "completedAt": .string(ISO.string(Date().addingTimeInterval(120)))])
        s.logCompleted()
        let logged = try #require(library.loggedThrough)
        #expect(logged < Date().addingTimeInterval(2))
        library.now = { Date().addingTimeInterval(2) }
        s.toggleDone(mine)
        #expect(titles(s).contains("mine"))
    }

    @Test func aNewToDoBesideALaterOneStaysUnderItsHeading() throws {
        let p = try #require(library.addProject("P", area: nil))
        let h = try #require(library.addHeading("H", project: p))
        let later = try #require(library.addTodo("later", at: .project(p, heading: h)))
        library.setWhen([later], .day(today.adding(days: 3)))
        let s = ListSession(library: library, list: .project(p))
        let place = s.placement(beside: try #require(library.snapshot.todo(later)))
        s.add(["new"], at: place.placement, after: later, section: place.section)
        #expect(s.content.sections.first { $0.kind == .heading(h) }?.todos.map(\.title) == ["later", "new"])
    }
}
