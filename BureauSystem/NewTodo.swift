import BureauCore
import BureauKit
import Foundation

/// A to-do to make, from Siri, Shortcuts or the share sheet.
nonisolated struct NewTodo: Equatable, Sendable {
    var title: String
    var notes = ""
    var list: ListID = .inbox
    var when: WhenChoice?
    var reminder: TimeOfDay?
    var deadline: Day?
    var tags: [String] = []

    /// Reads a line as Quick Entry does: "Call Priya #Offsite tomorrow 6pm".
    init(line: String, in snapshot: LibrarySnapshot, today: Day, calendar: Calendar) {
        // Titles may run over several lines when they come from another app.
        let line = line.split(whereSeparator: \.isNewline).joined(separator: " ")
        let projects = snapshot.projects.filter(\.isOpen)
        let entry = QuickEntryParser.parse(line, containers: projects.map(\.title) + snapshot.areas.map(\.title),
                                           tags: Array(Set(snapshot.todos.flatMap(\.tags))), today: today, calendar: calendar)
        title = entry.title
        deadline = entry.deadline
        tags = entry.tags
        reminder = entry.when?.reminder
        when = entry.when.map { w in
            switch w.when {
            case .day(let d): .day(d, evening: w.evening)
            case .someday: .someday
            }
        }
        if let name = entry.container {
            if let p = projects.first(where: { $0.title == name }) { list = .project(p.id) }
            else if let a = snapshot.areas.first(where: { $0.title == name }) { list = .area(a.id) }
        }
    }

    init(title: String, notes: String = "", list: ListID = .inbox, when: WhenChoice? = nil, tags: [String] = []) {
        self.title = title
        self.notes = notes
        self.list = list
        self.when = when
        self.tags = tags
    }

    /// Makes it, at the end of its list.
    @MainActor func add(to library: Library) throws -> UUID {
        let s = library.snapshot, today = library.today
        var fields: Fields = [:]
        if !notes.isEmpty { fields["notes"] = .string(notes) }
        if !tags.isEmpty { fields["tags"] = .array(tags.map { .string($0) }) }
        if let deadline { fields["deadline"] = .string(deadline.description) }

        var when = when
        let placement: TodoPlacement
        switch list {
        case .project(let id):
            guard s.project(id) != nil else { throw ReplicaFailure.notFound }
            placement = .project(id)
        case .area(let id):
            guard s.area(id) != nil else { throw ReplicaFailure.notFound }
            placement = .area(id)
        case .today:
            // A When of its own says more than the list does.
            if when == nil { when = .day(today) }
            placement = .inbox
        case .someday:
            if when == nil { when = .someday }
            placement = .inbox
        case .anytime:
            if when == nil { when = .anytime }
            placement = .inbox
        default: placement = .inbox
        }
        switch when {
        case nil: break
        case .anytime: fields["when"] = "anytime"
        case .someday: fields["when"] = "someday"
        case .day(let d, let evening):
            fields["when"] = .string(d.description)
            if evening { fields["evening"] = true }
            if d <= today { fields["todayKey"] = .string(Self.endOfToday(library)) }
            if let r = reminder, let at = library.calendar.date(bySettingHour: r.hour, minute: r.minute, second: 0, of: d.date(calendar: library.calendar)) {
                fields["reminder"] = .string(at.ISO8601Format())
            }
        }
        guard let id = library.addTodo(title, at: placement, fields: fields) else { throw ReplicaFailure.notSaved }
        return id
    }

    @MainActor private static func endOfToday(_ library: Library) -> String {
        let last = library.list(.today).allTodos.compactMap(\.todayKey).filter { !$0.isEmpty }.max()
        return (try? SortKey.between(last, nil)) ?? "V"
    }
}
