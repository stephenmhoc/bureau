import Foundation

/// A time of day for a reminder, in the user's time zone. Codable as `"HH:mm"`.
public struct TimeOfDay: Hashable, Sendable, Comparable, Codable, CustomStringConvertible {
    public var hour: Int
    public var minute: Int

    public init(hour: Int, minute: Int = 0) {
        self.hour = hour
        self.minute = minute
    }

    /// `"18:30"` or `"9:05"`.
    public init?(_ string: String) {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        self.init(hour: h, minute: m)
    }

    /// `"18:30"`.
    public var description: String { String(format: "%02d:%02d", hour, minute) }

    /// `"6:30 PM"`.
    public var label: String {
        let h12 = hour % 12 == 0 ? 12 : hour % 12
        return String(format: "%d:%02d %@", h12, minute, hour < 12 ? "AM" : "PM")
    }

    public static func < (a: TimeOfDay, b: TimeOfDay) -> Bool { (a.hour, a.minute) < (b.hour, b.minute) }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let t = TimeOfDay(s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a time: \(s)"))
        }
        self = t
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// What the When field holds: a day, or Someday. No date at all ("Anytime") is `nil` at the call site.
public enum WhenValue: Hashable, Sendable {
    case day(Day)
    case someday

    public var day: Day? { if case .day(let d) = self { d } else { nil } }
}

public struct ParsedWhen: Hashable, Sendable {
    public var when: WhenValue
    /// This Evening: "tonight", "this evening", "tomorrow evening".
    public var evening: Bool
    /// A reminder time on the `when` day: "6pm", "at 18:30".
    public var reminder: TimeOfDay?

    public init(when: WhenValue, evening: Bool = false, reminder: TimeOfDay? = nil) {
        self.when = when
        self.evening = evening
        self.reminder = reminder
    }

    public init(_ day: Day, evening: Bool = false, reminder: TimeOfDay? = nil) {
        self.init(when: .day(day), evening: evening, reminder: reminder)
    }

    public static let someday = ParsedWhen(when: .someday)
}

/// Natural-language dates for the When field and Quick Entry, after Things. Pure: every call takes `today` and the
/// calendar (whose `firstWeekday` decides what "next week" means), so results are deterministic.
public enum WhenParser {
    /// The whole string as a date, for the When field. Case-insensitive, trims whitespace. nil if it isn't one.
    ///
    /// Accepts, alone or combined with a time ("tomorrow 9am", "fri at 3pm", "tonight 8pm", "6pm tomorrow"):
    /// today, tonight, (this|today|tomorrow|<weekday>) evening/night, tomorrow/tmrw/tmr, someday, weekday names and
    /// abbreviations (the next one after today; "next fri" is Friday of next week, by `calendar.firstWeekday`),
    /// next week/month/year, (this|next) weekend, in 3 days / 2 weeks / 1 month, 3 days, 2w, +3, dec 25, 25 dec,
    /// december 25th, 25th of december, the 15th, 12/25, 12/25/27, 2027-01-05, with an optional leading "on".
    /// A month and day without a year that has passed rolls to next year. A bare time ("6pm") is today.
    /// "anytime" is no date, so it isn't parsed.
    public static func parse(_ text: String, today: Day, calendar: Calendar) -> ParsedWhen? {
        let t = Grammar.tokens(text)
        guard !t.isEmpty else { return nil }
        let g = Grammar(today: today, calendar: calendar)
        if let (when, evening) = g.date(t[...]) { return ParsedWhen(when: when, evening: evening) }
        // A date then a time.
        for i in stride(from: t.count - 1, through: 1, by: -1) {
            if let (when, evening) = g.date(t[..<i]), case .day = when,
               let time = Grammar.time(t[i...], evening: evening) {
                return ParsedWhen(when: when, evening: evening, reminder: time)
            }
        }
        // A time alone is today.
        if let time = Grammar.time(t[...], evening: false) { return ParsedWhen(today, reminder: time) }
        // A time then a date.
        for i in 1..<t.count {
            if let (when, evening) = g.date(t[i...]), case .day = when,
               let time = Grammar.time(t[..<i], evening: evening) {
                return ParsedWhen(when: when, evening: evening, reminder: time)
            }
        }
        return nil
    }

