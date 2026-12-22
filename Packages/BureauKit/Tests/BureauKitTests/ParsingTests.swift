import BureauCore
import Foundation
import Testing
@testable import BureauKit

/// A Gregorian calendar fixed to London, weeks from `firstWeekday` (2 is Monday).
func parsingCalendar(firstWeekday: Int = 2) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/London")!
    c.firstWeekday = firstWeekday
    return c
}

private let cal = parsingCalendar()
/// A Wednesday.
private let wed = Day("2026-12-16")!

private func d(_ s: String) -> Day { Day(s)! }
private func parse(_ s: String, today: Day = wed, calendar: Calendar = cal) -> ParsedWhen? {
    WhenParser.parse(s, today: today, calendar: calendar)
}

struct ParsingWhenTests {
    @Test(arguments: [
        ("today", "2026-12-16"), ("  Today ", "2026-12-16"), ("TOMORROW", "2026-12-17"), ("tmrw", "2026-12-17"),
        ("tmr", "2026-12-17"), ("fri", "2026-12-18"), ("Friday", "2026-12-18"), ("on friday", "2026-12-18"),
        ("this fri", "2026-12-18"), ("wed", "2026-12-23"), ("thurs", "2026-12-17"), ("next fri", "2026-12-25"),
        ("next wed", "2026-12-23"), ("next mon", "2026-12-21"), ("next week", "2026-12-21"),
        ("next month", "2027-01-01"), ("next year", "2027-01-01"), ("weekend", "2026-12-19"),
        ("this weekend", "2026-12-19"), ("next weekend", "2026-12-26"), ("in 3 days", "2026-12-19"),
        ("3 days", "2026-12-19"), ("+3", "2026-12-19"), ("3d", "2026-12-19"), ("in a week", "2026-12-23"),
        ("2w", "2026-12-30"), ("in 2 weeks", "2026-12-30"), ("in 1 month", "2027-01-16"), ("in 3", "2026-12-19"),
        ("1y", "2027-12-16"), ("dec 25", "2026-12-25"), ("25 dec", "2026-12-25"), ("december 25th", "2026-12-25"),
        ("Dec 25, 2027", "2027-12-25"), ("25th of december", "2026-12-25"), ("12/25", "2026-12-25"),
        ("12/25/27", "2027-12-25"), ("1/5/2027", "2027-01-05"), ("2027-01-05", "2027-01-05"),
        ("jan 5", "2027-01-05"), ("dec 1", "2027-12-01"), ("dec 16", "2026-12-16"), ("the 15th", "2027-01-15"),
        ("20th", "2026-12-20"), ("sept 3", "2027-09-03"), ("feb 29", "2028-02-29"), ("2026-11-01", "2026-11-01"),
    ])
    func days(_ text: String, _ expected: String) {
        #expect(parse(text) == ParsedWhen(d(expected)), "\(text)")
    }

    @Test(arguments: ["", "  ", "anytime", "3", "monday newsletter", "feb 30", "2027-02-29", "13/01", "dec",
                      "next", "in", "in days", "the", "25:00", "13pm", "noon tomorrow evening extra", "6", "1830",
                      "mondays", "12.25", "someday 6pm", "next someday"])
    func rejects(_ text: String) {
        #expect(parse(text) == nil, "\(text)")
    }

    @Test func eveningAndSomeday() {
        for s in ["tonight", "this evening", "today evening", "Tonight."] {
            #expect(parse(s) == ParsedWhen(wed, evening: true), "\(s)")
        }
        #expect(parse("tomorrow evening") == ParsedWhen(d("2026-12-17"), evening: true))
        #expect(parse("friday night") == ParsedWhen(d("2026-12-18"), evening: true))
        #expect(parse("someday") == .someday)
        #expect(parse("Some day") == .someday)
    }

