import BureauCore
import BureauKit
import Foundation

/// The order I've put the sidebar in, on this device: it isn't synced.
struct SidebarArrangement: Codable, Equatable {
    /// What's at the outer level, as `ListID.token`s, in one group. 0.6.0 kept them in several.
    var groups: [[String]] = []
    /// An area's projects, by its token.
    var inside: [String: [String]] = [:]

    /// Before 0.7 the sidebar had its notes and the lists under Go in it. What I did with the areas and projects is kept, and
    /// the built-in lists go to their new places.
    init(before07 old: SidebarArrangement) {
        let mine = old.groups.flatMap(\.self).filter { ["area:", "project:"].contains(where: $0.hasPrefix) }
        guard !mine.isEmpty else { return }
        groups = [Self.top.map(\.token) + mine + Self.foot.map(\.token)]
        inside = old.inside.filter { $0.key.hasPrefix("area:") }
    }

    init(groups: [[String]] = [], inside: [String: [String]] = [:]) { (self.groups, self.inside) = (groups, inside) }

    static let top: [ListID] = [.inbox, .today, .upcoming], foot: [ListID] = [.journal, .logbook, .trash]

    /// `usual` in the order `saved` has it. What `saved` doesn't know goes after what usually comes before it, and what's gone
    /// is left out.
    static func arranged(_ usual: [ListID], as saved: [String]) -> [ListID] {
        var placed: Set<ListID> = []
        let known = Set(usual)
        var out = saved.compactMap(ListID.init(token:)).filter { known.contains($0) && placed.insert($0).inserted }
        for (i, id) in usual.enumerated() where placed.insert(id).inserted {
            let before = i > 0 ? out.firstIndex(of: usual[i - 1]) : nil
            out.insert(id, at: before.map { $0 + 1 } ?? 0)
        }
        return out
    }
}

/// The sidebar as one flat run of rows, so that they can be dragged about: Inbox, Today and Upcoming, projects with no area,
/// each area with its to-dos, notes, blog and projects under it, and at the foot what belongs to no area. Works out where a
/// dragged row lands. An area's own lists stay at its top.
struct SidebarOutline: Equatable {
    enum Row: Hashable {
        /// A list, and the area it's under.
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
    private let outer: [ListID]
    /// Each area's own lists, and its projects, whether they're shown or not.
    private let parts: [ListID: [ListID]]
    private let inside: [ListID: [ListID]]
    private let collapsed: Set<ListID>

    /// - Parameter inbox: whether this device has one: see `Library.hasInbox`.
    init(_ s: LibrarySnapshot, arrangement: SidebarArrangement = .init(), collapsed: Set<ListID> = [], inbox: Bool = true, trash: Bool) {
        let open = s.projects.filter(\.isOpen)
        let usual: [ListID] = SidebarArrangement.top.filter { inbox || $0 != .inbox } + open.filter { $0.area == nil }.map { .project($0.id) }
            + s.areas.map { .area($0.id) } + SidebarArrangement.foot.filter { trash || $0 != .trash }
        let inside = Dictionary(uniqueKeysWithValues: s.areas.map { a in
            let id = ListID.area(a.id)
            return (id, SidebarArrangement.arranged(open.filter { $0.area == a.id }.map { .project($0.id) }, as: arrangement.inside[id.token] ?? []))
        })
        let parts = Dictionary(uniqueKeysWithValues: s.areas.map { (ListID.area($0.id), ListID.parts(of: $0, in: s)) })
        let outer = SidebarArrangement.arranged(usual, as: arrangement.groups.flatMap(\.self))
        (rows, self.outer, self.parts, self.inside, self.collapsed) = (Self.rows(outer, parts, inside, collapsed), outer, parts, inside, collapsed)
    }

    /// Lists of one kind are together wherever they stand side by side, and every area stands alone.
    private static func areTogether(_ a: ListID, _ b: ListID) -> Bool {
        func kind(_ id: ListID) -> Int? {
            switch id {
            case .inbox, .today, .upcoming: 0
            case .journal, .logbook, .trash: 1
            case .project: 2
            default: nil
            }
        }
        return kind(a).map { $0 == kind(b) } ?? false
    }

    private static func rows(_ outer: [ListID], _ parts: [ListID: [ListID]], _ inside: [ListID: [ListID]], _ collapsed: Set<ListID>) -> [Row] {
        var rows: [Row] = [], last: ListID?
        for id in outer {
            if let last, !areTogether(last, id) { rows.append(.gap(before: id)) }
            rows.append(.list(id, under: nil))
            if !collapsed.contains(id) { rows += ((parts[id] ?? []) + (inside[id] ?? [])).map { .list($0, under: id) } }
            last = id
        }
        return rows
    }

