import BureauKit
import Foundation

/// Short date words for badges and headers, matching the When picker's labels.
nonisolated enum DayText {
    /// "Today", "Tomorrow", "Friday", "Fri 9 Jan".
    static func when(_ day: Day, evening: Bool = false, today: Day, calendar: Calendar) -> String {
        WhenParser.label(ParsedWhen(day, evening: evening), today: today, calendar: calendar)
    }

    /// A deadline badge, as in the mockups: "Today", "Tomorrow", "Yesterday", a weekday within the week ("Fri"),
    /// otherwise the date ("Jan 9", with the year when it isn't this one).
    static func deadline(_ day: Day, today: Day, calendar: Calendar) -> String {
        let n = today.days(until: day, calendar: calendar)
        switch n {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        case 2...6: return format(day, "EEE", calendar)
        default: return format(day, day.year == today.year ? "MMMd" : "MMMdyyyy", calendar)
        }
    }

    /// A deadline on a row, as Things writes it: "today", "2 days left", "1 day ago".
    static func deadlineRelative(_ day: Day, today: Day, calendar: Calendar) -> String {
        let n = today.days(until: day, calendar: calendar)
        switch n {
        case 0: return "today"
        case 1...: return n == 1 ? "1 day left" : "\(n) days left"
        default: return n == -1 ? "1 day ago" : "\(-n) days ago"
        }
    }

    private static func format(_ day: Day, _ template: String, _ calendar: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: day.date(calendar: calendar))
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

    /// A reminder time as the mockups write it: "10:30am", "6pm".
    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.component(.minute, from: date) == 0 ? "ha" : "h:mma"
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f.string(from: date)
    }
}