    @Test(arguments: [
        ("6pm", "2026-12-16", false, 18, 0), ("6 pm", "2026-12-16", false, 18, 0), ("6 p.m.", "2026-12-16", false, 18, 0),
        ("6:30pm", "2026-12-16", false, 18, 30), ("6.30pm", "2026-12-16", false, 18, 30), ("6p", "2026-12-16", false, 18, 0),
        ("18:30", "2026-12-16", false, 18, 30), ("at 9", "2026-12-16", false, 9, 0), ("at 3", "2026-12-16", false, 15, 0),
        ("at 12", "2026-12-16", false, 12, 0), ("at 21", "2026-12-16", false, 21, 0), ("noon", "2026-12-16", false, 12, 0),
        ("12am", "2026-12-16", false, 0, 0), ("12pm", "2026-12-16", false, 12, 0), ("9:05am", "2026-12-16", false, 9, 5),
        ("tomorrow 9am", "2026-12-17", false, 9, 0), ("fri at 3pm", "2026-12-18", false, 15, 0),
        ("tonight 8pm", "2026-12-16", true, 20, 0), ("tonight at 8", "2026-12-16", true, 20, 0),
        ("6pm tomorrow", "2026-12-17", false, 18, 0), ("at 9am on friday", "2026-12-18", false, 9, 0),
        ("dec 25 at noon", "2026-12-25", false, 12, 0), ("next fri 10:15", "2026-12-25", false, 10, 15),
        ("tomorrow evening at 7", "2026-12-17", true, 19, 0),
    ])
    func times(_ text: String, _ day: String, _ evening: Bool, _ hour: Int, _ minute: Int) {
        #expect(parse(text) == ParsedWhen(d(day), evening: evening, reminder: TimeOfDay(hour: hour, minute: minute)), "\(text)")
    }

    @Test func sundayDependsOnFirstWeekday() {
        let sun = d("2026-12-20")
        let monday = parsingCalendar(firstWeekday: 2), sunday = parsingCalendar(firstWeekday: 1)
        #expect(parse("next week", today: sun, calendar: monday) == ParsedWhen(d("2026-12-21")))
        #expect(parse("next week", today: sun, calendar: sunday) == ParsedWhen(d("2026-12-27")))
        #expect(parse("next fri", today: sun, calendar: monday) == ParsedWhen(d("2026-12-25")))
        #expect(parse("next fri", today: sun, calendar: sunday) == ParsedWhen(d("2027-01-01")))
        #expect(parse("next sun", today: sun, calendar: monday) == ParsedWhen(d("2026-12-27")))
        #expect(parse("next sun", today: sun, calendar: sunday) == ParsedWhen(d("2026-12-27")))
        #expect(parse("fri", today: sun, calendar: sunday) == ParsedWhen(d("2026-12-25")))
        #expect(parse("sun", today: sun, calendar: sunday) == ParsedWhen(d("2026-12-27")))
        #expect(parse("weekend", today: sun) == ParsedWhen(sun))
        #expect(parse("next weekend", today: sun) == ParsedWhen(d("2026-12-26")))
        // Wednesday: the same either way.
        #expect(parse("next week", calendar: sunday) == ParsedWhen(d("2026-12-20")))
        #expect(parse("next fri", calendar: sunday) == ParsedWhen(d("2026-12-25")))
        // Saturday.
        let sat = d("2026-12-19")
        #expect(parse("this weekend", today: sat) == ParsedWhen(sat))
        #expect(parse("next weekend", today: sat) == ParsedWhen(d("2026-12-26")))
        #expect(parse("sat", today: sat) == ParsedWhen(d("2026-12-26")))
    }