    /// Up to six completions while typing in the When popover, most likely first, without duplicates: "fr" offers
    /// Friday, "tom" Tomorrow, "3" in 3 days / weeks / months and the 3rd, "dec" the coming days of December, and
    /// "tomorrow 9" tomorrow at 9 AM and 9 PM.
    public static func suggestions(_ prefix: String, today: Day, calendar: Calendar) -> [ParsedWhen] {
        let t = Grammar.tokens(prefix)
        guard !t.isEmpty else { return [] }
        let p = t.joined(separator: " ")
        let g = Grammar(today: today, calendar: calendar)
        var out: [ParsedWhen] = []
        func add(_ w: ParsedWhen?) {
            guard let w, out.count < 6, !out.contains(w) else { return }
            out.append(w)
        }
        func add(_ phrase: String) { add(parse(phrase, today: today, calendar: calendar)) }

        add(parse(p, today: today, calendar: calendar))

        // Numbers: "3", "+3", "in 3", "3 w", "3 de".
        let numberForm = t.count <= 3 ? Grammar.leadingNumber(t) : nil
        if let (n, explicit, rest) = numberForm, n >= 1, n <= 999 {
            let unitWords = ["days", "weeks", "months", "years"]
            for u in unitWords where rest.isEmpty || u.hasPrefix(rest) {
                if u == "years" && rest.isEmpty { continue }
                add(parse("in \(n) \(u)", today: today, calendar: calendar))
            }
            if !explicit, (1...31).contains(n) {
                if rest.isEmpty {
                    add(g.nextDayOfMonth(n).map { ParsedWhen($0) })
                } else {
                    for (i, name) in Grammar.monthNames.enumerated() where name.hasPrefix(rest) {
                        add(g.monthDay(month: i + 1, day: n, year: nil).map { ParsedWhen($0) })
                    }
                }
            }
        }

        // Month names: "dec", "december 2".
        if t.count <= 2, t[0].count >= 2, Int(t[0]) == nil {
            let dayPrefix = t.count == 2 ? t[1] : ""
            if dayPrefix.isEmpty || dayPrefix.allSatisfy(\.isNumber) {
                for (i, name) in Grammar.monthNames.enumerated() where name.hasPrefix(t[0]) {
                    let month = i + 1
                    if dayPrefix.isEmpty {
                        var d = g.monthStart(month)
                        while d.month == month && out.count < 6 {
                            add(ParsedWhen(d))
                            d = d.adding(days: 1, calendar: calendar)
                        }
                    } else {
                        for day in 1...31 where String(day).hasPrefix(dayPrefix) {
                            add(g.monthDay(month: month, day: day, year: nil).map { ParsedWhen($0) })
                        }
                    }
                }
            }
        }

        // A date and the start of a time: "tomorrow 9", "fri at 3".
        if let last = t.last, let hour = Int(last.split(separator: ":").first ?? ""), (1...12).contains(hour),
           last.allSatisfy({ $0.isNumber || $0 == ":" }) {
            var head = t.dropLast()
            if head.last == "at" { head = head.dropLast() }
            let date: (WhenValue, Bool)? = head.isEmpty ? (.day(today), false) : g.date(head)
            if let (when, evening) = date, case .day = when {
                let minute = last.split(separator: ":").dropFirst().first.flatMap { Int($0) } ?? 0
                if (0...59).contains(minute) {
                    let pm = TimeOfDay(hour: hour == 12 ? 12 : hour + 12, minute: minute)
                    let am = TimeOfDay(hour: hour == 12 ? 0 : hour, minute: minute)
                    let pmFirst = evening || (1...6).contains(hour) || hour == 12
                    for time in pmFirst ? [pm, am] : [am, pm] {
                        add(ParsedWhen(when: when, evening: evening, reminder: time))
                    }
                }
            }
        }

        // Words, most used first.
        var vocabulary = ["today", "tonight", "this evening", "evening", "tomorrow", "tmrw", "tomorrow evening",
                          "this weekend", "next week"]
        let todayWeekday = today.weekday(calendar: calendar)
        let upcoming = (1...7).map { (todayWeekday - 1 + $0) % 7 + 1 }
        vocabulary += upcoming.map { Grammar.weekdayNames[$0 - 1] }
        vocabulary += ["next month", "someday", "next weekend"]
        vocabulary += upcoming.map { "next " + Grammar.weekdayNames[$0 - 1] }
        vocabulary += upcoming.map { "this " + Grammar.weekdayNames[$0 - 1] }
        vocabulary += upcoming.map { Grammar.weekdayNames[$0 - 1] + " evening" }
        vocabulary += ["next year"]
        for phrase in vocabulary where phrase.hasPrefix(p) { add(phrase) }
        return out
    }

