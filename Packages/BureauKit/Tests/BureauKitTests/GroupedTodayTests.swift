import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// Today with "Group to-dos in the Today list by project or area" on.
@MainActor
struct GroupedTodayTests {
    let library: Library
    let session: ListSession
    let work: UUID, home: UUID
    /// In no area, in Work and in Home.
    let solo: UUID, site: UUID, garden: UUID

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        work = try #require(library.addArea("Work"))
        home = try #require(library.addArea("Home"))
        garden = try #require(library.addProject("Garden", area: home))
        site = try #require(library.addProject("Site", area: work))
        solo = try #require(library.addProject("Solo", area: nil))
        session = ListSession(library: library, list: .today)
        session.groupsToday = true
    }

    /// Puts one in no list, as an agent's can be: giving one a date here files it.
    private func loose(_ id: UUID) { library.move([id], to: .inbox) }

    /// A to-do for today; without a Today key, as one from the CLI, unless `keyed`.
    @discardableResult
    func add(_ title: String, _ place: TodoPlacement, keyed: Bool = true, evening: Bool = false) throws -> UUID {
        var f: Fields = ["when": .string(library.today.description)]
        if evening { f["evening"] = true }
        if keyed {
            let last = library.snapshot.todos.compactMap(\.todayKey).max()
            f["todayKey"] = .string(try SortKey.between(last, nil))
        }
        return try #require(library.addTodo(title, at: place, fields: f))
    }

    var groups: [String] {
        session.content.sections.filter { !$0.todos.isEmpty }
            .map { "\($0.title ?? "-"): " + $0.todos.map(\.title).joined(separator: " ") }
    }
    var flat: [String] { library.list(.today).allTodos.map(\.title) }

    @Test func theRestFoldsIntoOneLineUnderFocus() throws {
        let f = try add("f", .project(site)), w = try add("w", .project(site)), g = try add("g", .project(garden)), e = try add("e", .project(garden), evening: true)
        func shown(_ open: UUID? = nil) -> [String] { session.folded(session.content, keeping: open).allTodos.map(\.title) }
        func rest(_ open: UUID? = nil) -> RestOfToday? { session.folded(session.content, keeping: open).rest }
        // With nothing in Focus it's all of Today.
        #expect(Set(shown()) == ["f", "w", "g", "e"] && rest() == nil)

        library.setFocus([f], true)
        library.setDeadline(w, library.today.adding(days: -1, calendar: library.calendar))
        library.setDeadline(g, library.today)
        #expect(shown() == ["f"] && rest()?.title == "3 more today" && rest()?.deadlineTexts == ["1 late", "1 due"] && rest()?.needMeText == nil)
        // The open card stays, and isn't counted.
        #expect(shown(e) == ["f", "e"] && rest(e)?.count == 2)

        session.showsRest = true
        #expect(Set(shown()) == ["f", "w", "g", "e"] && rest()?.isOpen == true && rest()?.count == 3)
        session.list = .inbox
        session.list = .today
        #expect(shown() == ["f"], "folded again on coming back")

        session.reveal([f])
        #expect(!session.showsRest, "it's in sight")
        let copies = session.duplicate([w])
        #expect(session.showsRest, "what was just made is in sight")
        for id in copies { library.delete(RecordRef(.todo, id)) }
        session.showsRest = false

        // Dropped on the line: out of Focus, and still for this evening if it was.
        library.setFocus([w], true)
        library.set(RecordRef(.todo, e), ["focus": true])
        session.takeOutOfFocus([w, e])
        let (day, tonight) = (try #require(library.snapshot.todo(w)), try #require(library.snapshot.todo(e)))
        #expect(!day.focus && !tonight.focus && tonight.evening && shown() == ["f"])

        // Once Focus is done the rest comes back, while what was checked is still there.
        library.complete(f)
        #expect(Set(shown()) == ["f", "w", "g", "e"] && rest() == nil)
        library.reopen(f)
        for id in [w, g, e] { library.complete(id) }
        #expect(rest() == nil, "no line for nothing")
    }

    /// First in Today whichever way it's arranged, and it's only for as long as it's in Today.
    @Test func focusComesFirst() throws {
        let g = try add("g", .project(garden)), s = try add("s", .project(site)), e = try add("e", .area(home), evening: true)
        try add("w", .area(work))
        library.setFocus([s, e], true)
        #expect(groups == ["Focus: s e", "Work: w", "Garden: g"] && session.content.count == library.badge(.today))
        #expect(session.placement(beside: try #require(library.snapshot.todo(s))).section == .focus)
        session.groupsToday = false
        #expect(groups == ["Focus: s e", "Also Today: g w"])

        #expect(session.drop([g], into: .focus, at: 0))
        #expect(groups == ["Focus: g s e", "Also Today: w"])
        #expect(session.drop([s], into: .plain, at: 1))
        #expect(groups == ["Focus: g e", "Also Today: w s"])
        #expect(session.drop([e], into: .plain, at: 0) && library.snapshot.todo(e)?.evening == false)

        // Put off, it isn't for that day too.
        library.setWhen([g], .day(library.today.adding(days: 1, calendar: library.calendar)))
        #expect(library.snapshot.todo(g)?.focus == false)
        #expect(groups == ["-: e w s"])
        library.setFocus([g], true)
        #expect(library.snapshot.todo(g)?.when == library.today && groups.first == "Focus: g")
        session.toggleDone(g)
        #expect(groups.first == "Focus: g", "stays until it's logged")
    }

    @Test func focusEndsForTheEveningAndWithItsDeadline() throws {
        let a = try add("a", .project(garden)), b = try #require(library.addTodo("b", at: .project(site)))
        library.setFocus([a], true)
        library.setWhen([a], .day(library.today, evening: true))
        #expect(library.snapshot.todo(a)?.focus == false && groups == ["This Evening: a"])
        library.setDeadline(b, library.today)
        library.setFocus([b], true)
        library.setDeadline(b, library.today.adding(days: 3, calendar: library.calendar))
        #expect(library.snapshot.todo(b)?.focus == false)
    }

    @Test func copiesAndWhatsMovedHereGoWhereTheyLand() throws {
        session.groupsToday = false
        let a = try add("a", .project(garden)), b = try add("b", .project(site))
        library.setFocus([a], true)
        session.duplicate([a])
        #expect(groups == ["Focus: a a", "Also Today: b"])
        session.place([b], at: .today(evening: false), after: a)
        #expect(groups == ["Focus: a b a"])
    }

    @Test func aNewOneBesideThoseInFocusIsToo() throws {
        let g = try add("g", .project(garden))
        library.setFocus([g], true)
        let p = session.placement(beside: try #require(library.snapshot.todo(g)))
        session.add(["new"], at: p.placement, after: g, section: p.section)
        #expect(groups == ["Focus: g new"])
    }

    @Test func groupsFollowTheSidebar() throws {
        try add("g", .project(garden))
        try add("h", .area(home))
        try add("w", .area(work))
        try add("s", .project(site))
        try add("o", .project(solo))
        loose(try add("l", .anytime))
        try add("e", .project(site), evening: true)
        #expect(groups == ["-: l", "Solo: o", "Work: w", "Site: s", "Home: h", "Garden: g", "This Evening: e"])
        #expect(session.content.count == library.badge(.today))
        session.groupsToday = false
        #expect(groups == ["-: g h w s o l", "This Evening: e"])
    }

    @Test func anAreaWithNothingOfItsOwnHasNoHeader() throws {
        try add("s", .project(site))
        #expect(groups == ["Site: s"])
        #expect(session.content.sections.map(\.kind) == [.plain, .project(site)], "loose is there for new to-dos")
    }

    @Test func aToDoWhoseProjectIsGoneStillShows() throws {
        try add("s", .project(site))
        library.delete(RecordRef(.project, site))
        #expect(groups == ["-: s"])
    }

    @Test func movingWithinAGroupKeepsTheOthersOrderUngrouped() throws {
        try add("s1", .project(site))
        try add("g1", .project(garden))
        try add("s2", .project(site), keyed: false)
        try add("g2", .project(garden), keyed: false)
        let s3 = try add("s3", .project(site), keyed: false)
        let before = flat
        session.move([s3], up: true)
        #expect(groups == ["Site: s1 s3 s2", "Garden: g1 g2"])
        #expect(flat.filter { $0 != "s3" } == before.filter { $0 != "s3" })
        session.move([s3], up: true)
        session.move([s3], up: true)
        #expect(groups == ["Site: s3 s1 s2", "Garden: g1 g2"], "stops at the top of its group")
        session.move([s3], up: false)
        #expect(groups == ["Site: s1 s3 s2", "Garden: g1 g2"])
        #expect(library.snapshot.todo(s3)?.project == site)
        library.reload()
        #expect(groups == ["Site: s1 s3 s2", "Garden: g1 g2"])
    }

    @Test func draggingWithinAGroupReorders() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        session.undo = undo
        let a = try add("s1", .project(site))
        try add("g1", .project(garden))
        try add("s2", .project(site))
        try add("s3", .project(site))
        let before = flat
        undo.beginUndoGrouping()
        #expect(session.drop([a], into: .project(site), at: 2))
        undo.endUndoGrouping()
        #expect(groups == ["Site: s2 s1 s3", "Garden: g1"])
        undo.undo()
        #expect(flat == before)
    }

    @Test func draggingToAnotherGroupChangesNothing() throws {
        let s = try add("s", .project(site))
        try add("g", .project(garden))
        let due = try #require(library.addTodo("due", at: .area(work), fields: ["deadline": .string(library.today.description)]))
        let before = library.snapshot
        for kind in [ListSection.Kind.project(garden), .plain] {
            #expect(!session.drop([s], into: kind, at: 0))
            #expect(!session.drop([due], into: kind, at: 0))
        }
        #expect(library.snapshot == before)
    }

    @Test func aMixedDragMovesOnlyTheGroupsOwn() throws {
        try add("s1", .project(site))
        let s2 = try add("s2", .project(site))
        let g = try add("g", .project(garden))
        #expect(session.drop([s2, g], into: .project(site), at: 0))
        #expect(groups == ["Site: s2 s1", "Garden: g"])
    }

    @Test func draggingBetweenTheDayAndThisEvening() throws {
        let s = try add("s", .project(site))
        try add("g", .project(garden))
        #expect(session.drop([s], into: .evening, at: 0) == false, "no evening section to drop on yet")
        try add("e", .area(home), evening: true)
        #expect(session.drop([s], into: .evening, at: 0))
        #expect(groups == ["Garden: g", "This Evening: s e"])
        #expect(session.drop([s], into: .project(garden), at: 0))
        #expect(groups == ["Site: s", "Garden: g", "This Evening: e"], "back for the day, in its own project")
    }

    @Test func fromAnotherListItComesIntoTodayInItsOwnGroup() throws {
        try add("g", .project(garden))
        let s = try #require(library.addTodo("s", at: .project(site)))
        #expect(session.drop([s], into: .project(garden), at: 0))
        #expect(groups == ["Site: s", "Garden: g"])
    }

    @Test func newToDosJoinTheGroupTheyAreMadeIn() throws {
        let h = try #require(library.addHeading("H", project: site))
        let s1 = try add("s1", .project(site, heading: h))
        try add("g1", .project(garden))
        try add("s2", .project(site), keyed: false)
        let p = session.placement(beside: try #require(library.snapshot.todo(s1)))
        #expect(p.placement == .project(site, heading: h))
        let made = session.add(["n1", "n2"], at: p.placement, after: s1, section: p.section)
        #expect(groups == ["Site: s1 n1 n2 s2", "Garden: g1"])
        let n = try #require(library.snapshot.todo(made[0]))
        #expect(n.when == library.today && n.heading == h)

        let w = try add("w", .area(work))
        let q = session.placement(beside: try #require(library.snapshot.todo(w)))
        session.add(["w2"], at: q.placement, after: w, section: q.section)
        #expect(groups == ["Work: w w2", "Site: s1 n1 n2 s2", "Garden: g1"])

        // ⌘N with nothing selected: in the default area.
        library.setDefaultArea(home)
        let d = try #require(session.defaultPlacement)
        session.add(["new"], at: d.placement, section: d.section)
        #expect(groups == ["Work: w w2", "Site: s1 n1 n2 s2", "Home: new", "Garden: g1"])
    }

    @Test func droppingBackInPlaceChangesNothing() throws {
        let s1 = try add("s1", .project(site))
        let g = try add("g", .project(garden))
        try add("s2", .project(site))
        let before = library.snapshot
        #expect(!session.drop([s1], into: .project(site), at: 0))
        #expect(!session.drop([s1], into: .project(site), at: 1))
        #expect(!session.drop([g], into: .project(garden), at: 0))
        #expect(library.snapshot == before)
    }

    @Test func aLoneToDoFromThisEveningKeepsItsPlaceInToday() throws {
        try add("g", .project(garden))
        try add("h", .area(home))
        let e = try add("e", .anytime, evening: true)
        loose(e)
        #expect(session.drop([e], into: .plain, at: 0))
        // Given today again, so it's filed: Work is the first area.
        #expect(groups == ["Work: e", "Home: h", "Garden: g"])
        #expect(flat == ["g", "h", "e"])
    }

    @Test func aNewToDoGoesBelowOnesWithNoKeyInTheDefaultArea() throws {
        try add("l", .anytime, keyed: false)
        try add("s", .project(site))
        let d = try #require(session.defaultPlacement)
        session.add(["n1", "n2"], at: d.placement, section: d.section)
        #expect(groups == ["Work: l n1 n2", "Site: s"])
    }

    @Test func newToDoInThisEveningGetsNoProject() throws {
        let e = try add("e", .project(site), evening: true)
        let p = session.placement(beside: try #require(library.snapshot.todo(e)))
        #expect(p.placement == .today(evening: true) && p.section == .evening)
    }

    @Test func existingToDosKeepTheirProjectWhenPasted() {
        #expect(session.placementForExisting(.project(site)) == .today(evening: false))
        #expect(session.placementForExisting(.area(work)) == .today(evening: false))
        #expect(session.placementForExisting(.today(evening: true)) == .today(evening: true))
        session.list = .anytime
        #expect(session.placementForExisting(.project(site)) == .project(site))
    }

    @Test func duplicatesGoBelowInTheGroup() throws {
        let s1 = try add("s1", .project(site))
        try add("g1", .project(garden))
        try add("s2", .project(site))
        session.duplicate([s1])
        #expect(groups == ["Site: s1 s1 s2", "Garden: g1"])
        #expect(flat == ["s1", "s1", "g1", "s2"])
    }

    @Test func checkedRowsStayInTheirPlace() throws {
        let s1 = try add("s1", .project(site))
        try add("g1", .project(garden))
        try add("s2", .project(site))
        session.toggleDone(s1)
        #expect(groups == ["Site: s1 s2", "Garden: g1"])
        session.logCompleted()
        #expect(groups == ["Site: s2", "Garden: g1"])
    }
}