    @Test func yearRolloverAndMonthEnds() {
        let nye = d("2026-12-31")
        #expect(parse("tomorrow", today: nye) == ParsedWhen(d("2027-01-01")))
        #expect(parse("next month", today: nye) == ParsedWhen(d("2027-01-01")))
        #expect(parse("in 1 month", today: nye) == ParsedWhen(d("2027-01-31")))
        #expect(parse("jan 1", today: nye) == ParsedWhen(d("2027-01-01")))
        #expect(parse("dec 30", today: nye) == ParsedWhen(d("2027-12-30")))
        #expect(parse("fri", today: nye) == ParsedWhen(d("2027-01-01")))
        #expect(parse("next week", today: nye) == ParsedWhen(d("2027-01-04")))
        #expect(parse("in 2 weeks", today: nye) == ParsedWhen(d("2027-01-14")))
        #expect(parse("in 1 month", today: d("2027-01-31")) == ParsedWhen(d("2027-02-28")))
        #expect(parse("in 1 month", today: d("2028-01-31")) == ParsedWhen(d("2028-02-29")))
        #expect(parse("next month", today: d("2027-01-31")) == ParsedWhen(d("2027-02-01")))
        #expect(parse("feb 29", today: d("2028-01-10")) == ParsedWhen(d("2028-02-29")))
        #expect(parse("feb 29", today: d("2028-03-01")) == ParsedWhen(d("2032-02-29")))
        #expect(parse("2028-02-29") == ParsedWhen(d("2028-02-29")))
        #expect(parse("the 31st", today: d("2027-02-10")) == ParsedWhen(d("2027-03-31")))
        #expect(parse("1y", today: d("2028-02-29")) == ParsedWhen(d("2029-02-28")))
    }