    /// A short label: "Today", "This Evening", "Tomorrow", "Someday", a weekday name within the next six days
    /// ("Friday"), otherwise "Fri 9 Jan" (with the year when it's far from today's), then " at 6:00 PM" for a reminder.
    public static func label(_ when: ParsedWhen, today: Day, calendar: Calendar) -> String {
        var s: String
        switch when.when {
        case .someday:
            s = "Someday"
        case .day(let d):
            let offset = today.days(until: d, calendar: calendar)
            let weekday = d.weekday(calendar: calendar)
            switch offset {
            case 0: s = when.evening ? "This Evening" : "Today"
            case 1: s = when.evening ? "Tomorrow Evening" : "Tomorrow"
            case 2...6: s = Grammar.weekdayNames[weekday - 1].capitalized + (when.evening ? " Evening" : "")
            default:
                s = "\(Grammar.weekdayNames[weekday - 1].prefix(3).capitalized) \(d.day) \(Grammar.monthNames[d.month - 1].prefix(3).capitalized)"
                if d.year != today.year, abs(offset) > 180 { s += " \(d.year)" }
                if when.evening { s += " Evening" }
            }
        }
        if let r = when.reminder { s += " at " + r.label }
        return s
    }
}

/// The shared vocabulary and grammar for dates and times. Internal: `RepeatRule.parse` and `QuickEntryParser` use it.
struct Grammar {
    let today: Day
    let calendar: Calendar

    static let weekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                             "october", "november", "december"]

    /// Lowercased words; commas split words, "a.m."/"p.m." become "am"/"pm", and trailing full stops, colons,
    /// semicolons and exclamation or question marks are dropped.
    static func tokens(_ text: String) -> [String] {
        let s = text.lowercased()
            .replacingOccurrences(of: "a.m.", with: "am")
            .replacingOccurrences(of: "p.m.", with: "pm")
            .replacingOccurrences(of: ",", with: " ")
        return s.split(whereSeparator: \.isWhitespace).compactMap { word -> String? in
            var w = Substring(word)
            while let last = w.last, ".!?:;".contains(last) { w = w.dropLast() }
            return w.isEmpty ? nil : String(w)
        }
    }

    /// 1 is Sunday. Full names, three-letter abbreviations, and tue/tues/thur/thurs/weds; also plurals ("mondays").
    static func weekday(_ word: String) -> Int? {
        var w = word
        if w.count > 4, w.hasSuffix("days") { w.removeLast() }
        if let i = weekdayNames.firstIndex(of: w) { return i + 1 }
        let extra = ["tues": 3, "weds": 4, "thur": 5, "thurs": 5]
        if let d = extra[w] { return d }
        if w.count == 3, let i = weekdayNames.firstIndex(where: { $0.hasPrefix(w) }) { return i + 1 }
        return nil
    }

    /// Full names and three-letter abbreviations, plus "sept".
    static func month(_ word: String) -> Int? {
        if let i = monthNames.firstIndex(of: word) { return i + 1 }
        if word == "sept" { return 9 }
        if word.count == 3, let i = monthNames.firstIndex(where: { $0.hasPrefix(word) }) { return i + 1 }
        return nil
    }

    static let numberWords = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
                              "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12]

    static func amount(_ word: String) -> Int? {
        if let n = numberWords[word] { return n }
        guard word.count <= 4, word.allSatisfy(\.isASCII), let n = Int(word), n >= 0 else { return nil }
        return n
    }

