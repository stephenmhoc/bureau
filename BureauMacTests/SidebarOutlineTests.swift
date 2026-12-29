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
    let loose, work, w1, w2, home, h1: UUID
    let order = SidebarOrder()

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        loose = try #require(library.addProject("Loose", area: nil))
        work = try #require(library.addArea("Work"))
        w1 = try #require(library.addProject("W1", area: work))
        w2 = try #require(library.addProject("W2", area: work))
        home = try #require(library.addArea("Home"))
        h1 = try #require(library.addProject("H1", area: home))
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

    private let top: [ListID?] = [.inbox, .today, .upcoming, nil], foot: [ListID?] = [nil, .journal, .logbook, .trash]
    private func area(_ a: UUID, _ projects: UUID...) -> [ListID?] { [.area(a), .areaTodos(a), .areaNotes(a)] + projects.map { .project($0) } }
    private var middle: [ListID?] { [.project(loose), nil] + area(work, w1, w2) + [nil] + area(home, h1) }

    @Test func theUsualOrder() {
        #expect(outline().rows.map(\.list) == top + middle + foot)
        #expect(outline([.area(work)]).rows.map(\.list) == top + [.project(loose), nil, .area(work), nil] + area(home, h1) + foot)
        #expect(outline([.area(work)]).hasFolded(.area(work)) == true && outline().hasFolded(.area(work)) == false && outline().hasFolded(.today) == nil)
        #expect(SidebarOutline(library.snapshot, inbox: false, trash: false).rows.map(\.list) == Array(top.dropFirst()) + middle + foot.dropLast(), "as on a device that's limited")
    }

    @Test func anAreaHasItsBlogOnceThereIsOne() throws {
        #expect(!outline().rows.contains { $0.list == .areaBlog(work) })
        library.addNote("Post", in: NotePlace(project: w1), isPost: true)
        library.setBlog("ghost:https://blog.example.com", of: home)
        #expect(Array(outline().rows.map(\.list).dropFirst(6).prefix(4)) == [.area(work), .areaTodos(work), .areaNotes(work), .areaBlog(work)])
        #expect(outline().rows.contains { $0.list == .areaBlog(home) }, "a site to post to is enough")
    }

    @Test func aBuiltInListGoesAnywhere() throws {
        #expect(try Array(drag(.logbook, before: .inbox).prefix(6)) == [.logbook, nil, .inbox, .today, .upcoming, nil])
        // Past an area is after everything in it.
        let all = try drag(.today, before: .project(w2))
        #expect(all == [.logbook, nil, .inbox, .upcoming, nil, .project(loose), nil] + area(work, w1, w2) + [nil, .today, nil] + area(home, h1) + [nil, .journal, .trash])
        #expect(library.snapshot.project(w2)?.area == work)
    }

    @Test func anAreasOwnListsStayAtItsTop() throws {
        #expect(try drag(.areaNotes(work), before: .areaTodos(work)) == top + middle + foot)
        #expect(try drag(.areaTodos(work), before: .inbox) == top + middle + foot)
        // Dropped among them, a project goes below them.
        try drag(.project(w2), before: .areaNotes(work))
        #expect(outline().rows.map(\.list) == top + [.project(loose), nil] + area(work, w2, w1) + [nil] + area(home, h1) + foot)
    }

    @Test func aProjectJoinsTheAreaItIsDroppedIn() throws {
        try drag(.project(h1), before: .project(w1))
        #expect(library.snapshot.project(h1)?.area == work && outline().rows.map(\.list) == top + [.project(loose), nil] + area(work, h1, w1, w2) + [nil] + area(home) + foot)
        // Above the space is the end of the area; below it, it's in none.
        try drag(.project(loose), before: .area(home), aboveSpace: true)
        #expect(library.snapshot.project(loose)?.area == work)
        try drag(.project(loose), before: .area(home))
        #expect(library.snapshot.project(loose)?.area == nil && outline().rows.map(\.list) == top + area(work, h1, w1, w2) + [nil, .project(loose), nil] + area(home) + foot)
        // Under an area with its lists hidden it goes to their end.
        try drag(.project(loose), before: .journal, aboveSpace: true, [.area(home)])
        #expect(library.snapshot.project(loose)?.area == home)
        try drag(.project(loose), before: .inbox)
        #expect(library.snapshot.project(loose)?.area == nil && outline().rows.first?.list == .project(loose))
    }

    /// The spaces follow from what's beside what.
    @Test func theSpacesAreTheSameWhateverTheOrder() {
        let saved: [ListID] = [.today, .journal, .area(home), .upcoming, .inbox, .area(work), .logbook]
        let arrangement = SidebarArrangement(groups: [saved.map(\.token)])
        let o = SidebarOutline(library.snapshot, arrangement: arrangement, collapsed: [.area(work), .area(home)], trash: false)
        #expect(o.rows.map(\.list) == [.today, nil, .journal, nil, .area(home), nil, .upcoming, nil, .project(loose), nil, .inbox, nil, .area(work), nil, .logbook])
    }

    /// An order from before 0.7, when the sidebar began with other lists: the areas and projects keep mine, and nothing is lost.
    @Test func anOlderOrderKeepsItsAreasAndProjects() throws {
        let defaults = try #require(UserDefaults(suiteName: "sidebar-\(UUID().uuidString)"))
        let old = SidebarArrangement(groups: [["logbook", "inbox"], ["notes", ListID.area(home).token], [ListID.area(work).token, "anytime", ListID.project(loose).token]],
                                     inside: [ListID.area(work).token: [ListID.project(w2).token, ListID.project(w1).token], "notes": ["journal"]])
        defaults.set(try JSONEncoder().encode(old), forKey: "sidebar.order")
        order.defaults = defaults
        #expect(outline().rows.map(\.list) == top + area(home, h1) + [nil] + area(work, w2, w1) + [nil, .project(loose)] + foot)
        // One that says nothing of them is the usual order.
        #expect(SidebarArrangement(before07: SidebarArrangement(groups: [["today", "inbox"]])) == .init())
        order.reset(undo: nil)
        let again = SidebarOrder()
        again.defaults = defaults
        #expect(again.arrangement == .init(), "the old one doesn't come back")
    }

    /// Every place any row can be let go: nothing is lost or shown twice, and only a project's area is ever written.
    @Test func noMoveLosesAnything() throws {
        for collapsed in [[], [.area(work)], [.area(work), .area(home)]] as [Set<ListID>] {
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

        let new = try #require(library.addProject("W3", area: work)), garden = try #require(library.addArea("Garden"))
        library.delete(RecordRef(.project, w1))
        let lists = outline().rows.map(\.list)
        #expect(Array(lists.prefix(3)) == [.today, .inbox, .upcoming])
        #expect(!lists.contains(.project(w1)) && lists.contains(.project(new)) && lists.contains(.area(garden)))

        let before = order.arrangement
        order.reset(undo: undo)
        #expect(outline().rows.first?.list == .inbox)
        undo.undo()
        #expect(order.arrangement == before)
    }

    @Test func whatIsFoldedIsRemembered() {
        let folded = FoldedLists("\(work.uuidString),\(home.uuidString)")
        #expect(folded.lists == [.area(work), .area(home)])
        #expect(FoldedLists(folded.stored(in: library.snapshot)).lists == folded.lists)
        library.delete(RecordRef(.area, work))
        #expect(FoldedLists(folded.stored(in: library.snapshot)).lists == [.area(home)])
    }
}
