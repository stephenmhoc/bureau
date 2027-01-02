import BureauCore
import Foundation

/// Everything the to-do views read, decoded once per change. The built-in lists are pure functions of it, so they're
/// tested without a database and every device computes them the same way.
public struct LibrarySnapshot: Sendable, Equatable {
    public var areas: [Area] = []
    public var projects: [Project] = []
    public var folders: [Folder] = []
    public var headings: [Heading] = []
    public var todos: [Todo] = []
    /// Most recently edited first.
    public var notes: [Note] = []
    public var links: [Link] = []

    public init() {}

    public init(_ states: [RecordState]) {
        // Built outside `self`: a closure or a method given a piece of `self` works on a copy, and then every to-do
        // added or changed copies all of them.
        var todos: [Todo] = [], notes: [Note] = []
        for s in states where !s.deleted {
            switch s.ref.type {
            case .area: if let a = Area(s) { areas.append(a) }
            case .project: if let p = Project(s) { projects.append(p) }
            case .folder: if let f = Folder(s) { folders.append(f) }
            case .heading: if let h = Heading(s) { headings.append(h) }
            case .todo: if let t = Todo(s) { todos.append(t) }
            case .note: if let n = Note(s) { notes.append(n) }
            case .link: if let l = Link(s) { links.append(l) }
            default: break
            }
        }
        areas.sort(by: byKey(\.sortKey, \.id))
        areasByID = Dictionary(uniqueKeysWithValues: areas.map { ($0.id, $0) })
        for i in projects.indices where area(projects[i].area) == nil { projects[i].area = nil }
        projects.sort(by: byKey(\.sortKey, \.id))
        projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        folders = Folder.settled(folders, in: self).sorted(by: byKey(\.sortKey, \.id))
        foldersByID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        foldersByPlace = Dictionary(grouping: folders, by: \.place)
        for f in folders {
            var path = [f]
            while let up = folder(path[0].folder) { path.insert(up, at: 0) }
            pathsByFolder[f.id] = path
        }
        headings.sort(by: byKey(\.sortKey, \.id))
        headingsByID = Dictionary(uniqueKeysWithValues: headings.map { ($0.id, $0) })
        for i in todos.indices { placeInWhatExists(&todos[i]) }
        todos.sort(by: Self.todoOrder)
        self.todos = todos
        todosByID = Dictionary(todos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in notes.indices { notes[i] = placed(notes[i]) }
        notes.sort(by: Self.noteOrder)
        self.notes = notes
        notesByID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for n in notes { count(n, by: 1) }
        links.sort(by: Self.linkOrder)
    }

    static let todoOrder: @Sendable (Todo, Todo) -> Bool = { $0.sortKey != $1.sortKey ? $0.sortKey < $1.sortKey : $0.id.uuidString < $1.id.uuidString }
    static let noteOrder: @Sendable (Note, Note) -> Bool = { $0.editedAt != $1.editedAt ? $0.editedAt > $1.editedAt : $0.id.uuidString < $1.id.uuidString }
    static let linkOrder: @Sendable (Link, Link) -> Bool = { $0.id.uuidString < $1.id.uuidString }

    func placed(_ t: Todo) -> Todo {
        var t = t
        placeInWhatExists(&t)
        return t
    }

    /// In one place that's there: the folder it names, or else the project, or else the area. With none of them left it's in the Inbox.
    func placed(_ n: Note) -> Note {
        let place = NotePlace(area: area(n.area)?.id, project: project(n.project)?.id, folder: folder(n.folder)?.id)
        guard place.area != n.area || place.project != n.project || place.folder != n.folder else { return n }
        var n = n
        (n.area, n.project, n.folder) = (place.area, place.project, place.folder)
        return n
    }

    mutating func remember(_ changes: Changes) {
        for (id, new) in changes.todos { todosByID[id] = new }
        for (id, new) in changes.notes {
            if let old = notesByID[id] { count(old, by: -1) }
            if let new { count(new, by: 1) }
            notesByID[id] = new
        }
    }

    /// Counts a note in the folder it's in and those around it.
    private mutating func count(_ n: Note, by change: Int) {
        guard n.folder != nil, n.isIn(.notes, of: self) else { return }
        for f in path(of: n.folder) {
            let now = noteCounts[f.id, default: 0] + change
            noteCounts[f.id] = now == 0 ? nil : now
        }
    }

    /// Takes a to-do out of a project, heading or area that isn't there (deleted on another device while this one was
    /// added to it, or still in the Trash after the to-do was put back) or a heading that was archived, so every to-do
    /// shows in some list: one left with none is in the Inbox. Only what's shown changes; the stored record still names its old list, and goes back there if that does.
    private func placeInWhatExists(_ t: inout Todo) {
        guard t.heading != nil || t.project != nil || t.area != nil else { return }
        if let id = t.heading {
            let h = heading(id)
            if t.project == nil { t.project = h?.project }
            if h.map({ $0.archived || $0.project != t.project }) ?? true { t.heading = nil }
        }
        if project(t.project) == nil { (t.project, t.heading) = (nil, nil) }
        if area(t.area) == nil { t.area = nil }
    }

    public private(set) var todosByID: [UUID: Todo] = [:]
    public private(set) var projectsByID: [UUID: Project] = [:]
    public private(set) var areasByID: [UUID: Area] = [:]
    public private(set) var foldersByID: [UUID: Folder] = [:]
    /// Worked out once, since every note and folder row asks: what's in each place, what each folder is in and how many notes it has.
    private(set) var foldersByPlace: [NotePlace: [Folder]] = [:]
    private(set) var pathsByFolder: [UUID: [Folder]] = [:]
    private(set) var noteCounts: [UUID: Int] = [:]
    public private(set) var headingsByID: [UUID: Heading] = [:]

    public private(set) var notesByID: [UUID: Note] = [:]

    public func todo(_ id: UUID) -> Todo? { todosByID[id] }
    public func note(_ id: UUID?) -> Note? { id.flatMap { notesByID[$0] } }
    public func project(_ id: UUID?) -> Project? { id.flatMap { projectsByID[$0] } }
    public func area(_ id: UUID?) -> Area? { id.flatMap { areasByID[$0] } }
    public func folder(_ id: UUID?) -> Folder? { id.flatMap { foldersByID[$0] } }
    /// What the project or area something is in is called.
    public func homeTitle(project id: UUID?, area: UUID?) -> String? { project(id)?.title ?? self.area(area)?.title }
    public func heading(_ id: UUID?) -> Heading? { id.flatMap { headingsByID[$0] } }

    /// The project a to-do is in, directly or through its heading.
    public func projectID(of t: Todo) -> UUID? { t.project ?? heading(t.heading)?.project }

    /// The area a to-do belongs to, directly or through its project.
    public func areaID(of t: Todo) -> UUID? { t.area ?? project(projectID(of: t))?.area }

    /// A to-do's project is finished or starts later, which hides it from Today and Anytime as in Things.
    func parentHidden(_ t: Todo, today: Day) -> Bool {
        guard let p = project(projectID(of: t)) else { return false }
        return !p.isOpen || (p.when.map { $0 > today } ?? false)
    }
}

/// The lists in the sidebar: the built-in ones, and each area with what's in it. And those only offered under View › Go To:
/// Anytime, All Projects, Deadlines, Repeating, All Notes and Handwritten.
public enum ListID: Hashable, Sendable, Codable {
    case inbox, today, upcoming, anytime, logbook, trash
    case allProjects, deadlines, repeating
    /// Every note but the journal; handwritten pages; what agents write for me each night.
    case notes, handwritten, journal
    /// All of an area: its own to-dos and notes, and its projects.
    case area(UUID)
    /// One kind of thing in an area, with those in its projects. Its blog is the notes that are posts.
    case areaTodos(UUID), areaNotes(UUID), areaBlog(UUID)
    case project(UUID)
    /// A folder of notes, with those in the folders in it.
    case folder(UUID)