    enum Unit { case day, week, month, year }

    static func unit(_ word: String) -> Unit? {
        switch word {
        case "d", "day", "days": .day
        case "w", "wk", "wks", "week", "weeks": .week
        case "m", "mo", "mos", "month", "months": .month
        case "y", "yr", "yrs", "year", "years": .year
        default: nil
        }
    }

    /// "15th", "1st", "22nd"; with `bare`, also "15".
    static func dayOfMonth(_ word: String, bare: Bool) -> Int? {
        var w = word
        var suffixed = false
        for s in ["st", "nd", "rd", "th"] where w.hasSuffix(s) {
            w.removeLast(2)
            suffixed = true
            break
        }
        guard suffixed || bare, !w.isEmpty, w.count <= 2, w.allSatisfy(\.isASCII), let n = Int(w), (1...31).contains(n) else { return nil }
        return n
    }

    /// "first"..."fifth", "1st"..."5th", or "last" (-1).
    static func ordinal(_ word: String) -> Int? {
        let words = ["first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "last": -1]
        if let n = words[word] { return n }
        if let n = dayOfMonth(word, bare: false), (1...5).contains(n) { return n }
        return nil
    }

    /// A leading number for suggestions: ("3", false, ""), ("+3", true, ""), ("in 3 w", true, "w"), ("3de", false, "de").
    static func leadingNumber(_ t: [String]) -> (Int, explicit: Bool, rest: String)? {
        var words = t[...]
        var explicit = false
        if words.first == "in" { explicit = true; words = words.dropFirst() }
        guard var first = words.first else { return nil }
        if first.hasPrefix("+") { explicit = true; first.removeFirst() }
        let digits = first.prefix(while: \.isNumber)
        guard !digits.isEmpty, let n = Int(digits) else { return nil }
        var rest = String(first.dropFirst(digits.count))
        for s in ["st", "nd", "rd", "th"] where rest == s { rest = "" }
        let more = words.dropFirst()
        if !more.isEmpty {
            guard rest.isEmpty, more.count == 1 else { return nil }
            rest = more.first!
        }
        guard rest.allSatisfy(\.isLetter) else { return nil }
        return (n, explicit, rest)
    }

    // MARK: Times

    /// "6pm", "6 pm", "6:30pm", "6p", "18:30", "noon", "at 9". A bare hour needs "at": 7–11 and 12 are as written,
    /// 1–6 are afternoon, and in the evening (`evening`) every hour before 12 is PM.
    static func time(_ tokens: ArraySlice<String>, evening: Bool) -> TimeOfDay? {
        var t = tokens
        var hadAt = false
        if t.first == "at" || t.first == "@" { t = t.dropFirst(); hadAt = true }
        guard (1...2).contains(t.count) else { return nil }
        var s = t.first!
        if t.count == 2 {
            guard ["am", "pm", "a", "p"].contains(t.last!) else { return nil }
            s += t.last!
        }
        if s == "noon" || s == "midday" { return TimeOfDay(hour: 12) }
        var meridiem: Bool? // true for pm
        for (suffix, pm) in [("am", false), ("pm", true), ("a", false), ("p", true)] where s.hasSuffix(suffix) {
            s.removeLast(suffix.count)
            meridiem = pm
            break
        }
        // "6.30pm" only with am/pm, so "12.25" is never a time.
        let separator: Character = meridiem != nil && s.contains(".") ? "." : ":"
        let parts = s.split(separator: separator, omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              parts[0].count <= 2, let hour = Int(parts[0]) else { return nil }
        var minute = 0
        if parts.count == 2 {
            guard parts[1].count == 2, let m = Int(parts[1]), (0...59).contains(m) else { return nil }
            minute = m
        }
        if let pm = meridiem {
            guard (1...12).contains(hour) else { return nil }
            return TimeOfDay(hour: hour % 12 + (pm ? 12 : 0), minute: minute)
        }
        if parts.count == 2 {
            guard (0...23).contains(hour) else { return nil }
            if evening, (1...11).contains(hour) { return TimeOfDay(hour: hour + 12, minute: minute) }
            return TimeOfDay(hour: hour, minute: minute)
        }
        guard hadAt, (0...23).contains(hour) else { return nil }
        if hour > 12 || hour == 0 { return TimeOfDay(hour: hour) }
        if hour == 12 { return TimeOfDay(hour: 12) }
        if evening || hour <= 6 { return TimeOfDay(hour: hour + 12) }
        return TimeOfDay(hour: hour)
    }

    // MARK: Dates

    /// A date phrase with no time: the value and whether it's the evening.
    func date(_ tokens: ArraySlice<String>) -> (WhenValue, Bool)? {
        var t = tokens
        if t.first == "on", t.count > 1 { t = t.dropFirst() }
        guard !t.isEmpty else { return nil }
        let joined = t.joined(separator: " ")
        switch joined {
        case "tonight", "this evening", "today evening", "evening", "this night", "today night": return (.day(today), true)
        case "someday", "some day": return (.someday, false)
        default: break
        }
        if t.count >= 2, t.last == "evening" || t.last == "night" {
            if let d = day(t.dropLast()) { return (.day(d), true) }
            return nil
        }
        if let d = day(t) { return (.day(d), false) }
        return nil
    }

    /// A day phrase without evening or time.
    func day(_ tokens: ArraySlice<String>) -> Day? {
        let t = Array(tokens)
        let joined = t.joined(separator: " ")
        switch joined {
        case "today", "tod": return today
        case "tomorrow", "tmrw", "tmr", "tmw", "tomorow", "tommorow", "tommorrow": return add(days: 1)
        case "next week": return nextWeekStart
        case "next month":
            let d = today.adding(.month, 1, calendar: calendar)
            return Day(year: d.year, month: d.month, day: 1)
        case "next year": return Day(year: today.year + 1, month: 1, day: 1)
        case "weekend", "this weekend", "the weekend": return thisWeekend
        case "next weekend":
            return today.weekday(calendar: calendar) == 1 ? thisWeekend.adding(days: 6, calendar: calendar)
                : thisWeekend.adding(days: 7, calendar: calendar)
        default: break
        }
        // Weekdays.
        if t.count == 1, !t[0].hasSuffix("days"), let w = Grammar.weekday(t[0]) { return nextWeekday(w) }
        if t.count == 2, t[0] == "this", let w = Grammar.weekday(t[1]) { return nextWeekday(w) }
        if t.count == 2, t[0] == "next", let w = Grammar.weekday(t[1]) { return weekdayNextWeek(w) }
        // Relative.
        if t.first == "in", t.count >= 2 { return relative(Array(t.dropFirst()), allowBare: true) }
        if let d = relative(t, allowBare: false) { return d }
        // ISO and slashes.
        if t.count == 1 {
            let w = t[0]
            if w.count == 10, w.filter({ $0 == "-" }).count == 2, let d = Day(w) {
                return isValid(d.year, d.month, d.day) ? d : nil
            }
            let slash = w.split(separator: "/", omittingEmptySubsequences: false)
            if (2...3).contains(slash.count), slash.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) && $0.allSatisfy(\.isASCII) }),
               slash[0].count <= 2, slash[1].count <= 2, let m = Int(slash[0]), let d = Int(slash[1]) {
                var year: Int?
                if slash.count == 3 {
                    guard slash[2].count == 2 || slash[2].count == 4, let y = Int(slash[2]) else { return nil }
                    year = y < 100 ? 2000 + y : y
                }
                return monthDay(month: m, day: d, year: year)
            }
        }
        // Month and day, either way round, with an optional year; "the" and "of" are ignored.
        let words = t.filter { $0 != "the" && $0 != "of" }
        guard !words.isEmpty, words.count <= 3 else { return nil }
        if words.count == 1, let d = Grammar.dayOfMonth(words[0], bare: false) {
            return nextDayOfMonth(d)
        }
        guard words.count >= 2 else { return nil }
        var year: Int?
        if words.count == 3 {
            guard words[2].count == 4, let y = Int(words[2]) else { return nil }
            year = y
        }
        if let m = Grammar.month(words[0]), let d = Grammar.dayOfMonth(words[1], bare: true) {
            return monthDay(month: m, day: d, year: year)
        }
        if let d = Grammar.dayOfMonth(words[0], bare: true), let m = Grammar.month(words[1]) {
            return monthDay(month: m, day: d, year: year)
        }
        return nil
    }

    /// "3 days", "a week", "2w", "+3", "+2w"; with `allowBare` (after "in"), "3" is days too.
    func relative(_ t: [String], allowBare: Bool) -> Day? {
        var n: Int?
        var u: Unit?
        switch t.count {
        case 1:
            var w = t[0]
            var plus = false
            if w.hasPrefix("+") { plus = true; w.removeFirst() }
            let digits = w.prefix(while: { $0.isASCII && $0.isNumber })
            guard !digits.isEmpty, digits.count <= 4 else { return nil }
            n = Int(digits)
            let rest = String(w.dropFirst(digits.count))
            if rest.isEmpty {
                guard plus || allowBare else { return nil }
                u = .day
            } else {
                u = Grammar.unit(rest)
            }
        case 2:
            var w = t[0]
            if w.hasPrefix("+") { w.removeFirst() }
            n = Grammar.amount(w)
            u = Grammar.unit(t[1])
            if u != nil, t[1].count == 1 { return nil } // "3 m" alone is too vague; "3m" is fine.
        default: return nil
        }
        guard let n, let u, n <= 3650 else { return nil }
        switch u {
        case .day: return add(days: n)
        case .week: return add(days: 7 * n)
        case .month: return today.adding(.month, n, calendar: calendar)
        case .year: return today.adding(.year, n, calendar: calendar)
        }
    }

    func add(days n: Int) -> Day { today.adding(days: n, calendar: calendar) }

    /// The next `weekday` strictly after today.
    func nextWeekday(_ weekday: Int) -> Day {
        let delta = (weekday - today.weekday(calendar: calendar) + 7) % 7
        return add(days: delta == 0 ? 7 : delta)
    }

    /// The first day of the week after this one, by `calendar.firstWeekday`.
    var nextWeekStart: Day {
        let delta = (calendar.firstWeekday - today.weekday(calendar: calendar) + 7) % 7
        return add(days: delta == 0 ? 7 : delta)
    }

    /// `weekday` in the week after this one.
    func weekdayNextWeek(_ weekday: Int) -> Day {
        nextWeekStart.adding(days: (weekday - calendar.firstWeekday + 7) % 7, calendar: calendar)
    }

    /// The coming Saturday; today on a Saturday or Sunday.
    var thisWeekend: Day {
        let w = today.weekday(calendar: calendar)
        if w == 7 || w == 1 { return today }
        return add(days: 7 - w)
    }

    func daysIn(_ year: Int, _ month: Int) -> Int {
        calendar.range(of: .day, in: .month, for: Day(year: year, month: month, day: 1).date(calendar: calendar))?.count ?? 31
    }

    func isValid(_ y: Int, _ m: Int, _ d: Int) -> Bool {
        (1...12).contains(m) && d >= 1 && d <= daysIn(y, m)
    }

    /// A month and day: in `year` when given, otherwise the next one on or after today (Feb 29 waits for a leap year).
    func monthDay(month m: Int, day d: Int, year: Int?) -> Day? {
        if let year { return isValid(year, m, d) ? Day(year: year, month: m, day: d) : nil }
        for y in today.year...(today.year + 8) where isValid(y, m, d) {
            let day = Day(year: y, month: m, day: d)
            if day >= today { return day }
        }
        return nil
    }

    /// The next day numbered `d` on or after today, skipping months without one.
    func nextDayOfMonth(_ d: Int) -> Day? {
        var y = today.year, m = today.month
        for _ in 0..<13 {
            if isValid(y, m, d), Day(year: y, month: m, day: d) >= today { return Day(year: y, month: m, day: d) }
            m += 1
            if m > 12 { m = 1; y += 1 }
        }
        return nil
    }

    /// The first day of the next `month` that hasn't wholly passed: today if it's this month.
    func monthStart(_ month: Int) -> Day {
        if month == today.month { return today }
        return Day(year: month > today.month ? today.year : today.year + 1, month: month, day: 1)
    }
}
