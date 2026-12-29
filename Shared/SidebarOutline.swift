import BureauCore
import BureauKit
import Foundation

/// The order I've put the sidebar in, on this device: it isn't synced.
struct SidebarArrangement: Codable, Equatable {
    /// What's at the outer level, in groups with space between them, as `ListID.token`s.
    var groups: [[String]] = []
    /// What's under All Notes or an area, by its token.
    var inside: [String: [String]] = [:]

    /// `usual` in the order `saved` has it. What `saved` doesn't know goes after what usually comes before it, and what's gone
    /// is left out.
    static func arranged(_ usual: [[ListID]], as saved: [[String]]) -> [[ListID]] {
        let known = Set(usual.joined())
        var placed: Set<ListID> = []
        var out = saved.map { $0.compactMap(ListID.init(token:)).filter { known.contains($0) && placed.insert($0).inserted } }
        func place(of id: ListID) -> (Int, Int)? {
            for (g, group) in out.enumerated() { if let i = group.firstIndex(of: id) { return (g, i) } }
            return nil
        }
        var before: ListID?   // the last of the group before
        for group in usual {
            for (i, id) in group.enumerated() where placed.insert(id).inserted {
                if i > 0, let (g, at) = place(of: group[i - 1]) { out[g].insert(id, at: at + 1) }
                else if let next = group[(i + 1)...].first(where: placed.contains), let (g, at) = place(of: next) { out[g].insert(id, at: at) }
                else { out.insert([id], at: before.flatMap(place).map { $0.0 + 1 } ?? 0) }
            }
            before = group.last ?? before
        }
        return out.filter { !$0.isEmpty }
    }
}

/// The sidebar as one flat run of rows, so that any of them can be dragged anywhere: the built-in lists, All Notes with its
/// folders under it, projects with no area, and each area with its projects. Works out where a dragged row lands.
struct SidebarOutline: Equatable {
    enum Row: Hashable {
        /// A list, and what it's under: All Notes for a folder, the area for a project in one.
        case list(ListID, under: ListID?)
        /// Space, named for the row after it.
        case gap(before: ListID)

        var list: ListID? { if case .list(let id, _) = self { id } else { nil } }
    }

    /// The new order, and for a project that leaves or joins an area, which it's in now. That's the project's own, and syncs.
    struct Move: Equatable {
        var arrangement: SidebarArrangement
        var project: UUID?
        var area: UUID?
    }

    let rows: [Row]
    private let groups: [[ListID]]
    /// Everything under All Notes and each area, whether it's shown or not.
    private let inside: [ListID: [ListID]]
    private let collapsed: Set<ListID>

    init(_ s: LibrarySnapshot, arrangement: SidebarArrangement = .init(), collapsed: Set<ListID> = [], trash: Bool) {
        let open = s.projects.filter(\.isOpen)
        let usual: [[ListID]] = [[.inbox], [.today, .upcoming, .anytime], trash ? [.logbook, .trash] : [.logbook], [.notes],
                                 open.filter { $0.area == nil }.map { .project($0.id) }, s.areas.map { .area($0.id) }]
        func children(_ of: ListID, _ usual: [ListID]) -> (ListID, [ListID]) {
            (of, SidebarArrangement.arranged([usual], as: [arrangement.inside[of.token] ?? []]).flatMap(\.self))
        }
        let inside = Dictionary(uniqueKeysWithValues: [children(.notes, ListID.noteFolders(in: s))]
            + s.areas.map { a in children(.area(a.id), open.filter { $0.area == a.id }.map { .project($0.id) }) })
        let groups = SidebarArrangement.arranged(usual, as: arrangement.groups)
        let rows = Self.rows(groups, inside, collapsed)
        (self.rows, self.groups, self.inside, self.collapsed) = (rows, groups, inside, collapsed)
    }

    private static func rows(_ groups: [[ListID]], _ inside: [ListID: [ListID]], _ collapsed: Set<ListID>) -> [Row] {
        var rows: [Row] = []
        for group in groups {
            var needsGap = !rows.isEmpty
            for id in group {
                if needsGap { rows.append(.gap(before: id)) }
                rows.append(.list(id, under: nil))
                let under = collapsed.contains(id) ? [] : inside[id] ?? []
                rows += under.map { .list($0, under: id) }
                needsGap = !under.isEmpty
            }
        }
        return rows
    }

    func hasFolded(_ id: ListID) -> Bool? { inside[id].flatMap { $0.isEmpty ? nil : collapsed.contains(id) } }

    /// What moves with a row: the row, and what's under it.
    private func goes(_ row: Row, with moving: ListID) -> Bool {
        if case .list(let id, let under) = row { id == moving || under == moving } else { false }
    }

