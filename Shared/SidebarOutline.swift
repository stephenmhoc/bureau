import BureauCore
import BureauKit
import Foundation

/// The lower part of the sidebar as one flat run of rows, so every row shares one indent: projects with no area, then
/// each area followed by its projects unless it's collapsed. Works out where a dragged row lands.
struct SidebarOutline: Equatable {
    enum Row: Hashable {
        case project(UUID, area: UUID?)
        case area(UUID)
        /// Space before the next area, named for the area it follows (nil after the projects with no area).
        case gap(after: UUID?)
    }

    enum Move: Equatable {
        /// To this place among the other areas.
        case area(UUID, slot: Int)
        /// To this place among the area's other projects; a nil slot means the end.
        case project(UUID, area: UUID?, slot: Int?)
    }

    let rows: [Row]
    private let collapsed: Set<UUID>

    init(projects: [Project], areas: [Area], collapsed: Set<UUID>) {
        // A project whose area is gone counts as in no area, so it can't vanish from the sidebar.
        let known = Set(areas.map(\.id))
        var rows = projects.filter { $0.area.map { !known.contains($0) } ?? true }.map { Row.project($0.id, area: nil) }
        if !rows.isEmpty, !areas.isEmpty { rows.append(.gap(after: nil)) }
        for (i, a) in areas.enumerated() {
            rows.append(.area(a.id))
            let mine = collapsed.contains(a.id) ? [] : projects.filter { $0.area == a.id }
            rows += mine.map { .project($0.id, area: a.id) }
            if !mine.isEmpty, i < areas.count - 1 { rows.append(.gap(after: a.id)) }
        }
        self.rows = rows
        self.collapsed = collapsed
    }

    /// Where the row at `source` goes when dropped before the row at `destination`.
    func move(from source: Int, to destination: Int) -> Move? {
        guard rows.indices.contains(source), (0...rows.count).contains(destination) else { return nil }
        let moving = rows[source]
        let above = rows[..<destination].filter { $0 != moving }
        switch moving {
        case .gap:
            return nil
        case .area(let id):
            return .area(id, slot: above.count { if case .area = $0 { true } else { false } })
        case .project(let id, _):
            // It joins the area it's dropped under.
            var area: UUID?
            for case .area(let a) in above { area = a }
            if let area, collapsed.contains(area) { return .project(id, area: area, slot: nil) }
            return .project(id, area: area, slot: above.count {
                if case .project(_, area) = $0 { true } else { false }
            })
        }
    }
}

extension Library {
    func apply(_ move: SidebarOutline.Move, undo: UndoManager?) {
        let s = snapshot
        switch move {
        case .area(let id, let slot):
            guard let a = s.area(id) else { return }
            let others = s.areas.filter { $0.id != id }
            reorderRecord(a.ref, after: slot > 0 ? others[slot - 1].sortKey : nil,
                          before: slot < others.count ? others[slot].sortKey : nil, undo: undo)
        case .project(let id, let area, let slot):
            guard let p = s.project(id) else { return }
            let others = s.projects.filter { $0.isOpen && $0.id != id && $0.area.flatMap { s.area($0)?.id } == area }
            let i = slot ?? others.count
            undo?.beginUndoGrouping()
            if p.area != area { set(p.ref, ["area": area.map { .ref($0) } ?? nil], undo: undo) }
            reorderRecord(p.ref, after: i > 0 ? others[i - 1].sortKey : nil,
                          before: i < others.count ? others[i].sortKey : nil, undo: undo)
            undo?.endUndoGrouping()
            undo?.setActionName("Move Project")
        }
    }
}