    /// The lists that hold notes and nothing else.
    public var isNotes: Bool {
        switch self {
        case .notes, .handwritten, .journal, .areaNotes, .areaBlog, .folder: true
        default: false
        }
    }

    /// The area it's all of, or a part of.
    public var area: UUID? {
        switch self {
        case .area(let id), .areaTodos(let id), .areaNotes(let id), .areaBlog(let id): id
        default: nil
        }
    }
}

/// One section of a list: Today's This Evening, a heading in a project, a day in Upcoming, a project in Anytime, what agents finished in the Logbook.
public struct ListSection: Identifiable, Sendable, Equatable {
    public enum Kind: Hashable, Sendable {
        case plain
        /// Today's first section: the to-dos that matter most.
        case focus
        case evening
        case heading(UUID)
        case day(Day)
        case project(UUID)
        case area(UUID)
        /// A later grouping: Upcoming's months and years (`2027-02`), or the end of a project, where its to-dos
        /// scheduled for later (`ListSection.projectUpcoming`) wait apart from the active ones.
        case later(String)
        /// The Logbook's first section: what agents finished, whatever the day.
        case finishedByAgents
    }
    public static let projectUpcoming = Kind.later("upcoming")
    /// Deadlines' first section: to-dos due today or overdue.
    public static let deadlinesToday = Kind.later("today")

