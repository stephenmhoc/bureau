import BureauCore
import Foundation

public enum RepeatUnit: String, Codable, Sendable, CaseIterable { case day, week, month, year }

/// "The 2nd Tuesday", "the last Friday" of a month.
public struct OrdinalWeekday: Hashable, Sendable, Codable {
    /// 1...5, or -1 for the last.
    public var ordinal: Int
    /// 1 is Sunday...7.
    public var weekday: Int

    public init(ordinal: Int, weekday: Int) {
        self.ordinal = ordinal
        self.weekday = weekday
    }
}

/// A Things-style repeating to-do, stored in the to-do's `repeat` field as a JSON object:
///
///     {"mode": "schedule", "interval": 2, "unit": "week", "weekdays": [2, 5], "reminder": "09:00",
///      "deadlineOffset": 3, "ends": {"after": 10}, "occurrence": 1}
///
/// Optional keys are omitted when nil; unknown keys are ignored when reading.
///
/// **Next dates.** After completion: the day it was completed plus `interval` units (months and years clamp, so
/// Jan 31 + 1 month is Feb 28 or 29). On a schedule: the first scheduled date strictly after both the current
/// instance's `when` and the day it was completed, so finishing early never repeats the same date, and finishing
/// late skips the dates already missed instead of creating them in the past (skipped dates don't count towards
/// `ends: .after`). The schedule is anchored on the current instance's `when` (or the completion day when it had
/// none): every `interval` days, the weeks counted from its week by `calendar.firstWeekday`, the months from its month.
///
/// **Month ends.** `monthDay` is kept on every copy, so the 31st falls on the last day of shorter months and goes
/// back to the 31st after: Jan 31 → Feb 28 (29) → Mar 31. `monthDay: -1` is always the last day. With neither
/// `monthDay` nor `ordinalWeekday`, a monthly or yearly schedule follows the current `when`'s day, and the first copy
/// a short month moves earlier gets that day as its `monthDay`, so the series goes back to it: Jan 31 → Feb 28 → Mar 31,
/// and Feb 29 → Feb 28 → … → Feb 29. A "5th Tuesday" skips months without one.
public struct RepeatRule: Hashable, Sendable, Codable {
    public enum Mode: String, Codable, Sendable { case afterCompletion, schedule }

    public enum Ends: Hashable, Sendable {
        /// After this many instances in all.
        case after(Int)
        /// No instance after this day.
        case on(Day)
    }

    public var mode: Mode
    /// Every N units, at least 1.
    public var interval: Int
    public var unit: RepeatUnit
    /// Schedule and week: 1 is Sunday...7. nil repeats on the current instance's weekday.
    public var weekdays: [Int]?
    /// Schedule and month: 1...31, or -1 for the last day. For a year, the 29 that Feb 28 stands in for.
    public var monthDay: Int?
    /// Schedule and month: "2nd Tuesday", "last Friday".
    public var ordinalWeekday: OrdinalWeekday?
    /// The reminder time, kept on each new copy.
    public var reminder: TimeOfDay?
    /// Days between when and deadline, kept on each new copy.
    public var deadlineOffset: Int?
    public var ends: Ends?
    /// Which instance this is, from 1. The copy made by `next(...)` carries `occurrence + 1`, which is how
    /// `ends: .after(n)` is counted.
    public var occurrence: Int

    public init(mode: Mode = .schedule, interval: Int = 1, unit: RepeatUnit, weekdays: [Int]? = nil, monthDay: Int? = nil,
                ordinalWeekday: OrdinalWeekday? = nil, reminder: TimeOfDay? = nil, deadlineOffset: Int? = nil,
                ends: Ends? = nil, occurrence: Int = 1) {
        self.mode = mode
        self.interval = max(1, interval)
        self.unit = unit
        self.weekdays = weekdays
        self.monthDay = monthDay
        self.ordinalWeekday = ordinalWeekday
        self.reminder = reminder
        self.deadlineOffset = deadlineOffset
        self.ends = ends
        self.occurrence = max(1, occurrence)
    }

    // MARK: Value

