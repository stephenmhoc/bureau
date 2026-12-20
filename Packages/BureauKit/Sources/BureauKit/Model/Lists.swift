import BureauCore
import Foundation

/// Everything the to-do views read, decoded once per change. The built-in lists are pure functions of it, so they're
/// tested without a database and every device computes them the same way.
public struct LibrarySnapshot: Sendable, Equatable {
    public var areas: [Area] = []
    public var projects: [Project] = []
    public var headings: [Heading] = []
    public var todos: [Todo] = []

    public init() {}

    public init(_ states: [RecordState]) {
        for s in states where !s.deleted {
            switch s.ref.type {
            case .area: Area(s).map { areas.append($0) }
            case .project: Project(s).map { projects.append($0) }
            case .heading: Heading(s).map { headings.append($0) }
            case .todo: Todo(s).map { todos.append($0) }
            default: break
            }
        }
        areas.sort(by: byKey(\.sortKey, \.id))
        projects.sort(by: byKey(\.sortKey, \.id))
        headings.sort(by: byKey(\.sortKey, \.id))
        todos.sort(by: byKey(\.sortKey, \.id))
        projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        areasByID = Dictionary(uniqueKeysWithValues: areas.map { ($0.id, $0) })
        headingsByID = Dictionary(uniqueKeysWithValues: headings.map { ($0.id, $0) })
    }

    public private(set) var projectsByID: [UUID: Project] = [:]
    public private(set) var areasByID: [UUID: Area] = [:]
    public private(set) var headingsByID: [UUID: Heading] = [:]

    public func todo(_ id: UUID) -> Todo? { todos.first { $0.id == id } }
    public func project(_ id: UUID?) -> Project? { id.flatMap { projectsByID[$0] } }
    public func area(_ id: UUID?) -> Area? { id.flatMap { areasByID[$0] } }
    public func heading(_ id: UUID?) -> Heading? { id.flatMap { headingsByID[$0] } }

    /// The project a to-do is in, directly or through its heading.
    public func projectID(of t: Todo) -> UUID? { t.project ?? heading(t.heading)?.project }

    /// The area a to-do belongs to, directly or through its project.
    public func areaID(of t: Todo) -> UUID? { t.area ?? project(projectID(of: t))?.area }

    /// A to-do's project is someday or finished, which hides it from Today and Anytime as in Things.
    func parentHidden(_ t: Todo, today: Day) -> Bool {
        guard let p = project(projectID(of: t)) else { return false }
        return p.isSomeday || !p.isOpen || (p.when.map { $0 > today } ?? false)
    }
}

/// The lists in the sidebar, plus areas and projects.
public enum ListID: Hashable, Sendable, Codable {
    case inbox, today, upcoming, anytime, someday, logbook, trash
    case area(UUID)
    case project(UUID)
}

/// One section of a list: Today's This Evening, a heading in a project, a day in Upcoming, a project in Anytime.
public struct ListSection: Identifiable, Sendable, Equatable {
    public enum Kind: Hashable, Sendable {
        case plain
        case evening
        case heading(UUID)
        case day(Day)
        case project(UUID)
        case area(UUID)
        /// Upcoming's later groupings: a month, or a year.
        case later(String)
    }
    public var kind: Kind
    public var title: String?
    public var todos: [Todo]
    public var id: Kind { kind }
}

public struct ListContent: Sendable, Equatable {
    public var sections: [ListSection]
    /// Agent to-dos waiting for me (Today's tray), and in Inbox.
    public var suggested: [Todo]
    /// Projects shown as rows in this list (Anytime, Someday, an area).
    public var projects: [Project]

    public var allTodos: [Todo] { sections.flatMap(\.todos) }
    public var count: Int { sections.reduce(0) { $0 + $1.todos.count } }
}