    public var kind: Kind
    public var title: String?
    public var todos: [Todo]
    /// For a project's section in Anytime: the area the project is in, whose section comes just before.
    public var area: UUID?
    public var id: Kind { kind }

    init(kind: Kind, title: String?, todos: [Todo], area: UUID? = nil) {
        self.kind = kind
        self.title = title
        self.todos = todos
        self.area = area
    }
}

public struct ListContent: Sendable, Equatable {
    public var sections: [ListSection]
    /// Agent to-dos waiting for me (Today's tray), and in Inbox.
    public var suggested: [Todo]
    /// Projects shown as rows in this list (an area).
    public var projects: [Project]
    /// What a line under a section stands for, in a list that's been folded.
    public var rest: RestOfList?

    public var allTodos: [Todo] { sections.flatMap(\.todos) }
    public var count: Int { sections.reduce(0) { $0 + $1.todos.count } }

    /// Only the `limit` finished last, in their sections, so that a short Logbook has the newest of mine and of agents'.
    public func finishedLast(_ limit: Int) -> ListContent {
        guard count > limit else { return self }
        let last = Set(allTodos.sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }.prefix(limit).map(\.id))
        var c = self
        for i in c.sections.indices { c.sections[i].todos.removeAll { !last.contains($0.id) } }
        return c
    }
}

/// To-dos folded into one line: today's open ones that aren't in Focus, or the older ones that agents finished. What can't wait
/// is counted apart, so that folding it away never hides it.
public struct RestOfList: Sendable, Equatable {
    /// The section the line is under.
    public var section = ListSection.Kind.focus
    public var count = 0
    public var needMe = 0
    /// Past their deadline, and due today.
    public var late = 0, due = 0
    /// Whether they show under the line.
    public var isOpen: Bool