    /// Where the row at `source` goes when dropped before the row at `destination`, or nil where it can't go or is already.
    func move(from source: Int, to destination: Int) -> Move? {
        guard rows.indices.contains(source), (0...rows.count).contains(destination), case .list(let id, let was) = rows[source] else { return nil }
        let above = rows[..<destination].last { !goes($0, with: id) }
        if was == .notes {
            // A folder stays with the notes.
            guard case .list(let previous, let under)? = above, previous == .notes || under == .notes else { return nil }
            return insert(id, after: previous == .notes ? nil : previous, under: .notes, from: was)
        }
        if case .project = id {
            // It joins the area it's dropped in.
            if case .list(let area, nil)? = above, case .area = area {
                return insert(id, after: collapsed.contains(area) ? inside[area]?.last { $0 != id } : nil, under: area, from: was)
            }
            if case .list(let previous, let area?)? = above, case .area = area { return insert(id, after: previous, under: area, from: was) }
        }
        var groups = groups.map { $0.filter { $0 != id } }
        switch above {
        case nil:
            if groups.isEmpty { groups = [[]] }
            groups[0].insert(id, at: 0)
        case .gap(let next)?:
            // Back where it was.
            guard next != id, let g = groups.firstIndex(where: { $0.contains(next) }), let i = groups[g].firstIndex(of: next) else { return nil }
            groups[g].insert(id, at: i)
        case .list(let previous, let under)?:
            let outer = under ?? previous
            guard let g = groups.firstIndex(where: { $0.contains(outer) }), let i = groups[g].firstIndex(of: outer) else { return nil }
            groups[g].insert(id, at: i + 1)
        }
        groups.removeAll(where: \.isEmpty)
        var inside = inside
        if let was { inside[was]?.removeAll { $0 == id } }
        return made(groups, inside, id, from: was, to: nil)
    }

    /// Puts a space above a list at the outer level, or takes away the one there. nil where there's nothing to change: at
    /// the top, or under an area with its projects showing, which always has one.
    func space(above id: ListID) -> (isThere: Bool, change: SidebarArrangement)? {
        guard let g = groups.firstIndex(where: { $0.contains(id) }), let i = groups[g].firstIndex(of: id), g + i > 0 else { return nil }
        let above = i > 0 ? groups[g][i - 1] : groups[g - 1].last
        guard above.map({ collapsed.contains($0) || (inside[$0] ?? []).isEmpty }) ?? false else { return nil }
        var groups = groups
        if i > 0 {
            groups.insert(Array(groups[g][i...]), at: g + 1)
            groups[g].removeSubrange(i...)
        } else {
            groups[g - 1] += groups.remove(at: g)
        }
        return made(groups, inside, id, from: nil, to: nil).map { (i == 0, $0.arrangement) }
    }

    private func insert(_ id: ListID, after previous: ListID?, under: ListID, from was: ListID?) -> Move? {
        var inside = inside
        if let was { inside[was]?.removeAll { $0 == id } }
        var there = inside[under] ?? []
        there.insert(id, at: previous.flatMap { there.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        inside[under] = there
        return made(groups.map { $0.filter { $0 != id } }.filter { !$0.isEmpty }, inside, id, from: was, to: under)
    }

    private func made(_ groups: [[ListID]], _ inside: [ListID: [ListID]], _ id: ListID, from was: ListID?, to now: ListID?) -> Move? {
        guard was != now || Self.rows(groups, inside, collapsed) != rows else { return nil }
        var move = Move(arrangement: SidebarArrangement(groups: groups.map { $0.map(\.token) },
                                                        inside: Dictionary(uniqueKeysWithValues: inside.filter { !$0.value.isEmpty }.map { ($0.key.token, $0.value.map(\.token)) })))
        if was != now, case .project(let p) = id {
            move.project = p
            if case .area(let a)? = now { move.area = a }
        }
        return move
    }
}

/// Which areas' projects are hidden, and whether All Notes' folders are, as a window keeps it.
struct FoldedLists {
    var lists: Set<ListID>

    /// An area is stored as its id alone, as it was when only areas folded.
    init(_ stored: String) { lists = Set(stored.split(separator: ",").compactMap { s in UUID(uuidString: String(s)).map { .area($0) } ?? ListID(token: String(s)) }) }

    /// Areas that are gone are forgotten.
    func stored(in s: LibrarySnapshot) -> String {
        lists.compactMap { id in if case .area(let a) = id { s.area(a) == nil ? nil : a.uuidString } else { id.token } }.sorted().joined(separator: ",")
    }
}

/// This device's order, for every window.
@MainActor
@Observable
final class SidebarOrder {
    static let shared = SidebarOrder()
    private static let key = "sidebar.order"
    private(set) var arrangement = SidebarArrangement()
    /// Where it's kept. Nowhere for sample data and tests.
    @ObservationIgnored var defaults: UserDefaults? {
        didSet { arrangement = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(SidebarArrangement.self, from: $0) } ?? .init() }
    }

    /// The usual order again.
    func reset(undo: UndoManager? = nil) {
        set(.init(), undo: undo)
        undo?.setActionName("Reset Sidebar Order")
    }

    /// This device was disconnected, and what's in the order with it.
    func forget() {
        defaults?.removeObject(forKey: Self.key)
        defaults = nil
    }

    func apply(_ move: SidebarOutline.Move, in library: Library, undo: UndoManager?) {
        undo?.beginUndoGrouping()
        if let id = move.project { library.set(RecordRef(.project, id), ["area": move.area.map { .ref($0) } ?? nil], undo: undo) }
        set(move.arrangement, undo: undo)
        undo?.endUndoGrouping()
        undo?.setActionName(move.project == nil ? "Rearrange Sidebar" : "Move Project")
    }

    func apply(space: SidebarArrangement, undo: UndoManager?) {
        set(space, undo: undo)
        undo?.setActionName("Rearrange Sidebar")
    }

    private func set(_ new: SidebarArrangement, undo: UndoManager?) {
        let old = arrangement
        arrangement = new
        defaults?.set(try? JSONEncoder().encode(new), forKey: Self.key)
        undo?.registerUndo(withTarget: self) { order in
            // Changed in another window since: that stays.
            if order.arrangement == new { order.set(old, undo: undo) }
        }
    }
}
