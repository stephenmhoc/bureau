import BureauKit
import Foundation

/// Short date words for badges and headers, matching the When picker's labels.
enum DayText {
    /// "Today", "Tomorrow", "Friday", "Fri 9 Jan".
    static func when(_ day: Day, evening: Bool = false, today: Day, calendar: Calendar) -> String {
        WhenParser.label(ParsedWhen(day, evening: evening), today: today, calendar: calendar)
    }

    /// A deadline badge: "3 days left", "today", "2 days ago".
    static func deadline(_ day: Day, today: Day, calendar: Calendar) -> String {
        let n = today.days(until: day, calendar: calendar)
        switch n {
        case 0: return "today"
        case 1: return "tomorrow"
        case 2...14: return "\(n) days left"
        case -1: return "yesterday"
        case ..<0: return "\(-n) days ago"
        default: return when(day, today: today, calendar: calendar)
        }
    }

    /// A Logbook day header: "Today", "Yesterday", "Thursday 17 December".
    static func logbook(_ day: Day, today: Day, calendar: Calendar) -> String {
        let n = day.days(until: today, calendar: calendar)
        if n == 0 { return "Today" }
        if n == 1 { return "Yesterday" }
        let f = DateFormatter()
        f.calendar = calendar
        f.setLocalizedDateFormatFromTemplate(day.year == today.year ? "EEEEdMMMM" : "EEEEdMMMMyyyy")
        return f.string(from: day.date(calendar: calendar))
    }

    /// An Upcoming header's words beside its big day number: "Tomorrow", "Wednesday".
    static func upcomingWeekday(_ day: Day, today: Day, calendar: Calendar) -> String {
        if today.days(until: day, calendar: calendar) == 1 { return "Tomorrow" }
        let f = DateFormatter()
        f.calendar = calendar
        f.setLocalizedDateFormatFromTemplate("EEEE")
        return f.string(from: day.date(calendar: calendar))
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}
