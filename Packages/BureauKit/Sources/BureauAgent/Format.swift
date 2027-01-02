import BureauCore
import BureauKit
import Foundation

// MARK: JSON

/// A project, area or heading a to-do is in.
public struct RefJSON: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
}

/// A to-do in `--json` output. Every key is always present; missing values are `null`.
public struct TodoJSON: Codable, Equatable, Sendable {
    public var id: String
    public var shortId: String
    public var title: String
    public var notes: String
    /// open, completed, canceled, suggested or dismissed.
    public var state: String
    /// `YYYY-MM-DD`, `anytime`, or null for none.
    public var when: String?
    public var evening: Bool
    public var focus: Bool
    public var deadline: String?
    /// ISO 8601.
    public var reminder: String?
    /// In words, such as "Weekly on Mon"; null when it doesn't.
    public var repeats: String?
    public var project: RefJSON?
    public var area: RefJSON?
    public var heading: RefJSON?
    public var tags: [String]
    public var needsYou: Bool
    /// `user/<device>`, `agent/<name>/<session>` or `system/<job>`.
    public var createdBy: String
    public var completedAt: String?
    /// Who finished or canceled it, written as `createdBy` is.
    public var completedBy: String?

    public init(_ t: Todo, in s: LibrarySnapshot) {
        id = ShortID.full(t.id)
        shortId = ShortID.of(t.id)
        title = t.title
        notes = t.notes
        state = t.state.rawValue
        when = t.when?.description
        evening = t.evening
        focus = t.focus
        deadline = t.deadline?.description
        reminder = t.reminder.map { ISO8601DateFormatter().string(from: $0) }
        repeats = t.isRepeating ? t.rule?.summary ?? "Repeats" : nil
        let pid = s.projectID(of: t)
        project = s.project(pid).map { RefJSON(id: ShortID.full($0.id), title: $0.title) }
        area = s.area(s.areaID(of: t)).map { RefJSON(id: ShortID.full($0.id), title: $0.title) }
        heading = s.heading(t.heading).map { RefJSON(id: ShortID.full($0.id), title: $0.title) }
        tags = t.tags
        needsYou = t.needsYou
        createdBy = t.createdBy.description
        completedAt = t.completedAt.map { ISO8601DateFormatter().string(from: $0) }
        completedBy = t.completedBy?.description
    }

    enum CodingKeys: String, CodingKey {
        case id, shortId, title, notes, state, when, evening, focus, deadline, reminder, repeats, project, area, heading, tags, needsYou, createdBy, completedAt, completedBy
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(shortId, forKey: .shortId)
        try c.encode(title, forKey: .title)
        try c.encode(notes, forKey: .notes)
        try c.encode(state, forKey: .state)
        try c.encode(when, forKey: .when)
        try c.encode(evening, forKey: .evening)
        try c.encode(focus, forKey: .focus)
        try c.encode(deadline, forKey: .deadline)
        try c.encode(reminder, forKey: .reminder)
        try c.encode(repeats, forKey: .repeats)
        try c.encode(project, forKey: .project)
        try c.encode(area, forKey: .area)
        try c.encode(heading, forKey: .heading)
        try c.encode(tags, forKey: .tags)
        try c.encode(needsYou, forKey: .needsYou)
        try c.encode(createdBy, forKey: .createdBy)
        try c.encode(completedAt, forKey: .completedAt)
        try c.encode(completedBy, forKey: .completedBy)
    }
}

/// One section of a list.
public struct SectionJSON: Codable, Equatable, Sendable {
    /// plain, focus, evening, heading, day, project, area, later or agents (what they finished, in the Logbook).
    public var kind: String
    public var title: String?
    /// The heading, project or area's id.
    public var id: String?
    /// The day, for Upcoming and the Logbook.
    public var day: String?
    public var todos: [TodoJSON]

    enum CodingKeys: String, CodingKey { case kind, title, id, day, todos }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(title, forKey: .title)
        try c.encode(id, forKey: .id)
        try c.encode(day, forKey: .day)
        try c.encode(todos, forKey: .todos)
    }
}

public struct ProjectJSON: Codable, Equatable, Sendable {
    public var id: String
    public var shortId: String
    public var title: String
}

/// `bureau list` and `bureau today`.
public struct ListJSON: Codable, Equatable, Sendable {
    /// inbox, today, upcoming, anytime, logbook, project or area.
    public var list: String
    /// The project or area's id and title.
    public var id: String?
    public var title: String
    public var today: String
    public var sections: [SectionJSON]
    /// Projects shown as rows (an area).
    public var projects: [ProjectJSON]
    /// Agent to-dos waiting for me (Today only).
    public var suggested: [TodoJSON]

    enum CodingKeys: String, CodingKey { case list, id, title, today, sections, projects, suggested }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(list, forKey: .list)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(today, forKey: .today)
        try c.encode(sections, forKey: .sections)
        try c.encode(projects, forKey: .projects)
        try c.encode(suggested, forKey: .suggested)
    }
}