    /// Reads the `repeat` field. nil for null, or anything that isn't a valid rule.
    public init?(_ value: Value) {
        guard case .object(let o) = value,
              let unit = o["unit"]?.string.flatMap(RepeatUnit.init(rawValue:)) else { return nil }
        let mode: Mode
        if let m = o["mode"] {
            guard let parsed = m.string.flatMap(Mode.init(rawValue:)) else { return nil }
            mode = parsed
        } else {
            mode = .schedule
        }
        func int(_ key: String) -> Int?? {
            guard let v = o[key], !v.isNull else { return .some(nil) }
            guard let i = v.int else { return nil }
            return .some(Int(i))
        }
        guard let interval = int("interval"), let monthDay = int("monthDay"), let deadlineOffset = int("deadlineOffset"),
              let occurrence = int("occurrence") else { return nil }
        if let interval, interval < 1 { return nil }
        if let monthDay, !(1...31).contains(monthDay) && monthDay != -1 { return nil }
        var weekdays: [Int]?
        if let w = o["weekdays"], !w.isNull {
            guard case .array(let a) = w else { return nil }
            let days = a.compactMap(\.int).map(Int.init)
            guard days.count == a.count, days.allSatisfy({ (1...7).contains($0) }) else { return nil }
            weekdays = days
        }
        var ordinalWeekday: OrdinalWeekday?
        if let ow = o["ordinalWeekday"], !ow.isNull {
            guard case .object(let x) = ow, let n = x["ordinal"]?.int, let d = x["weekday"]?.int,
                  (1...5).contains(n) || n == -1, (1...7).contains(d) else { return nil }
            ordinalWeekday = OrdinalWeekday(ordinal: Int(n), weekday: Int(d))
        }
        var reminder: TimeOfDay?
        if let r = o["reminder"], !r.isNull {
            guard let t = r.string.flatMap(TimeOfDay.init) else { return nil }
            reminder = t
        }
        var ends: Ends?
        if let e = o["ends"], !e.isNull {
            guard case .object(let x) = e else { return nil }
            if let n = x["after"]?.int, n >= 1 { ends = .after(Int(n)) }
            else if let d = x["on"]?.string.flatMap(Day.init) { ends = .on(d) }
            else { return nil }
        }
        self.init(mode: mode, interval: interval ?? 1, unit: unit, weekdays: weekdays, monthDay: monthDay,
                  ordinalWeekday: ordinalWeekday, reminder: reminder, deadlineOffset: deadlineOffset, ends: ends,
                  occurrence: occurrence ?? 1)
    }

    /// The `repeat` field's value.
    public var value: Value {
        var o: [String: Value] = [
            "mode": .string(mode.rawValue),
            "interval": .int(Int64(interval)),
            "unit": .string(unit.rawValue),
            "occurrence": .int(Int64(occurrence)),
        ]
        if let weekdays { o["weekdays"] = .array(weekdays.map { .int(Int64($0)) }) }
        if let monthDay { o["monthDay"] = .int(Int64(monthDay)) }
        if let ordinalWeekday {
            o["ordinalWeekday"] = .object(["ordinal": .int(Int64(ordinalWeekday.ordinal)),
                                           "weekday": .int(Int64(ordinalWeekday.weekday))])
        }
        if let reminder { o["reminder"] = .string(reminder.description) }
        if let deadlineOffset { o["deadlineOffset"] = .int(Int64(deadlineOffset)) }
        switch ends {
        case .after(let n): o["ends"] = .object(["after": .int(Int64(n))])
        case .on(let d): o["ends"] = .object(["on": .string(d.description)])
        case nil: break
        }
        return .object(o)
    }