    @Test func suggestions() {
        func s(_ p: String, today: Day = wed) -> [ParsedWhen] { WhenParser.suggestions(p, today: today, calendar: cal) }
        #expect(s("").isEmpty)
        #expect(s("fr").first == ParsedWhen(d("2026-12-18")))
        #expect(s("tom").first == ParsedWhen(d("2026-12-17")))
        #expect(s("to").prefix(3) == [ParsedWhen(wed), ParsedWhen(wed, evening: true), ParsedWhen(d("2026-12-17"))])
        #expect(s("3") == [ParsedWhen(d("2026-12-19")), ParsedWhen(d("2027-01-06")), ParsedWhen(d("2027-03-16")),
                           ParsedWhen(d("2027-01-03")), ParsedWhen(wed, reminder: TimeOfDay(hour: 15)),
                           ParsedWhen(wed, reminder: TimeOfDay(hour: 3))])
        #expect(s("3 w") == [ParsedWhen(d("2027-01-06"))])
        #expect(s("in 2").first == ParsedWhen(d("2026-12-18")))
        #expect(s("25 de").first == ParsedWhen(d("2026-12-25")))
        #expect(s("dec") == (16...21).map { ParsedWhen(Day(year: 2026, month: 12, day: $0)) })
        #expect(s("jan").first == ParsedWhen(d("2027-01-01")))
        #expect(s("dec 2").prefix(3) == [ParsedWhen(d("2027-12-02")), ParsedWhen(d("2026-12-20")), ParsedWhen(d("2026-12-21"))])
        #expect(s("ju").prefix(2) == [ParsedWhen(d("2027-06-01")), ParsedWhen(d("2027-06-02"))])
        #expect(s("tomorrow 9") == [ParsedWhen(d("2026-12-17"), reminder: TimeOfDay(hour: 9)),
                                    ParsedWhen(d("2026-12-17"), reminder: TimeOfDay(hour: 21))])
        #expect(s("fri at 3") == [ParsedWhen(d("2026-12-18"), reminder: TimeOfDay(hour: 15)),
                                  ParsedWhen(d("2026-12-18"), reminder: TimeOfDay(hour: 3))])
        #expect(s("next").contains(ParsedWhen(d("2026-12-21"))))
        #expect(s("next").contains(ParsedWhen(d("2027-01-01"))))
        #expect(s("next f") == [ParsedWhen(d("2026-12-25"))])
        #expect(s("some") == [.someday])
        #expect(s("zzz").isEmpty)
        for p in ["t", "n", "1", "12", "m", "this", "s", "w", "d", "eve"] {
            let r = s(p)
            #expect(r.count <= 6, "\(p)")
            #expect(Set(r).count == r.count, "\(p)")
        }
    }

    @Test(arguments: [
        (ParsedWhen(Day("2026-12-16")!), "Today"),
        (ParsedWhen(Day("2026-12-16")!, evening: true), "This Evening"),
        (ParsedWhen(Day("2026-12-17")!), "Tomorrow"),
        (ParsedWhen(Day("2026-12-17")!, evening: true), "Tomorrow Evening"),
        (ParsedWhen.someday, "Someday"),
        (ParsedWhen(Day("2026-12-18")!), "Friday"),
        (ParsedWhen(Day("2026-12-22")!), "Tuesday"),
        (ParsedWhen(Day("2026-12-23")!), "Wed 23 Dec"),
        (ParsedWhen(Day("2027-01-09")!), "Sat 9 Jan"),
        (ParsedWhen(Day("2027-12-25")!), "Sat 25 Dec 2027"),
        (ParsedWhen(Day("2026-12-10")!), "Thu 10 Dec"),
        (ParsedWhen(Day("2026-12-17")!, reminder: TimeOfDay(hour: 18)), "Tomorrow at 6:00 PM"),
        (ParsedWhen(Day("2026-12-16")!, evening: true, reminder: TimeOfDay(hour: 20, minute: 30)), "This Evening at 8:30 PM"),
        (ParsedWhen(Day("2027-01-09")!, reminder: TimeOfDay(hour: 0, minute: 5)), "Sat 9 Jan at 12:05 AM"),
    ])
    func labels(_ when: ParsedWhen, _ expected: String) {
        #expect(WhenParser.label(when, today: wed, calendar: cal) == expected)
    }

    @Test func timeOfDay() throws {
        #expect(TimeOfDay("18:30") == TimeOfDay(hour: 18, minute: 30))
        #expect(TimeOfDay("9:05") == TimeOfDay(hour: 9, minute: 5))
        #expect(TimeOfDay("24:00") == nil)
        #expect(TimeOfDay("9:5") == nil)
        #expect(TimeOfDay(hour: 9, minute: 5).description == "09:05")
        #expect(TimeOfDay(hour: 12).label == "12:00 PM")
        #expect(TimeOfDay(hour: 9) < TimeOfDay(hour: 9, minute: 1))
        let json = try JSONEncoder().encode(TimeOfDay(hour: 7, minute: 45))
        #expect(String(decoding: json, as: UTF8.self) == "\"07:45\"")
        #expect(try JSONDecoder().decode(TimeOfDay.self, from: json) == TimeOfDay(hour: 7, minute: 45))
    }

    @Test func daysCountRightWhereMidnightIsSkipped() {
        // Chile's clocks go from midnight to 1:00, so that day starts at 1:00.
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = TimeZone(identifier: "America/Santiago")!
        let sunday = Day(year: 2026, month: 9, day: 6), monday = Day(year: 2026, month: 9, day: 7)
        #expect(santiago.component(.hour, from: sunday.date(calendar: santiago)) == 1, "the day this is about")
        #expect(sunday.days(until: monday, calendar: santiago) == 1 && monday.days(until: sunday, calendar: santiago) == -1)
        #expect(RepeatRule(unit: .day).nextWhen(completedOn: monday, previousWhen: sunday, calendar: santiago) == Day(year: 2026, month: 9, day: 8))
    }

    @Test func onlyDaysThatExist() {
        for s in ["2026-02-31", "2026-02-29", "2026-1-001", "2026-13-01", "2026-12-00", "-026-12-01", "2026-12-1"] { #expect(Day(s) == nil, "\(s)") }
        #expect(Day("2028-02-29") == Day(year: 2028, month: 2, day: 29))
    }
}