public enum JSONOutput {
    public static func string<T: Encodable>(_ value: T) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? e.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: Lists

/// A list ready to print, in either form.
public struct RenderedList {
    public var json: ListJSON
    public var text: String
}

public struct Printer {
    public var snapshot: LibrarySnapshot
    public var today: Day
    public var calendar: Calendar

    public init(snapshot: LibrarySnapshot, today: Day, calendar: Calendar) {
        self.snapshot = snapshot
        self.today = today
        self.calendar = calendar
    }

    /// What a line leaves out because the list already says it.
    public struct Context: Sendable {
        public var hidesToday = false
        public var hidesProject: UUID?
        public var hidesArea: UUID?
        public var hidesWhen = false
        public var hidesFocus = false
        public init(hidesToday: Bool = false, hidesProject: UUID? = nil, hidesArea: UUID? = nil, hidesWhen: Bool = false) {
            self.hidesToday = hidesToday
            self.hidesProject = hidesProject
            self.hidesArea = hidesArea
            self.hidesWhen = hidesWhen
        }
    }

    public func box(_ t: Todo) -> String {
        switch t.state {
        case .open: "[ ]"
        case .completed: "[x]"
        case .canceled: "[-]"
        case .suggested: "[?]"
        case .dismissed: "[~]"
        }
    }

    /// `[ ] 0193a1b2  Title  (Tomorrow at 9:00 AM · due Fri · Personal · @errand)`
    public func line(_ t: Todo, _ context: Context = Context()) -> String {
        var details: [String] = []
        if t.isDone {
            // The Logbook date says when; the plan no longer matters.
        } else if context.hidesWhen {
            if let r = t.reminder { details.append("at " + TimeOfDay(hour: calendar.component(.hour, from: r), minute: calendar.component(.minute, from: r)).label) }
        } else {
            if let w = t.when {
                let isToday = w <= today
                let reminderTime = t.reminder.map { TimeOfDay(hour: calendar.component(.hour, from: $0), minute: calendar.component(.minute, from: $0)) }
                if isToday && context.hidesToday {
                    if let r = reminderTime { details.append("at " + r.label) }
                } else {
                    let day = w < today ? today : w
                    details.append(WhenParser.label(ParsedWhen(day, evening: t.evening, reminder: reminderTime), today: today, calendar: calendar))
                }
            }
        }
        if let d = t.deadline { details.append("due " + deadlineText(d)) }
        if t.isRepeating, !t.isDone { details.append(t.rule?.summary ?? "Repeats") }
        let pid = snapshot.projectID(of: t)
        if let p = snapshot.project(pid), p.id != context.hidesProject {
            details.append(p.title + (snapshot.heading(t.heading).map { " › " + $0.title } ?? ""))
        } else if pid == nil, let a = snapshot.area(t.area), a.id != context.hidesArea {
            details.append(a.title)
        }
        details += t.tags.map { "@" + $0 }
        if let agent = t.agentName { details.append("from " + agent) }
        if t.focus, !t.isDone, !context.hidesFocus { details.append("focus") }
        if t.needsYou { details.append("needs you") }
        if t.isDone, let c = t.completedAt {
            details.append((t.state == .canceled ? "canceled " : "done ") + WhenParser.label(ParsedWhen(Day(c, calendar: calendar)), today: today, calendar: calendar)
                + (t.isFinishedByAgent ? t.completedBy?.agentName.map { " by " + $0 } ?? "" : ""))
        }
        var s = "\(box(t)) \(ShortID.of(t.id))  \(t.title.isEmpty ? "(untitled)" : t.title)"
        if !details.isEmpty { s += "  (" + details.joined(separator: " · ") + ")" }
        return s
    }

    /// "today", "tomorrow", "Fri", "in 9 days", "2 days ago".
    public func deadlineText(_ d: Day) -> String {
        let n = today.days(until: d, calendar: calendar)
        switch n {
        case 0: return "today"
        case 1: return "tomorrow"
        case -1: return "yesterday"
        case ..<0: return "\(-n) days ago"
        default: return WhenParser.label(ParsedWhen(d), today: today, calendar: calendar)
        }
    }

    public func json(_ t: Todo) -> TodoJSON { TodoJSON(t, in: snapshot) }

    public func title(of target: ListTarget) -> String {
        switch target {
        case .builtin(let id):
            switch id {
            case .inbox: "Inbox"
            case .today: "Today"
            case .upcoming: "Upcoming"
            case .anytime: "Anytime"
            case .logbook: "Logbook"
            case .trash: "Trash"
            case .allProjects: "All Projects"
            case .deadlines: "Deadlines"
            case .repeating: "Repeating"
            case .notes: "All Notes"
            case .handwritten: "Handwritten"
            case .journal: "Agent Notes"
            case .project(let p): snapshot.project(p)?.title ?? "Project"
            case .area(let a), .areaTodos(let a), .areaNotes(let a), .areaBlog(let a): snapshot.area(a)?.title ?? "Area"
            case .folder(let f): snapshot.folder(f)?.title ?? "Folder"
            }
        case .project(let p): p.title
        case .area(let a): a.title
        case .folder(let f): f.title
        }
    }