    public init(from decoder: Decoder) throws {
        let v = try Value(from: decoder)
        guard let rule = RepeatRule(v) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a repeat rule"))
        }
        self = rule
    }

    public func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }

    // MARK: Next dates

    /// The next instance's `when`, or nil when the rule has ended. `previousWhen` is the completed instance's `when`
    /// (nil if it had none). See the type's documentation for the rules.
    public func nextWhen(completedOn: Day, previousWhen: Day?, calendar: Calendar) -> Day? {
        if case .after(let n) = ends, occurrence >= n { return nil }
        let next: Day?
        switch mode {
        case .afterCompletion:
            switch unit {
            case .day: next = completedOn.adding(days: interval, calendar: calendar)
            case .week: next = completedOn.adding(days: 7 * interval, calendar: calendar)
            case .month: next = completedOn.adding(.month, interval, calendar: calendar)
            case .year: next = completedOn.adding(.year, interval, calendar: calendar)
            }
        case .schedule:
            let base = previousWhen ?? completedOn
            next = scheduled(after: max(base, completedOn), base: base, calendar: calendar)
        }
        if case .on(let end) = ends, let n = next, n > end { return nil }
        return next
    }

    /// The next instance: its `when`, its deadline (from `deadlineOffset`), and its rule (`occurrence + 1`).
    public func next(completedOn: Day, previousWhen: Day?, calendar: Calendar) -> (when: Day, deadline: Day?, rule: RepeatRule)? {
        guard let when = nextWhen(completedOn: completedOn, previousWhen: previousWhen, calendar: calendar) else { return nil }
        var rule = self
        rule.occurrence += 1
        let base = previousWhen ?? completedOn
        if mode == .schedule, unit == .month || unit == .year, monthDay == nil, ordinalWeekday == nil, when.day < base.day {
            rule.monthDay = base.day
        }
        return (when, deadlineOffset.map { when.adding(days: $0, calendar: calendar) }, rule)
    }

    /// The first scheduled day strictly after `threshold`, on the grid anchored at `base`.
    private func scheduled(after threshold: Day, base: Day, calendar: Calendar) -> Day? {
        let g = Grammar(today: base, calendar: calendar)
        switch unit {
        case .day:
            return stepDays(base: base, step: interval, after: threshold, calendar: calendar)
        case .week:
            guard let days = weekdays, !days.isEmpty else {
                return stepDays(base: base, step: 7 * interval, after: threshold, calendar: calendar)
            }
            func weekStart(_ d: Day) -> Day {
                d.adding(days: -((d.weekday(calendar: calendar) - calendar.firstWeekday + 7) % 7), calendar: calendar)
            }
            let baseWeek = weekStart(base)
            var d = threshold.adding(days: 1, calendar: calendar)
            for _ in 0..<(7 * interval + 7) {
                let weeks = baseWeek.days(until: weekStart(d), calendar: calendar) / 7
                if weeks % interval == 0, days.contains(d.weekday(calendar: calendar)) { return d }
                d = d.adding(days: 1, calendar: calendar)
            }
            return nil
        case .month:
            let baseIndex = base.year * 12 + base.month - 1
            let thresholdIndex = threshold.year * 12 + threshold.month - 1
            var k = max(0, (thresholdIndex - baseIndex) / interval)
            for _ in 0..<120 {
                let index = baseIndex + k * interval
                let y = index / 12, m = index % 12 + 1
                if let d = dayInMonth(y, m, fallback: base.day, grammar: g), d > threshold { return d }
                k += 1
            }
            return nil
        case .year:
            // Only the last day of February can be standing in for a later one.
            let day = base.day == g.daysIn(base.year, base.month) ? max(base.day, monthDay ?? 0) : base.day
            var k = max(1, (threshold.year - base.year) / interval)
            for _ in 0..<20 {
                let y = base.year + k * interval
                let d = Day(year: y, month: base.month, day: min(day, g.daysIn(y, base.month)))
                if d > threshold { return d }
                k += 1
            }
            return nil
        }
    }

    private func stepDays(base: Day, step: Int, after threshold: Day, calendar: Calendar) -> Day {
        let k = max(0, base.days(until: threshold, calendar: calendar)) / step + 1
        return base.adding(days: k * step, calendar: calendar)
    }

    private func dayInMonth(_ y: Int, _ m: Int, fallback: Int, grammar g: Grammar) -> Day? {
        let count = g.daysIn(y, m)
        if let ow = ordinalWeekday {
            if ow.ordinal == -1 {
                let lastWeekday = Day(year: y, month: m, day: count).weekday(calendar: g.calendar)
                return Day(year: y, month: m, day: count - (lastWeekday - ow.weekday + 7) % 7)
            }
            let firstWeekday = Day(year: y, month: m, day: 1).weekday(calendar: g.calendar)
            let day = 1 + (ow.weekday - firstWeekday + 7) % 7 + 7 * (ow.ordinal - 1)
            return day <= count ? Day(year: y, month: m, day: day) : nil
        }
        let wanted = monthDay ?? fallback
        return Day(year: y, month: m, day: wanted == -1 ? count : min(wanted, count))
    }

    // MARK: Summary

    /// "Every day", "Weekly on Mon, Thu", "Every 2 weeks on Mon, Thu", "Monthly on the last day",
    /// "3 days after completion", with ", 5 times" or ", until 9 Jan 2027" when it ends.
    public var summary: String {
        var s: String
        let units = interval == 1 ? unit.rawValue : "\(interval) \(unit.rawValue)s"
        switch mode {
        case .afterCompletion:
            s = (interval == 1 ? "1 \(unit.rawValue)" : units) + " after completion"
        case .schedule:
            var detail: String?
            switch unit {
            case .week:
                if let w = weekdays, !w.isEmpty {
                    let sorted = Array(Set(w)).sorted { ($0 + 5) % 7 < ($1 + 5) % 7 }
                    detail = sorted.map { Grammar.weekdayNames[$0 - 1].prefix(3).capitalized }.joined(separator: ", ")
                }
            case .month:
                if let ow = ordinalWeekday {
                    detail = "the \(ow.ordinal == -1 ? "last" : Self.ordinalText(ow.ordinal)) \(Grammar.weekdayNames[ow.weekday - 1].capitalized)"
                } else if let d = monthDay {
                    detail = d == -1 ? "the last day" : "the \(Self.ordinalText(d))"
                }
            default: break
            }
            if interval == 1, unit == .week, let w = weekdays, Set(w) == [2, 3, 4, 5, 6] {
                s = "Every weekday"
            } else if interval == 1, let detail {
                let adverb = ["day": "Daily", "week": "Weekly", "month": "Monthly", "year": "Yearly"][unit.rawValue]!
                s = "\(adverb) on \(detail)"
            } else {
                s = "Every \(units)" + (detail.map { " on \($0)" } ?? "")
            }
        }
        switch ends {
        case .after(let n): s += n == 1 ? ", once" : ", \(n) times"
        case .on(let d): s += ", until \(d.day) \(Grammar.monthNames[d.month - 1].prefix(3).capitalized) \(d.year)"
        case nil: break
        }
        return s
    }

    static func ordinalText(_ n: Int) -> String {
        let suffix = (11...13).contains(n % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
        return "\(n)\(suffix)"
    }

    // MARK: Parsing

    /// Typed input: "daily", "every day", "every other week", "every 2 weeks on mon, thu", "every monday and friday",
    /// "every weekday", "weekly", "monthly on the 15th", "monthly on the last day", "every month on the 2nd tuesday",
    /// "every last friday", "yearly", "3 days after done", "a week after completion"; optionally followed by
    /// "at 9am" and "5 times". nil when it isn't one.
    public static func parse(_ text: String) -> RepeatRule? {
        var t = Grammar.tokens(text).flatMap { $0 == "&" ? ["and"] : [$0] }
        guard !t.isEmpty else { return nil }

        // Trailing "5 times" / "for 5 times".
        var ends: Ends?
        if t.count >= 3, t.last == "times" || t.last == "time", let n = Grammar.amount(t[t.count - 2]), n >= 1 {
            ends = .after(n)
            t.removeLast(2)
            if t.last == "for" { t.removeLast() }
        }
        // Trailing "at 9am".
        var reminder: TimeOfDay?
        if let at = t.lastIndex(of: "at"), at > 0, let time = Grammar.time(t[at...], evening: false) {
            reminder = time
            t.removeSubrange(at...)
        }
        guard var rule = core(t) else { return nil }
        rule.ends = ends
        rule.reminder = reminder
        return rule
    }

    private static func core(_ tokens: [String]) -> RepeatRule? {
        var t = tokens[...]
        // After completion.
        let doneWords: Set = ["done", "completion", "completed", "completing", "finished", "finishing", "complete"]
        if t.count >= 3, t[t.endIndex - 2] == "after", doneWords.contains(t.last!) {
            var head = t.dropLast(2)
            if head.first == "every" { head = head.dropFirst() }
            if head.first == "repeat" { head = head.dropFirst() }
            guard let (n, unit) = amountAndUnit(Array(head)) else { return nil }
            return RepeatRule(mode: .afterCompletion, interval: n, unit: unit)
        }

        if t.first == "repeat" || t.first == "repeats" { t = t.dropFirst() }
        guard let first = t.first else { return nil }
        var rule: RepeatRule
        var rest: ArraySlice<String>
        switch first {
        case "daily": rule = RepeatRule(unit: .day); rest = t.dropFirst()
        case "weekly": rule = RepeatRule(unit: .week); rest = t.dropFirst()
        case "fortnightly", "biweekly": rule = RepeatRule(interval: 2, unit: .week); rest = t.dropFirst()
        case "monthly": rule = RepeatRule(unit: .month); rest = t.dropFirst()
        case "yearly", "annually": rule = RepeatRule(unit: .year); rest = t.dropFirst()
        case "every", "each":
            let after = Array(t.dropFirst())
            guard !after.isEmpty else { return nil }
            // "every last friday", "every 2nd tuesday"
            if after.count == 2, let n = Grammar.ordinal(after[0]), let w = Grammar.weekday(after[1]) {
                return RepeatRule(unit: .month, ordinalWeekday: OrdinalWeekday(ordinal: n, weekday: w))
            }
            // "every 15th"
            if after.count == 1, let d = Grammar.dayOfMonth(after[0], bare: false) {
                return RepeatRule(unit: .month, monthDay: d)
            }
            // "every monday and thursday", "every weekday"
            if let days = weekdayList(after[...]) { return RepeatRule(unit: .week, weekdays: days) }
            // "every day", "every other week", "every 3 months"
            let onIndex = after.firstIndex(of: "on") ?? after.count
            var head = Array(after[..<onIndex])
            var interval = 1
            if head.first == "other" { interval = 2; head.removeFirst() }
            if head.count == 1, let u = repeatUnit(head[0]) {
                rule = RepeatRule(interval: interval, unit: u)
            } else if interval == 1, let (n, u) = amountAndUnit(head) {
                rule = RepeatRule(interval: n, unit: u)
            } else {
                return nil
            }
            rest = after[onIndex...]
        default:
            return nil
        }
        if rest.isEmpty { return rule }
        guard rest.first == "on" else { return nil }
        let detail = rest.dropFirst().filter { $0 != "the" }
        guard !detail.isEmpty else { return nil }
        switch rule.unit {
        case .week:
            guard let days = weekdayList(detail[...]) else { return nil }
            rule.weekdays = days
        case .month:
            if detail == ["last", "day"] || detail == ["last"] {
                rule.monthDay = -1
            } else if detail.count == 1, let d = Grammar.dayOfMonth(detail[0], bare: true) {
                rule.monthDay = d
            } else if detail.count == 2, detail[0] == "day", let d = Grammar.dayOfMonth(detail[1], bare: true) {
                rule.monthDay = d
            } else if detail.count == 2, let n = Grammar.ordinal(detail[0]), let w = Grammar.weekday(detail[1]) {
                rule.ordinalWeekday = OrdinalWeekday(ordinal: n, weekday: w)
            } else {
                return nil
            }
        case .day, .year:
            return nil
        }
        return rule
    }

    private static func repeatUnit(_ word: String) -> RepeatUnit? {
        switch Grammar.unit(word) {
        case .day: .day
        case .week: .week
        case .month: .month
        case .year: .year
        case nil: nil
        }
    }

    /// "3 days", "a week", "week", "2w".
    private static func amountAndUnit(_ t: [String]) -> (Int, RepeatUnit)? {
        switch t.count {
        case 1:
            if let u = repeatUnit(t[0]), t[0].count > 1 { return (1, u) }
            let digits = t[0].prefix(while: { $0.isASCII && $0.isNumber })
            guard !digits.isEmpty, let n = Int(digits), n >= 1, n <= 999,
                  let u = repeatUnit(String(t[0].dropFirst(digits.count))) else { return nil }
            return (n, u)
        case 2:
            guard let n = Grammar.amount(t[0]), n >= 1, n <= 999, let u = repeatUnit(t[1]) else { return nil }
            return (n, u)
        default:
            return nil
        }
    }

    /// "monday and thursday", "mon thu", "weekday", "weekends"; in week order from Sunday, without duplicates.
    private static func weekdayList(_ t: ArraySlice<String>) -> [Int]? {
        var days = Set<Int>()
        for word in t where word != "and" {
            switch word {
            case "weekday", "weekdays": days.formUnion([2, 3, 4, 5, 6])
            case "weekend", "weekends": days.formUnion([1, 7])
            default:
                guard let d = Grammar.weekday(word) else { return nil }
                days.insert(d)
            }
        }
        return days.isEmpty ? nil : days.sorted()
    }
}
