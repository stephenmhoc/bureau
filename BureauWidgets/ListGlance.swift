import BureauKit
import Foundation

/// What a widget shows of a list at one moment. Worked out ahead for each time it will change on its own (a reminder
/// passing, midnight), so the widget is right without anyone waking it.
nonisolated struct ListGlance: Equatable, Sendable {
    struct Item: Identifiable, Equatable, Sendable {
        var id: UUID
        var title: String
        var isDone = false
        /// Today's reminder still to come: "10:30am".
        var time: String?
        /// Its day, in Upcoming.
        var day: String?
        /// "today", "2 days left".
        var deadline: String?
        /// Due today or overdue.
        var isDue = false
        /// Set on the first to-do of a section with a title: This Evening, a heading, a project.
        var section: String?
        var startsEvening = false
        var startsFocus = false
    }

    var list: ListID
    var name: String
    /// Open to-dos in it.
    var count = 0
    var items: [Item] = []
    /// The next reminder today, for the Lock Screen: "Next, 10:30am".
    var next: Item?

    /// More than any widget shows.
    static let most = 24

    /// To-dos done at or after `keeping` stay for the moment, checked, so a tap by mistake can be taken back.
    init(_ list: ListID, name: String, in s: LibrarySnapshot, at now: Date, keeping: Date? = nil, calendar: Calendar = .current) {
        let today = Day(now, calendar: calendar)
        let content = s.list(list, today: today, calendar: calendar, completedSince: keeping)
        self.list = list
        self.name = name
        count = content.sections.reduce(0) { $0 + $1.todos.count(where: \.isOpen) }

        func item(_ t: Todo) -> Item {
            var i = Item(id: t.id, title: t.title.isEmpty ? "New To-Do" : t.title, isDone: t.isDone)
            if let r = t.reminder, r > now, Day(r, calendar: calendar) == today { i.time = DayText.time(r) }
            if let d = t.deadline {
                i.deadline = DayText.deadlineRelative(d, today: today, calendar: calendar)
                i.isDue = d <= today
            }
            return i
        }
        for section in content.sections {
            for (n, t) in section.todos.enumerated() where items.count < Self.most {
                var i = item(t)
                if n == 0 {
                    (i.startsEvening, i.startsFocus) = (section.kind == .evening, section.kind == .focus)
                    i.section = switch section.kind {
                    case .day, .later: nil
                    default: section.title
                    }
                }
                if list == .upcoming, let day = t.when.flatMap({ $0 > today ? $0 : nil }) ?? t.deadline {
                    i.day = DayText.deadline(day, today: today, calendar: calendar)
                    if t.when == nil || t.when! <= today { i.deadline = nil }
                }
                items.append(i)
            }
        }
        next = content.allTodos.filter { t in t.isOpen && (t.reminder.map { $0 > now && Day($0, calendar: calendar) == today } ?? false) }
            .min { $0.reminder! < $1.reminder! }.map(item)
    }

    /// When the list will look different without anything being changed: reminders passing, and two midnights.
    static func changes(in s: LibrarySnapshot, after now: Date, calendar: Calendar = .current) -> [Date] {
        let today = Day(now, calendar: calendar)
        let midnights = (1...2).map { today.adding(days: $0, calendar: calendar).date(calendar: calendar) }
        let reminders = Set(s.todos.compactMap { t in t.isOpen ? t.reminder : nil }.filter { $0 > now && $0 < midnights[1] })
        return Set(reminders.sorted().prefix(20)).union(midnights).sorted()
    }
}

nonisolated extension ListGlance {
    /// For the widget gallery and while loading: nothing of mine.
    static let sample: ListGlance = {
        var g = ListGlance(.today, name: "Today", in: LibrarySnapshot(), at: .now)
        g.items = [Item(id: UUID(), title: "Water the plants"), Item(id: UUID(), title: "Renew passport", deadline: "today", isDue: true),
                   Item(id: UUID(), title: "Finish the post"), Item(id: UUID(), title: "Book the train"),
                   Item(id: UUID(), title: "Call Mom", section: "This Evening", startsEvening: true)]
        g.count = g.items.count
        return g
    }()
}