public extension LibrarySnapshot {
    /// The contents of a list as Things would show it.
    /// - Parameter keep: to-dos completed in this session that stay where they were until the list is left, so a
    ///   checked item doesn't vanish under the pointer.
    func list(_ id: ListID, today: Day, calendar: Calendar = .current, keep: Set<UUID> = []) -> ListContent {
        let visible = { (t: Todo) in t.isOpen || keep.contains(t.id) }
        let suggested = todos.filter { $0.state == .suggested }
        switch id {
        case .inbox:
            let items = todos.filter { visible($0) && $0.area == nil && $0.project == nil && $0.heading == nil && $0.when == nil && !$0.isSomeday }
            return ListContent(sections: [ListSection(kind: .plain, title: nil, todos: items)], suggested: [], projects: [])

        case .today:
            let items = todos.filter { t in
                visible(t) && !t.isSomeday && !parentHidden(t, today: today)
                    && ((t.when.map { $0 <= today } ?? false) || (t.deadline.map { $0 <= today } ?? false))
            }.sorted(by: todayOrder)
            let day = items.filter { !$0.evening }
            let evening = items.filter(\.evening)
            var sections = [ListSection(kind: .plain, title: nil, todos: day)]
            if !evening.isEmpty { sections.append(ListSection(kind: .evening, title: "This Evening", todos: evening)) }
            return ListContent(sections: sections, suggested: suggested, projects: [])

        case .upcoming:
            let items = todos.filter { t in visible(t) && !parentHidden(t, today: today) && (t.when.map { $0 > today } ?? false) }
            let byDay = Dictionary(grouping: items) { $0.when! }
            var sections: [ListSection] = []
            // The next seven days each get a section, even empty, as in Things; later dates group by month.
            for offset in 1...7 {
                let d = today.adding(days: offset, calendar: calendar)
                sections.append(ListSection(kind: .day(d), title: nil, todos: (byDay[d] ?? []).sorted(by: todayOrder)))
            }
            let horizon = today.adding(days: 7, calendar: calendar)
            let later = items.filter { $0.when! > horizon }.sorted { ($0.when!, $0.sortKey) < ($1.when!, $1.sortKey) }
            let fmt = DateFormatter()
            fmt.calendar = calendar
            fmt.timeZone = calendar.timeZone
            for (key, group) in Dictionary(grouping: later, by: { "\($0.when!.year)-\(String(format: "%02d", $0.when!.month))" })
                .sorted(by: { $0.key < $1.key }) {
                let first = group[0].when!
                fmt.dateFormat = first.year == today.year ? "LLLL" : "LLLL yyyy"
                sections.append(ListSection(kind: .later(key), title: fmt.string(from: first.date(calendar: calendar)), todos: group))
            }
            return ListContent(sections: sections, suggested: [], projects: [])

        case .anytime:
            let items = todos.filter { t in
                visible(t) && !t.isSomeday && !parentHidden(t, today: today) && (t.when.map { $0 <= today } ?? true)
                    && !(t.area == nil && t.project == nil && t.heading == nil && t.when == nil)   // still in the Inbox
            }
            return grouped(items, emptyFirst: true)

        case .someday:
            let items = todos.filter { t in visible(t) && (t.isSomeday || (project(projectID(of: t))?.isSomeday ?? false)) }
            var content = grouped(items.filter { !(project(projectID(of: $0))?.isSomeday ?? false) }, emptyFirst: true)
            content.projects = projects.filter { $0.isOpen && $0.isSomeday }
            return content

        case .logbook:
            let done = todos.filter(\.isDone).sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
            let byDay = Dictionary(grouping: done) { Day($0.completedAt ?? .distantPast, calendar: calendar) }
            let sections = byDay.keys.sorted(by: >).map { ListSection(kind: .day($0), title: nil, todos: byDay[$0]!) }
            return ListContent(sections: sections, suggested: [], projects: [])

        case .trash:
            return ListContent(sections: [], suggested: [], projects: [])

        case .project(let pid):
            let mine = todos.filter { visible($0) && projectID(of: $0) == pid }
            var sections = [ListSection(kind: .plain, title: nil, todos: mine.filter { $0.heading == nil })]
            for h in headings where h.project == pid && !h.archived {
                sections.append(ListSection(kind: .heading(h.id), title: h.title, todos: mine.filter { $0.heading == h.id }))
            }
            return ListContent(sections: sections, suggested: [], projects: [])

        case .area(let aid):
            let items = todos.filter { visible($0) && $0.area == aid && $0.project == nil && $0.heading == nil && !$0.isSomeday }
            return ListContent(sections: [ListSection(kind: .plain, title: nil, todos: items)], suggested: [],
                               projects: projects.filter { $0.area == aid && $0.isOpen && !$0.isSomeday })
        }
    }

    /// Open to-dos in a project, for its progress ring.
    func progress(of project: UUID) -> (done: Int, total: Int) {
        let mine = todos.filter { projectID(of: $0) == project && $0.state != .suggested && $0.state != .dismissed }
        return (mine.filter(\.isDone).count, mine.count)
    }

    /// How many to-dos a sidebar list shows as its count: Inbox and Today, as in Things.
    func badge(_ id: ListID, today: Day) -> Int {
        switch id {
        case .inbox, .today: list(id, today: today).count
        case .project(let p): todos.filter { $0.isOpen && projectID(of: $0) == p }.count
        default: 0
        }
    }

    /// Today's order: its own key when I've arranged Today, otherwise the to-do's list order.
    private func todayOrder(_ a: Todo, _ b: Todo) -> Bool {
        switch (a.todayKey, b.todayKey) {
        case let (x?, y?) where x != y: x < y
        case (.some, nil): true
        case (nil, .some): false
        default: a.sortKey != b.sortKey ? a.sortKey < b.sortKey : a.id.uuidString < b.id.uuidString
        }
    }

    /// Anytime and Someday: loose to-dos first, then by area and project in sidebar order.
    private func grouped(_ items: [Todo], emptyFirst: Bool) -> ListContent {
        var sections: [ListSection] = []
        let loose = items.filter { projectID(of: $0) == nil && $0.area == nil }
        if !loose.isEmpty { sections.append(ListSection(kind: .plain, title: nil, todos: loose)) }
        for a in areas {
            let inArea = items.filter { $0.area == a.id && projectID(of: $0) == nil }
            if !inArea.isEmpty { sections.append(ListSection(kind: .area(a.id), title: a.title, todos: inArea)) }
        }
        for p in projects {
            let inProject = items.filter { projectID(of: $0) == p.id }
            if !inProject.isEmpty { sections.append(ListSection(kind: .project(p.id), title: p.title, todos: inProject)) }
        }
        return ListContent(sections: sections, suggested: [], projects: [])
    }
}