    /// Whether what's under an area is hidden. nil for what has nothing under it.
    func hasFolded(_ id: ListID) -> Bool? { parts[id].map { _ in collapsed.contains(id) } }

    /// Whether a row can be dragged: an area's own lists stay where they are.
    func canMove(_ id: ListID) -> Bool { id.partTitle == nil }

    /// What moves with a row: the row, and what's under it.
    private func goes(_ row: Row, with moving: ListID) -> Bool {
        if case .list(let id, let under) = row { id == moving || under == moving } else { false }
    }

    /// Where the row at `source` goes when dropped before the row at `destination`, or nil where it can't go or is already.
    func move(from source: Int, to destination: Int) -> Move? {
        guard rows.indices.contains(source), (0...rows.count).contains(destination), case .list(let id, let was) = rows[source], canMove(id) else { return nil }
        let above = rows[..<destination].last { !goes($0, with: id) }
        if case .project = id {
            // It joins the area it's dropped in.
            if case .list(let area, nil)? = above, case .area = area {
                return insert(id, after: collapsed.contains(area) ? inside[area]?.last { $0 != id } : nil, under: area, from: was)
            }
            if case .list(let previous, let area?)? = above, case .area = area { return insert(id, after: previous, under: area, from: was) }
        }
        var outer = outer.filter { $0 != id }
        let at: Int? = switch above {
        case nil: 0
        // Back where it was.
        case .gap(let next)?: outer.firstIndex(of: next)
        case .list(let previous, let under)?: outer.firstIndex(of: under ?? previous).map { $0 + 1 }
        }
        guard let at else { return nil }
        outer.insert(id, at: at)
        var inside = inside
        if let was { inside[was]?.removeAll { $0 == id } }
        return made(outer, inside, id, from: was, to: nil)
    }

    private func insert(_ id: ListID, after previous: ListID?, under: ListID, from was: ListID?) -> Move? {
        var inside = inside
        if let was { inside[was]?.removeAll { $0 == id } }
        var there = inside[under] ?? []
        there.insert(id, at: previous.flatMap { there.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        inside[under] = there
        return made(outer.filter { $0 != id }, inside, id, from: was, to: under)
    }

    private func made(_ outer: [ListID], _ inside: [ListID: [ListID]], _ id: ListID, from was: ListID?, to now: ListID?) -> Move? {
        guard was != now || Self.rows(outer, parts, inside, collapsed) != rows else { return nil }
        var move = Move(arrangement: SidebarArrangement(groups: [outer.map(\.token)],
                                                        inside: Dictionary(uniqueKeysWithValues: inside.filter { !$0.value.isEmpty }.map { ($0.key.token, $0.value.map(\.token)) })))
        if was != now, case .project(let p) = id {
            move.project = p
            if case .area(let a)? = now { move.area = a }
        }
        return move
    }
}

/// The areas with what's under them hidden, as a window keeps it.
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
    private static let key = "sidebar.order.v2", keyBefore07 = "sidebar.order"
    private(set) var arrangement = SidebarArrangement()
    /// Where it's kept. Nowhere for sample data and tests.
    @ObservationIgnored var defaults: UserDefaults? {
        didSet {
            func saved(_ key: String) -> SidebarArrangement? { defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(SidebarArrangement.self, from: $0) } }
            arrangement = saved(Self.key) ?? saved(Self.keyBefore07).map(SidebarArrangement.init(before07:)) ?? .init()
        }
    }

    /// The usual order again.
    func reset(undo: UndoManager? = nil) {
        set(.init(), undo: undo)
        undo?.setActionName("Reset Sidebar Order")
    }

    /// This device was disconnected, and what's in the order with it.
    func forget() {
        for key in [Self.key, Self.keyBefore07] { defaults?.removeObject(forKey: key) }
        defaults = nil
    }

    func apply(_ move: SidebarOutline.Move, in library: Library, undo: UndoManager?) {
        undo?.beginUndoGrouping()
        if let id = move.project { library.set(RecordRef(.project, id), ["area": move.area.map { .ref($0) } ?? nil], undo: undo) }
        set(move.arrangement, undo: undo)
        undo?.endUndoGrouping()
        undo?.setActionName(move.project == nil ? "Rearrange Sidebar" : "Move Project")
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