    private func kindName(_ target: ListTarget) -> String {
        switch target {
        case .project: "project"
        case .area: "area"
        case .folder: "folder"
        case .builtin(let id):
            switch id {
            case .inbox: "inbox"
            case .today: "today"
            case .upcoming: "upcoming"
            case .anytime: "anytime"
            case .logbook: "logbook"
            case .trash: "trash"
            case .allProjects: "all-projects"
            case .deadlines: "deadlines"
            case .repeating: "repeating"
            case .notes: "notes"
            case .handwritten: "handwritten"
            case .journal: "journal"
            case .project: "project"
            case .area, .areaTodos, .areaNotes, .areaBlog: "area"
            case .folder: "folder"
            }
        }
    }

    /// A list's contents. Empty sections are left out of both forms. `limit` caps the number of to-dos (the Logbook).
    public func render(_ target: ListTarget, _ content: ListContent, limit: Int? = nil) -> RenderedList {
        var remaining = limit ?? Int.max
        var sections: [(ListSection, [Todo])] = []
        let shown = target == .builtin(.logbook) ? content.finishedLast(remaining) : content
        for section in shown.sections where !section.todos.isEmpty && remaining > 0 {
            let todos = Array(section.todos.prefix(remaining))
            remaining -= todos.count
            sections.append((section, todos))
        }
        let isToday = target == .builtin(.today)
        let isUpcoming = target == .builtin(.upcoming)
        var context = Context(hidesToday: isToday)
        if case .project(let p) = target { context.hidesProject = p.id }
        if case .area(let a) = target { context.hidesArea = a.id }

        var result = ListJSON(list: kindName(target), id: nil, title: title(of: target), today: today.description,
                            sections: [], projects: content.projects.map { ProjectJSON(id: ShortID.full($0.id), shortId: ShortID.of($0.id), title: $0.title) },
                            suggested: content.suggested.map(json))
        switch target {
        case .project(let p): result.id = ShortID.full(p.id)
        case .area(let a): result.id = ShortID.full(a.id)
        case .folder(let f): result.id = ShortID.full(f.id)
        case .builtin: break
        }

        var lines: [String] = [header(target)]
        for (section, todos) in sections {
            var sj = SectionJSON(kind: "plain", title: section.title, id: nil, day: nil, todos: todos.map(json))
            var heading: String? = section.title
            var ctx = context
            switch section.kind {
            case .plain: break
            case .focus: sj.kind = "focus"; ctx.hidesFocus = true
            case .evening: sj.kind = "evening"
            case .heading(let h): sj.kind = "heading"; sj.id = ShortID.full(h)
            case .project(let p):
                sj.kind = "project"; sj.id = ShortID.full(p); ctx.hidesProject = p
            case .area(let a):
                sj.kind = "area"; sj.id = ShortID.full(a); ctx.hidesArea = a
            case .day(let d):
                sj.kind = "day"; sj.day = d.description
                let label = target == .builtin(.logbook) ? logbookLabel(d) : WhenParser.label(ParsedWhen(d), today: today, calendar: calendar)
                heading = label
                sj.title = sj.title ?? label
                if isUpcoming || target == .builtin(.logbook) { ctx.hidesWhen = true }
            case .later(let key): sj.kind = "later"; sj.id = key
            case .finishedByAgents: sj.kind = "agents"
            }
            result.sections.append(sj)
            if let heading {
                lines.append("")
                lines.append(heading)
            }
            lines += todos.map { "  " + line($0, ctx) }
        }
        if sections.isEmpty { lines.append("  Nothing here.") }
        if !content.projects.isEmpty {
            lines.append("")
            lines.append("Projects")
            lines += content.projects.map { "  \(ShortID.of($0.id))  \($0.title)" }
        }
        if isToday, !content.suggested.isEmpty {
            lines.append("")
            lines.append("Suggested by agents (\(content.suggested.count))")
            lines += content.suggested.map { "  " + line($0, Context(hidesToday: true)) }
        }
        if let limit, content.count > limit {
            lines.append("")
            lines.append("… \(content.count - limit) more (use --limit)")
        }
        return RenderedList(json: result, text: lines.joined(separator: "\n"))
    }

    private func header(_ target: ListTarget) -> String {
        if target == .builtin(.today) {
            let f = DateFormatter()
            f.calendar = calendar
            f.locale = calendar.locale
            f.timeZone = calendar.timeZone
            f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
            return "Today · " + f.string(from: today.date(calendar: calendar))
        }
        return title(of: target)
    }

    private func logbookLabel(_ d: Day) -> String {
        let n = d.days(until: today, calendar: calendar)
        if n == 0 { return "Today" }
        if n == 1 { return "Yesterday" }
        return WhenParser.label(ParsedWhen(d), today: today, calendar: calendar)
    }

    /// Several to-dos, one per line, as `find` and an ambiguous `done` print them.
    public func lines(_ todos: [Todo]) -> String { todos.map { line($0) }.joined(separator: "\n") }
}
