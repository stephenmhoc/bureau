import BureauEngine
import BureauKit
import Foundation
import Testing
@testable import BureauMac

/// Where a row dragged in the sidebar lands.
@MainActor
struct SidebarOutlineTests {
    let library: Library
    let loose, work, w1, w2, home, h1: UUID

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        loose = try #require(library.addProject("Loose", area: nil))
        work = try #require(library.addArea("Work"))
        w1 = try #require(library.addProject("W1", area: work))
        w2 = try #require(library.addProject("W2", area: work))
        home = try #require(library.addArea("Home"))
        h1 = try #require(library.addProject("H1", area: home))
    }

    private func outline(collapsed: Set<UUID> = []) -> SidebarOutline {
        SidebarOutline(projects: library.snapshot.projects, areas: library.snapshot.areas, collapsed: collapsed)
    }

    @Test func rowsAreFlatWithSpaceBetweenAreas() {
        #expect(outline().rows == [
            .project(loose, area: nil), .gap(after: nil),
            .area(work), .project(w1, area: work), .project(w2, area: work), .gap(after: work),
            .area(home), .project(h1, area: home),
        ])
        #expect(outline(collapsed: [work]).rows == [
            .project(loose, area: nil), .gap(after: nil), .area(work), .area(home), .project(h1, area: home),
        ])
    }

    @Test func aProjectJoinsTheAreaItIsDroppedUnder() {
        let o = outline()
        #expect(o.move(from: 7, to: 3) == .project(h1, area: work, slot: 0))
        #expect(o.move(from: 7, to: 5) == .project(h1, area: work, slot: 2))
        // Below the space is still the end of the area above it.
        #expect(o.move(from: 7, to: 6) == .project(h1, area: work, slot: 2))
        #expect(o.move(from: 7, to: 0) == .project(h1, area: nil, slot: 0))
        #expect(o.move(from: 3, to: 5) == .project(w1, area: work, slot: 1))
        #expect(o.move(from: 0, to: 8) == .project(loose, area: home, slot: 1))
        // Under a collapsed area it goes to the end, after the projects that can't be seen.
        #expect(outline(collapsed: [work]).move(from: 0, to: 3) == .project(loose, area: work, slot: nil))
    }

    @Test func anAreaMovesAmongAreas() {
        let o = outline()
        #expect(o.move(from: 6, to: 0) == .area(home, slot: 0))
        #expect(o.move(from: 6, to: 2) == .area(home, slot: 0))
        #expect(o.move(from: 2, to: 8) == .area(work, slot: 1))
        #expect(o.move(from: 5, to: 0) == nil)
        #expect(o.move(from: 0, to: 9) == nil)
    }
}