    /// "6 more today". In the Logbook the line comes after them, so it takes them away again.
    public var title: String { section == .focus ? "\(count) more today" : isOpen ? "Show fewer" : "\(count) more" }
    /// "2 need you": nil for none.
    public var needMeText: String? { needMe == 0 ? nil : needMe == 1 ? "1 needs you" : "\(needMe) need you" }
    /// "1 late", "2 due".
    public var deadlineTexts: [String] { [(late, "late"), (due, "due")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" } }
}

public extension ListContent {
    /// Today with everything below Focus folded into one line, or with that line above it when `isOpen`. As it was while nothing
    /// open is in Focus: then it's all of Today.
    /// - Parameter shown: the to-do open as a card, which stays.
    func foldingRest(isOpen: Bool, keeping shown: UUID? = nil, today: Day) -> ListContent {
        guard let focus = sections.first(where: { $0.kind == .focus }), focus.todos.contains(where: \.isOpen) else { return self }
        var c = self, rest = RestOfList(isOpen: isOpen)
        for t in sections where t.kind != .focus { for t in t.todos where t.isOpen && (isOpen || t.id != shown) {
            rest.count += 1
            if t.needsMe { rest.needMe += 1 }
            if let d = t.deadline, d <= today { if d < today { rest.late += 1 } else { rest.due += 1 } }
        } }
        guard rest.count > 0 else { return self }
        c.rest = rest
        // The line takes the place of Also Today.
        for i in c.sections.indices where c.sections[i].kind == .plain { c.sections[i].title = nil }
        if !isOpen {
            for i in c.sections.indices where c.sections[i].kind != .focus { c.sections[i].todos.removeAll { $0.id != shown } }
            c.sections.removeAll { $0.kind != .focus && $0.todos.isEmpty }
        }
        return c
    }

    /// The Logbook with only the last few that agents finished and a line for the others, so that my own stay near. When `isOpen`,
    /// all of them, with the line after them.
    /// - Parameter shown: the to-do open as a card, which stays.
    func foldingFinishedByAgents(isOpen: Bool, keeping shown: UUID? = nil, to most: Int = 5) -> ListContent {
        guard let i = sections.firstIndex(where: { $0.kind == .finishedByAgents }) else { return self }
        let todos = sections[i].todos, older = todos.dropFirst(most).filter { isOpen || $0.id != shown }
        guard !older.isEmpty else { return self }
        var c = self
        c.rest = RestOfList(section: .finishedByAgents, count: older.count, isOpen: isOpen)
        if !isOpen { c.sections[i].todos = todos.prefix(most) + todos.dropFirst(most).filter { $0.id == shown } }
        return c
    }
}

public extension LibrarySnapshot {
    /// The contents of a list as Things would show it.
    /// - Parameters:
    ///   - keep: done to-dos that stay where they were for now, so a checked item doesn't vanish under the pointer.
    ///   - completedSince: likewise keeps every to-do completed or canceled at or after this time. A window sets it,
    ///     so its own checks and those made elsewhere while it shows the list stay until it logs them (`ListSession`).
    ///   - groupsToday: Today's to-dos under their project or area rather than in one run, as Things' "Group to-dos in
    ///     the Today list by project or area" does. Focus and This Evening each stay one section.
    func list(_ id: ListID, today: Day, calendar: Calendar = .current, keep: Set<UUID> = [],
              completedSince: Date? = nil, groupsToday: Bool = false) -> ListContent {
        let visible = { (t: Todo) in
            t.isOpen || keep.contains(t.id)
                || (t.isDone && completedSince.map { since in t.completedAt.map { $0 >= since } ?? false } ?? false)
        }
        let suggested = todos.filter { $0.state == .suggested }
        switch id {
        case .inbox:
            let items = todos.filter { visible($0) && $0.inInbox }
            return ListContent(sections: [ListSection(kind: .plain, title: nil, todos: items)], suggested: [], projects: [])

        case .today:
            let items = todos.filter { t in
                // A deadline brings a to-do into Today whatever its When, as in Things. One that needs me is there until it
                // doesn't, whatever its date or its project's. What an agent finished doesn't stay, as what I check does.
                visible(t) && !t.isFinishedByAgent && (t.needsMe || !parentHidden(t, today: today)
                    && ((t.when.map { $0 <= today } ?? false) || (t.deadline.map { $0 <= today } ?? false)))
            }.sorted(by: todayOrder)
            let focus = items.filter(\.focus)
            let day = items.filter { !$0.focus && !$0.evening }
            let evening = items.filter { !$0.focus && $0.evening }
            var sections = groupsToday ? todayGroups(day) : [ListSection(kind: .plain, title: nil, todos: day)]
            if !focus.isEmpty {
                // Under a title of its own, so that it doesn't run on from them.
                if !sections[0].todos.isEmpty { sections[0].title = "Also Today" }
                sections.insert(ListSection(kind: .focus, title: "Focus", todos: focus), at: 0)
            }
            if !evening.isEmpty { sections.append(ListSection(kind: .evening, title: "This Evening", todos: evening)) }
            return ListContent(sections: sections, suggested: suggested.filter { isForToday($0, today, calendar) }, projects: [])

        case .upcoming:
            // A to-do shows on its When day; one with no future When but a deadline ahead shows on its deadline day,
            // as in Things. Never both.
            let items = todos.filter { t in visible(t) && !parentHidden(t, today: today) && upcomingDay(t, today: today) != nil }
            let byDay = Dictionary(grouping: items) { upcomingDay($0, today: today)! }
            var sections: [ListSection] = []
            // The next seven days each get a section, even empty, as in Things; later dates group by month.
            for offset in 1...7 {
                let d = today.adding(days: offset, calendar: calendar)
                sections.append(ListSection(kind: .day(d), title: nil, todos: (byDay[d] ?? []).sorted(by: todayOrder)))
            }
            let horizon = today.adding(days: 7, calendar: calendar)
            // Within a day, Upcoming's own order, the one dragging there writes.
            let later = items.map { ($0, upcomingDay($0, today: today)!) }.filter { $0.1 > horizon }
                .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : todayOrder($0.0, $1.0) }
            let fmt = DateFormatter()
            fmt.calendar = calendar
            fmt.timeZone = calendar.timeZone
            for (key, group) in Dictionary(grouping: later, by: { "\($0.1.year)-\(String(format: "%02d", $0.1.month))" })
                .sorted(by: { $0.key < $1.key }) {
                let first = group[0].1
                fmt.dateFormat = first.year == today.year ? "LLLL" : "LLLL yyyy"
                sections.append(ListSection(kind: .later(key), title: fmt.string(from: first.date(calendar: calendar)), todos: group.map(\.0)))
            }
            return ListContent(sections: sections, suggested: [], projects: [])

        case .anytime:
            let items = todos.filter { t in
                visible(t) && !parentHidden(t, today: today) && (t.when.map { $0 <= today } ?? true)
                    && !(t.inInbox && t.when == nil)   // not looked at yet
            }
            return grouped(items, emptyFirst: true)

        case .logbook:
            let done = todos.filter(\.isDone).sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
            let agents = done.filter(\.isFinishedByAgent)
            let byDay = Dictionary(grouping: done.filter { !$0.isFinishedByAgent }) { Day($0.completedAt ?? .distantPast, calendar: calendar) }
            var sections = byDay.keys.sorted(by: >).map { ListSection(kind: .day($0), title: nil, todos: byDay[$0]!) }
            if !agents.isEmpty { sections.insert(ListSection(kind: .finishedByAgents, title: "Finished by Agents", todos: agents), at: 0) }
            return ListContent(sections: sections, suggested: [], projects: [])

        case .trash, .notes, .handwritten, .journal, .areaNotes, .areaBlog, .folder:
            // Notes aren't to-dos: `notes(in:)`.
            return ListContent(sections: [], suggested: [], projects: [])

        case .deadlines:
            return deadlines(todos.filter { visible($0) && $0.deadline != nil }, today: today, calendar: calendar)

        case .repeating:
            // Each series' current instance carries its rule; the next to come first, undated ones last.
            let items = todos.filter { visible($0) && $0.isRepeating }.sorted { a, b in
                switch (a.when, b.when) {
                case let (x?, y?) where x != y: x < y
                case (.some, nil): true
                case (nil, .some): false
                default: byKey(\.sortKey, \.id)(a, b)
                }
            }
            return ListContent(sections: [ListSection(kind: .plain, title: nil, todos: items)], suggested: [], projects: [])

        case .allProjects:
            // Its rows are projects, not to-dos: `projectGroups(today:)`.
            return ListContent(sections: [], suggested: [], projects: [])

        case .project(let pid):
            let mine = todos.filter { visible($0) && projectID(of: $0) == pid }
            // As in Things, to-dos scheduled for later stay in place under their heading, showing their date, and
            // "Hide later items" hides them there.
            var sections = [ListSection(kind: .plain, title: nil, todos: mine.filter { $0.heading == nil })]
            for h in headings where h.project == pid && !h.archived {
                sections.append(ListSection(kind: .heading(h.id), title: h.title, todos: mine.filter { $0.heading == h.id }))
            }
            return ListContent(sections: sections, suggested: [], projects: [])

        case .area(let aid):
            let items = todos.filter { visible($0) && $0.area == aid && $0.project == nil && $0.heading == nil }
            return ListContent(sections: [ListSection(kind: .plain, title: nil, todos: items)], suggested: [],
                               projects: projects.filter { $0.area == aid && $0.isOpen })

        case .areaTodos(let aid):
            var sections = [ListSection(kind: .plain, title: nil, todos: todos.filter { visible($0) && $0.area == aid && projectID(of: $0) == nil })]
            let byProject = Dictionary(grouping: todos.filter { visible($0) && projectID(of: $0) != nil }) { projectID(of: $0)! }
            for p in projects where p.area == aid && p.isOpen {
                if let mine = byProject[p.id] { sections.append(ListSection(kind: .project(p.id), title: p.title, todos: inHeadingOrder(mine, of: p.id), area: aid)) }
            }
            return ListContent(sections: sections, suggested: [], projects: [])
        }
    }

    /// A project's to-dos in one run, as they'd come under its headings.
    private func inHeadingOrder(_ todos: [Todo], of project: UUID) -> [Todo] {
        let order = Dictionary(uniqueKeysWithValues: headings.filter { $0.project == project && !$0.archived }.enumerated().map { ($1.id, $0 + 1) })
        return todos.enumerated().sorted { a, b in
            let x = a.element.heading.flatMap { order[$0] } ?? 0, y = b.element.heading.flatMap { order[$0] } ?? 0
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
    }

    /// Deadlines, as Things lists them: by deadline, those due today or overdue under Today, the rest by month
    /// (with the year once it isn't this one).
    private func deadlines(_ items: [Todo], today: Day, calendar: Calendar) -> ListContent {
        let sorted = items.sorted { a, b in a.deadline! != b.deadline! ? a.deadline! < b.deadline! : todayOrder(a, b) }
        var sections: [ListSection] = []
        let due = sorted.filter { $0.deadline! <= today }
        if !due.isEmpty { sections.append(ListSection(kind: ListSection.deadlinesToday, title: "Today", todos: due)) }
        let fmt = DateFormatter()
        fmt.calendar = calendar
        fmt.timeZone = calendar.timeZone
        for t in sorted where t.deadline! > today {
            let d = t.deadline!
            let key = "\(d.year)-\(String(format: "%02d", d.month))"
            if sections.last?.kind == .later(key) {
                sections[sections.count - 1].todos.append(t)
            } else {
                fmt.dateFormat = d.year == today.year ? "LLLL" : "LLLL yyyy"
                sections.append(ListSection(kind: .later(key), title: fmt.string(from: d.date(calendar: calendar)), todos: [t]))
            }
        }
        return ListContent(sections: sections, suggested: [], projects: [])
    }

    /// The day a to-do shows on in Upcoming: its When if that's after today, otherwise its deadline if that is.
    func upcomingDay(_ t: Todo, today: Day) -> Day? {
        if let w = t.when, w > today { return w }
        if let d = t.deadline, d > today { return d }
        return nil
    }

    /// A project's completed and canceled to-dos, most recent first, for its "Show N logged items".
    func logged(inProject id: UUID) -> [Todo] {
        todos.filter { $0.isDone && projectID(of: $0) == id }
            .sorted { ($0.completedAt ?? .distantPast, $1.id.uuidString) > ($1.completedAt ?? .distantPast, $0.id.uuidString) }
    }

    /// A project's open to-dos scheduled for after today, by date, for "Hide later items". The project list shows
    /// them in place under their headings.
    func later(inProject id: UUID, today: Day) -> [Todo] {
        todos.filter { $0.isOpen && projectID(of: $0) == id && ($0.when.map { $0 > today } ?? false) }
            .sorted { $0.when! != $1.when! ? $0.when! < $1.when! : byKey(\.sortKey, \.id)($0, $1) }
    }

    /// Open to-dos in a project, for its progress ring.
    func progress(of project: UUID) -> (done: Int, total: Int) {
        let mine = todos.filter { projectID(of: $0) == project && $0.state != .suggested && $0.state != .dismissed }
        return (mine.filter(\.isDone).count, mine.count)
    }

    /// How many things a sidebar list shows as its count: Inbox, notes included, and Today, as in Things.
    func badge(_ id: ListID, today: Day) -> Int {
        switch id {
        case .inbox: list(id, today: today).count + noteCount(in: id)
        case .today: list(id, today: today).count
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

    /// The section a to-do shows in when Today is grouped: its project, its area when it has no project, or neither.
    /// One whose project or area is gone falls back to the next, so it still shows.
    func todayGroup(of t: Todo) -> ListSection.Kind {
        if let p = project(projectID(of: t)) { return .project(p.id) }
        if let a = area(t.area) { return .area(a.id) }
        return .plain
    }

    /// Today grouped, in sidebar order: loose to-dos (always there, maybe empty, for new ones), projects in no area,
    /// then each area followed by its projects. Only groups with to-dos show, and each keeps the order given.
    private func todayGroups(_ items: [Todo]) -> [ListSection] {
        let groups = Dictionary(grouping: items, by: todayGroup(of:))
        func sections(in area: UUID?) -> [ListSection] {
            projects.filter { self.area($0.area)?.id == area }.compactMap { p in
                groups[.project(p.id)].map { ListSection(kind: .project(p.id), title: p.title, todos: $0, area: area) }
            }
        }
        var out = [ListSection(kind: .plain, title: nil, todos: groups[.plain] ?? [])] + sections(in: nil)
        for a in areas {
            if let mine = groups[.area(a.id)] { out.append(ListSection(kind: .area(a.id), title: a.title, todos: mine)) }
            out += sections(in: a.id)
        }
        return out
    }

    /// Anytime, in sidebar order as Things shows them: loose to-dos, then projects in no area, then each
    /// area with its own to-dos followed by its projects. An area's section is there, maybe empty, whenever one of
    /// its projects has to-dos, so the projects show under it; each of those sections carries the area.
    private func grouped(_ items: [Todo], emptyFirst: Bool) -> ListContent {
        var sections: [ListSection] = []
        let byProject = Dictionary(grouping: items.filter { projectID(of: $0) != nil }) { projectID(of: $0)! }
        func projectSections(in area: UUID?) -> [ListSection] {
            // A project whose area is gone shows with those in no area rather than nowhere.
            projects.filter { (self.area($0.area)?.id) == area }.compactMap { p in
                byProject[p.id].map { ListSection(kind: .project(p.id), title: p.title, todos: $0, area: area) }
            }
        }
        let loose = items.filter { projectID(of: $0) == nil && area($0.area) == nil }
        if !loose.isEmpty { sections.append(ListSection(kind: .plain, title: nil, todos: loose)) }
        sections += projectSections(in: nil)
        for a in areas {
            let inArea = items.filter { $0.area == a.id && projectID(of: $0) == nil }
            let mine = projectSections(in: a.id)
            if !inArea.isEmpty || !mine.isEmpty { sections.append(ListSection(kind: .area(a.id), title: a.title, todos: inArea)) }
            sections += mine
        }
        return ListContent(sections: sections, suggested: [], projects: [])
    }
}
