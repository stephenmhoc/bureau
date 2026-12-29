import BureauKit
import Foundation

/// Short date words for badges and headers, matching the When picker's labels.
nonisolated enum DayText {
    /// "Today", "Tomorrow", "Friday", "Fri 9 Jan", and with a reminder "Today at 6pm".
    static func when(_ day: Day, evening: Bool = false, reminder: Date? = nil, today: Day, calendar: Calendar) -> String {
        WhenParser.label(ParsedWhen(day, evening: evening), today: today, calendar: calendar) + (reminder.map { " at " + time($0) } ?? "")
    }

    /// A typed When, with its time as the system writes times.
    static func when(_ when: ParsedWhen, today: Day, calendar: Calendar) -> String {
        guard let day = when.when.day else { return WhenParser.label(when, today: today, calendar: calendar) }
        let reminder = when.reminder.flatMap {
            calendar.date(bySettingHour: $0.hour, minute: $0.minute, second: 0, of: day.date(calendar: calendar))
        }
        return self.when(day, evening: when.evening, reminder: reminder, today: today, calendar: calendar)
    }

    /// When a note was last edited, on its row: a time today, a weekday this week, otherwise the date.
    static func edited(_ date: Date, today: Day, calendar: Calendar) -> String {
        let day = Day(date, calendar: calendar)
        return switch day.days(until: today, calendar: calendar) {
        case ...0: time(date)
        case 1: "Yesterday"
        case 2...6: date.formatted(.dateTime.weekday(.wide))
        default: date.formatted(day.year == today.year ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
        }
    }

    /// When a page was written, which is only ever a day.
    static func written(_ date: Date, today: Day, calendar: Calendar) -> String {
        Day(date, calendar: calendar) >= today ? "Today" : edited(date, today: today, calendar: calendar)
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
        // Not a `DateFormatter`, which takes a frame to make.
        return day.date(calendar: calendar).formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide))
    }

    /// A reminder time as the mockups write it: "10:30am", "6pm", or "18:00" when the system uses 24-hour time.
    static func time(_ date: Date, locale: Locale = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        switch locale.hourCycle {
        case .zeroToTwentyThree, .oneToTwentyFour: f.dateFormat = "HH:mm"
        default: f.dateFormat = Calendar.current.component(.minute, from: date) == 0 ? "ha" : "h:mma"
        }
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f.string(from: date)
    }
}
