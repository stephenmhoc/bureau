import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
@testable import BureauMac

/// The sidebar's order, and where a row dragged in it lands.
@MainActor
struct SidebarOutlineTests {
    let library: Library
    let loose, work, w1, w2, home, h1, recipes, trips: UUID
    let order = SidebarOrder()

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        loose = try #require(library.addProject("Loose", area: nil))
        work = try #require(library.addArea("Work"))
        w1 = try #require(library.addProject("W1", area: work))
        w2 = try #require(library.addProject("W2", area: work))
        home = try #require(library.addArea("Home"))
        h1 = try #require(library.addProject("H1", area: home))
        recipes = try #require(library.addFolder("Recipes"))
        trips = try #require(library.addFolder("Trips"))
    }

    private func outline(_ collapsed: Set<ListID> = []) -> SidebarOutline {
        SidebarOutline(library.snapshot, arrangement: order.arrangement, collapsed: collapsed, trash: true)
    }

    /// Drags a row to just before another, or to the end, and gives the lists as they are then, with nil for a space.
    @discardableResult private func drag(_ id: ListID, before other: ListID?, aboveSpace: Bool = false, _ collapsed: Set<ListID> = []) throws -> [ListID?] {
        let o = outline(collapsed), from = try #require(o.rows.firstIndex { $0.list == id })
        let to = try other.map { other in try #require(o.rows.firstIndex { $0.list == other }) - (aboveSpace ? 1 : 0) } ?? o.rows.count
        if let move = o.move(from: from, to: to) { order.apply(move, in: library, undo: nil) }
        return outline(collapsed).rows.map(\.list)
    }

    private let top: [ListID?] = [.inbox, nil, .today, .upcoming, .anytime, nil, .logbook, .trash, nil]
    private var notes: [ListID?] { [.notes, .journal, .folder(recipes), .folder(trips), nil] }
    private var projects: [ListID?] { [.project(loose), nil, .area(work), .project(w1), .project(w2), nil, .area(home), .project(h1)] }

    @Test func theUsualOrder() {
        #expect(outline().rows.map(\.list) == top + notes + projects)
        #expect(outline([.notes, .area(work)]).rows.map(\.list) == top + [.notes, nil, .project(loose), nil, .area(work), .area(home), .project(h1)])
        #expect(outline([.notes]).hasFolded(.notes) == true && outline().hasFolded(.area(work)) == false && outline().hasFolded(.today) == nil)
    }

    @Test func aBuiltInListGoesAnywhere() throws {
        #expect(try Array(drag(.logbook, before: .inbox).prefix(4)) == [.logbook, .inbox, nil, .today])
        #expect(try Array(drag(.anytime, before: .today).prefix(7)) == [.logbook, .inbox, nil, .anytime, .today, .upcoming, nil])
        // All Notes takes its folders along, and past an area is after the area's projects.
        let all = try drag(.notes, before: .project(w2))
        #expect(Array(all.suffix(11)) == [.area(work), .project(w1), .project(w2), nil, .notes, .journal, .folder(recipes), .folder(trips), nil, .area(home), .project(h1)])
        #expect(library.snapshot.project(w2)?.area == work)
    }

    @Test func foldersStayWithTheNotes() throws {
        #expect(try drag(.folder(trips), before: .journal) == top + [.notes, .folder(trips), .journal, .folder(recipes), nil] + projects)
        #expect(try drag(.folder(trips), before: .inbox) == top + [.notes, .folder(trips), .journal, .folder(recipes), nil] + projects)
        #expect(try drag(.journal, before: .project(loose), aboveSpace: true) == top + [.notes, .folder(trips), .folder(recipes), .journal, nil] + projects)
    }

    @Test func aProjectJoinsTheAreaItIsDroppedIn() throws {
        try drag(.project(h1), before: .project(w1))
        #expect(library.snapshot.project(h1)?.area == work && Array(outline().rows.map(\.list).suffix(6)) == [.area(work), .project(h1), .project(w1), .project(w2), nil, .area(home)])
        // Above the space is the end of the area; below it, it's in none.
        try drag(.project(loose), before: .area(home), aboveSpace: true)
        #expect(library.snapshot.project(loose)?.area == work)
        try drag(.project(loose), before: .area(home))
        #expect(library.snapshot.project(loose)?.area == nil && Array(outline().rows.map(\.list).suffix(3)) == [nil, .project(loose), .area(home)])
        // Under an area whose projects are hidden it goes to their end.
        try drag(.project(loose), before: .project(loose), [.area(work)])
        try drag(.project(loose), before: nil, [.area(home)])
        #expect(library.snapshot.project(loose)?.area == home)
        try drag(.project(loose), before: .inbox)
        #expect(library.snapshot.project(loose)?.area == nil && outline().rows.first?.list == .project(loose))
    }

    @Test func spacesComeAndGo() throws {
        func toggle(_ id: ListID) throws { order.apply(space: try #require(outline().space(above: id)).change, undo: nil) }
        #expect(outline().space(above: .inbox) == nil && outline().space(above: .project(loose)) == nil && outline().space(above: .journal) == nil)
        // Moved in with Today, Inbox gets its space back.
        try drag(.inbox, before: .upcoming)
        #expect(Array(outline().rows.map(\.list).prefix(5)) == [.today, .inbox, .upcoming, .anytime, nil])
        try toggle(.upcoming)
        #expect(Array(outline().rows.map(\.list).prefix(6)) == [.today, .inbox, nil, .upcoming, .anytime, nil])
        #expect(outline().space(above: .upcoming)?.isThere == true)
        try toggle(.upcoming)
        #expect(Array(outline().rows.map(\.list).prefix(5)) == [.today, .inbox, .upcoming, .anytime, nil])
    }

    /// Every place any row can be let go: nothing is lost or shown twice, and only a project's area is ever written.
    @Test func noMoveLosesAnything() throws {
        for collapsed in [[], [.notes], [.area(work), .area(home)]] as [Set<ListID>] {
            let o = outline(collapsed), all = Set(outline().rows.compactMap(\.list))
            for from in o.rows.indices {
                for to in 0...o.rows.count {
                    guard let move = o.move(from: from, to: to) else { continue }
                    if move.project != nil { #expect(o.rows[from].list == move.project.map { .project($0) }) }
                    // As it is once the project's area has synced.
                    let other = Library(store: library.store)
                    if let p = move.project { other.set(RecordRef(.project, p), ["area": move.area.map { .ref($0) } ?? nil]) }
                    let lists = SidebarOutline(other.snapshot, arrangement: move.arrangement, trash: true).rows.compactMap(\.list)
                    #expect(Set(lists) == all && lists.count == all.count, "\(from) to \(to)")
                    if let p = move.project { other.set(RecordRef(.project, p), ["area": library.snapshot.project(p)?.area.map { .ref($0) } ?? nil]) }
                }
            }
        }
    }

    @Test func theOrderIsKeptAndTakesInWhatIsNew() throws {
        let defaults = try #require(UserDefaults(suiteName: "sidebar-\(UUID().uuidString)"))
        order.defaults = defaults
        try drag(.area(home), before: .area(work))
        try drag(.today, before: .inbox)
        let undo = UndoManager()
        let again = SidebarOrder()
        again.defaults = defaults
        #expect(again.arrangement == order.arrangement && again.arrangement != .init())

        let new = try #require(library.addProject("W3", area: work)), area = try #require(library.addArea("Garden"))
        library.delete(RecordRef(.project, w1))
        let lists = outline().rows.map(\.list)
        #expect(Array(lists.prefix(2)) == [.today, .inbox])
        #expect(Array(lists.suffix(4)) == [.area(work), .project(w2), .project(new), nil] || lists.contains(.area(area)))
        #expect(!lists.contains(.project(w1)) && lists.contains(.project(new)) && lists.contains(.area(area)))

        let before = order.arrangement
        order.reset(undo: undo)
        #expect(outline().rows.first?.list == .inbox)
        undo.undo()
        #expect(order.arrangement == before)
    }

    @Test func whatIsFoldedIsRemembered() {
        let folded = FoldedLists("\(work.uuidString),notes")
        #expect(folded.lists == [.area(work), .notes])
        #expect(FoldedLists(folded.stored(in: library.snapshot)).lists == folded.lists)
        library.delete(RecordRef(.area, work))
        #expect(FoldedLists(folded.stored(in: library.snapshot)).lists == [.notes])
    }
}
