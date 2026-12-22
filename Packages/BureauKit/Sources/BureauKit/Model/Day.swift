import BureauCore
import Foundation

/// A calendar day with no time or zone, as stored in `when` and `deadline`: `YYYY-MM-DD`.
public struct Day: Hashable, Comparable, Sendable, CustomStringConvertible, Codable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init?(_ string: String) {
        guard Schema.isDay(string) else { return nil }
        let parts = string.split(separator: "-").map { Int($0)! }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    public init(_ date: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year!, month: c.month!, day: c.day!)
    }

    public static func today(calendar: Calendar = .current, now: Date = Date()) -> Day { Day(now, calendar: calendar) }

    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// Midnight at the start of the day.
    public func date(calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    public func adding(days: Int, calendar: Calendar = .current) -> Day {
        Day(calendar.date(byAdding: .day, value: days, to: date(calendar: calendar))!, calendar: calendar)
    }

    public func adding(_ component: Calendar.Component, _ value: Int, calendar: Calendar = .current) -> Day {
        Day(calendar.date(byAdding: component, value: value, to: date(calendar: calendar))!, calendar: calendar)
    }

    /// 1 is Sunday, as in `Calendar`.
    public func weekday(calendar: Calendar = .current) -> Int { calendar.component(.weekday, from: date(calendar: calendar)) }

    /// Whole days from this day to `other`; negative when `other` is earlier.
    public func days(until other: Day, calendar: Calendar = .current) -> Int {
        // Without a time zone's clock changes: where midnight itself is skipped, the days either side are 23 hours apart.
        var calendar = calendar
        calendar.timeZone = .gmt
        return calendar.dateComponents([.day], from: date(calendar: calendar), to: other.date(calendar: calendar)).day!
    }

    public static func < (a: Day, b: Day) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let d = Day(s) else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a day: \(s)")) }
        self = d
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}
