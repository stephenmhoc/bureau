import BureauCore
import Foundation
import Testing
@testable import BureauKit

private let cal = parsingCalendar()
private func d(_ s: String) -> Day { Day(s)! }

struct ParsingRepeatTests {
    private func next(_ rule: RepeatRule, done: String, previous: String?, calendar: Calendar = cal) -> Day? {
        rule.nextWhen(completedOn: d(done), previousWhen: previous.map(d), calendar: calendar)
    }

    @Test func valueRoundTrip() throws {
        let rules = [
            RepeatRule(unit: .day),
            RepeatRule(mode: .afterCompletion, interval: 3, unit: .day),
            RepeatRule(interval: 2, unit: .week, weekdays: [2, 5], reminder: TimeOfDay(hour: 9), deadlineOffset: 2,
                       ends: .after(10), occurrence: 4),
            RepeatRule(unit: .month, monthDay: -1, ends: .on(d("2027-06-30"))),
            RepeatRule(unit: .month, ordinalWeekday: OrdinalWeekday(ordinal: 2, weekday: 3)),
            RepeatRule(interval: 2, unit: .year),
        ]
        for rule in rules {
            #expect(RepeatRule(rule.value) == rule)
            let json = try JSONEncoder().encode(rule)
            #expect(try JSONDecoder().decode(RepeatRule.self, from: json) == rule)
        }
        let v = RepeatRule(interval: 2, unit: .week, weekdays: [2, 5], reminder: TimeOfDay(hour: 9), ends: .after(3)).value
        #expect(v == .object(["mode": "schedule", "interval": 2, "unit": "week", "weekdays": .array([2, 5]),
                              "reminder": "09:00", "ends": .object(["after": 3]), "occurrence": 1]))
    }

    @Test func valueTolerance() {
        // Unknown keys are ignored; mode and interval default.
        #expect(RepeatRule(.object(["unit": "day", "colour": "red"])) == RepeatRule(unit: .day))
        #expect(RepeatRule(.object(["unit": "month", "monthDay": .null])) == RepeatRule(unit: .month))
        for bad: Value in [.null, "daily", .object([:]), .object(["unit": "fortnight"]),
                           .object(["unit": "day", "interval": 0]), .object(["unit": "day", "mode": "sometimes"]),
                           .object(["unit": "week", "weekdays": .array([8])]), .object(["unit": "month", "monthDay": 32]),
                           .object(["unit": "day", "reminder": "25:00"]), .object(["unit": "day", "ends": .object([:])]),
                           .object(["unit": "day", "interval": "2"])] {
            #expect(RepeatRule(bad) == nil, "\(bad)")
        }
    }

    @Test func afterCompletion() {
        let r = RepeatRule(mode: .afterCompletion, interval: 3, unit: .day)
        #expect(next(r, done: "2026-12-16", previous: "2026-12-10") == d("2026-12-19"))
        #expect(next(r, done: "2026-12-30", previous: nil) == d("2027-01-02"))
        #expect(next(RepeatRule(mode: .afterCompletion, interval: 2, unit: .week), done: "2026-12-16", previous: nil) == d("2026-12-30"))
        let monthly = RepeatRule(mode: .afterCompletion, unit: .month)
        #expect(next(monthly, done: "2027-01-31", previous: nil) == d("2027-02-28"))
        #expect(next(monthly, done: "2028-01-31", previous: nil) == d("2028-02-29"))
        #expect(next(RepeatRule(mode: .afterCompletion, unit: .year), done: "2028-02-29", previous: nil) == d("2029-02-28"))
    }

    @Test func scheduleDaily() {
        let daily = RepeatRule(unit: .day)
        #expect(next(daily, done: "2026-12-16", previous: "2026-12-16") == d("2026-12-17"))
        #expect(next(daily, done: "2026-12-31", previous: "2026-12-31") == d("2027-01-01"))
        // Late: skips missed days instead of creating them in the past.
        #expect(next(daily, done: "2026-12-20", previous: "2026-12-16") == d("2026-12-21"))
        // Early: never the same date again.
        #expect(next(daily, done: "2026-12-14", previous: "2026-12-16") == d("2026-12-17"))
        let every3 = RepeatRule(interval: 3, unit: .day)
        #expect(next(every3, done: "2026-12-20", previous: "2026-12-16") == d("2026-12-22"))
        #expect(next(every3, done: "2026-12-16", previous: "2026-12-18") == d("2026-12-21"))
        #expect(next(every3, done: "2026-12-16", previous: nil) == d("2026-12-19"))
    }

    @Test func scheduleWeekly() {
        let wedOnly = RepeatRule(unit: .week)
        #expect(next(wedOnly, done: "2026-12-18", previous: "2026-12-16") == d("2026-12-23"))
        #expect(next(wedOnly, done: "2027-01-05", previous: "2026-12-16") == d("2027-01-06"))
        let monThu2 = RepeatRule(interval: 2, unit: .week, weekdays: [2, 5])
        #expect(next(monThu2, done: "2026-12-14", previous: "2026-12-14") == d("2026-12-17"))
        #expect(next(monThu2, done: "2026-12-17", previous: "2026-12-17") == d("2026-12-28"))
        #expect(next(monThu2, done: "2026-12-29", previous: "2026-12-17") == d("2026-12-31"))
        let weekdays = RepeatRule(unit: .week, weekdays: [2, 3, 4, 5, 6])
        #expect(next(weekdays, done: "2026-12-18", previous: "2026-12-18") == d("2026-12-21"))
        #expect(next(weekdays, done: "2026-12-31", previous: "2026-12-31") == d("2027-01-01"))
        // A Sunday anchor is in different weeks depending on the first weekday.
        let mondays2 = RepeatRule(interval: 2, unit: .week, weekdays: [2])
        #expect(next(mondays2, done: "2026-12-20", previous: "2026-12-20", calendar: parsingCalendar(firstWeekday: 2)) == d("2026-12-28"))
        #expect(next(mondays2, done: "2026-12-20", previous: "2026-12-20", calendar: parsingCalendar(firstWeekday: 1)) == d("2026-12-21"))
    }

    @Test func scheduleMonthly() {
        let the31st = RepeatRule(unit: .month, monthDay: 31)
        #expect(next(the31st, done: "2027-01-31", previous: "2027-01-31") == d("2027-02-28"))
        #expect(next(the31st, done: "2027-02-28", previous: "2027-02-28") == d("2027-03-31"))
        #expect(next(the31st, done: "2028-01-31", previous: "2028-01-31") == d("2028-02-29"))
        #expect(next(the31st, done: "2026-12-31", previous: "2026-12-31") == d("2027-01-31"))
        let last = RepeatRule(unit: .month, monthDay: -1)
        var when = d("2027-01-31")
        var seen: [Day] = []
        for _ in 0..<4 {
            when = last.nextWhen(completedOn: when, previousWhen: when, calendar: cal)!
            seen.append(when)
        }
        #expect(seen == [d("2027-02-28"), d("2027-03-31"), d("2027-04-30"), d("2027-05-31")])
        // No monthDay: the current day, clamped.
        #expect(next(RepeatRule(unit: .month), done: "2027-01-15", previous: "2027-01-15") == d("2027-02-15"))
        #expect(next(RepeatRule(unit: .month), done: "2027-01-31", previous: "2027-01-31") == d("2027-02-28"))
        // Later in the same month when the day hasn't come yet.
        #expect(next(RepeatRule(unit: .month, monthDay: 15), done: "2027-01-10", previous: "2027-01-10") == d("2027-01-15"))
        // Late: next one after completion.
        #expect(next(RepeatRule(unit: .month, monthDay: 15), done: "2026-12-20", previous: "2026-10-15") == d("2027-01-15"))
        // Every 3 months keeps the grid from the anchor month.
        #expect(next(RepeatRule(interval: 3, unit: .month, monthDay: 1), done: "2027-05-02", previous: "2027-01-01") == d("2027-07-01"))
    }

    @Test func scheduleOrdinalWeekday() {
        let secondTuesday = RepeatRule(unit: .month, ordinalWeekday: OrdinalWeekday(ordinal: 2, weekday: 3))
        #expect(next(secondTuesday, done: "2027-01-12", previous: "2027-01-12") == d("2027-02-09"))
        #expect(next(secondTuesday, done: "2027-01-03", previous: "2027-01-03") == d("2027-01-12"))
        let lastFriday = RepeatRule(unit: .month, ordinalWeekday: OrdinalWeekday(ordinal: -1, weekday: 6))
        #expect(next(lastFriday, done: "2027-01-29", previous: "2027-01-29") == d("2027-02-26"))
        #expect(next(lastFriday, done: "2026-12-25", previous: "2026-12-25") == d("2027-01-29"))
        // A 5th Tuesday skips months without one.
        let fifthTuesday = RepeatRule(unit: .month, ordinalWeekday: OrdinalWeekday(ordinal: 5, weekday: 3))
        #expect(next(fifthTuesday, done: "2026-12-29", previous: "2026-12-29") == d("2027-03-30"))
    }

    @Test func scheduleYearly() {
        let yearly = RepeatRule(unit: .year)
        #expect(next(yearly, done: "2026-12-25", previous: "2026-12-25") == d("2027-12-25"))
        #expect(next(yearly, done: "2029-01-10", previous: "2026-12-25") == d("2029-12-25"))
        #expect(next(RepeatRule(interval: 2, unit: .year), done: "2026-12-25", previous: "2026-12-25") == d("2028-12-25"))
        #expect(next(yearly, done: "2028-02-29", previous: "2028-02-29") == d("2029-02-28"))
    }

    @Test func ends() {
        var rule = RepeatRule(unit: .day, deadlineOffset: 2, ends: .after(3))
        #expect(rule.occurrence == 1)
        let first = rule.next(completedOn: d("2026-12-16"), previousWhen: d("2026-12-16"), calendar: cal)!
        #expect(first.when == d("2026-12-17"))
        #expect(first.deadline == d("2026-12-19"))
        #expect(first.rule.occurrence == 2)
        let second = first.rule.next(completedOn: first.when, previousWhen: first.when, calendar: cal)!
        #expect(second.rule.occurrence == 3)
        #expect(second.rule.next(completedOn: second.when, previousWhen: second.when, calendar: cal) == nil)
        rule = RepeatRule(unit: .day, ends: .on(d("2026-12-20")))
        #expect(next(rule, done: "2026-12-19", previous: "2026-12-19") == d("2026-12-20"))
        #expect(next(rule, done: "2026-12-20", previous: "2026-12-20") == nil)
        #expect(RepeatRule(unit: .day).next(completedOn: d("2026-12-16"), previousWhen: nil, calendar: cal)?.deadline == nil)
    }

    @Test(arguments: [
        (RepeatRule(unit: .day), "Every day"),
        (RepeatRule(interval: 2, unit: .day), "Every 2 days"),
        (RepeatRule(unit: .week), "Every week"),
        (RepeatRule(unit: .week, weekdays: [5, 2]), "Weekly on Mon, Thu"),
        (RepeatRule(interval: 2, unit: .week, weekdays: [2, 5]), "Every 2 weeks on Mon, Thu"),
        (RepeatRule(unit: .week, weekdays: [1, 7]), "Weekly on Sat, Sun"),
        (RepeatRule(unit: .week, weekdays: [2, 3, 4, 5, 6]), "Every weekday"),
        (RepeatRule(unit: .month, monthDay: -1), "Monthly on the last day"),
        (RepeatRule(unit: .month, monthDay: 22), "Monthly on the 22nd"),
        (RepeatRule(interval: 3, unit: .month, monthDay: 11), "Every 3 months on the 11th"),
        (RepeatRule(unit: .month, ordinalWeekday: OrdinalWeekday(ordinal: 2, weekday: 3)), "Monthly on the 2nd Tuesday"),
        (RepeatRule(unit: .month, ordinalWeekday: OrdinalWeekday(ordinal: -1, weekday: 6)), "Monthly on the last Friday"),
        (RepeatRule(unit: .month), "Every month"),
        (RepeatRule(unit: .year), "Every year"),
        (RepeatRule(mode: .afterCompletion, interval: 3, unit: .day), "3 days after completion"),
        (RepeatRule(mode: .afterCompletion, unit: .week), "1 week after completion"),
        (RepeatRule(unit: .day, ends: .after(5)), "Every day, 5 times"),
        (RepeatRule(unit: .day, ends: .on(Day("2027-01-09")!)), "Every day, until 9 Jan 2027"),
    ])
    func summary(_ rule: RepeatRule, _ expected: String) {
        #expect(rule.summary == expected)
    }

    @Test(arguments: [
        ("daily", RepeatRule(unit: .day)),
        ("Every day", RepeatRule(unit: .day)),
        ("every other day", RepeatRule(interval: 2, unit: .day)),
        ("every 3 days", RepeatRule(interval: 3, unit: .day)),
        ("weekly", RepeatRule(unit: .week)),
        ("every week", RepeatRule(unit: .week)),
        ("every 2 weeks", RepeatRule(interval: 2, unit: .week)),
        ("fortnightly", RepeatRule(interval: 2, unit: .week)),
        ("every monday", RepeatRule(unit: .week, weekdays: [2])),
        ("every Mondays", RepeatRule(unit: .week, weekdays: [2])),
        ("every mon and thu", RepeatRule(unit: .week, weekdays: [2, 5])),
        ("every friday & monday", RepeatRule(unit: .week, weekdays: [2, 6])),
        ("every weekday", RepeatRule(unit: .week, weekdays: [2, 3, 4, 5, 6])),
        ("every weekend", RepeatRule(unit: .week, weekdays: [1, 7])),
        ("every 2 weeks on mon, thu", RepeatRule(interval: 2, unit: .week, weekdays: [2, 5])),
        ("weekly on tuesday", RepeatRule(unit: .week, weekdays: [3])),
        ("monthly", RepeatRule(unit: .month)),
        ("monthly on the 15th", RepeatRule(unit: .month, monthDay: 15)),
        ("every month on the 1st", RepeatRule(unit: .month, monthDay: 1)),
        ("monthly on the last day", RepeatRule(unit: .month, monthDay: -1)),
        ("monthly on the 2nd tuesday", RepeatRule(unit: .month, ordinalWeekday: OrdinalWeekday(ordinal: 2, weekday: 3))),
        ("every last friday", RepeatRule(unit: .month, ordinalWeekday: OrdinalWeekday(ordinal: -1, weekday: 6))),
        ("every first monday", RepeatRule(unit: .month, ordinalWeekday: OrdinalWeekday(ordinal: 1, weekday: 2))),
        ("every 15th", RepeatRule(unit: .month, monthDay: 15)),
        ("every 3 months on the 10th", RepeatRule(interval: 3, unit: .month, monthDay: 10)),
        ("yearly", RepeatRule(unit: .year)),
        ("annually", RepeatRule(unit: .year)),
        ("every year", RepeatRule(unit: .year)),
        ("3 days after done", RepeatRule(mode: .afterCompletion, interval: 3, unit: .day)),
        ("a week after completion", RepeatRule(mode: .afterCompletion, unit: .week)),
        ("every 2 months after completed", RepeatRule(mode: .afterCompletion, interval: 2, unit: .month)),
        ("daily at 9am", RepeatRule(unit: .day, reminder: TimeOfDay(hour: 9))),
        ("every monday at 18:30, 5 times", RepeatRule(unit: .week, weekdays: [2], reminder: TimeOfDay(hour: 18, minute: 30), ends: .after(5))),
        ("daily for 10 times", RepeatRule(unit: .day, ends: .after(10))),
    ])
    func parse(_ text: String, _ expected: RepeatRule) {
        #expect(RepeatRule.parse(text) == expected, "\(text)")
    }

    @Test(arguments: ["", "never", "every", "every blue moon", "daily on monday", "weekly on the 15th",
                      "monthly on purple", "after done", "every 0 days", "yearly on the 3rd", "every day on"])
    func parseRejects(_ text: String) {
        #expect(RepeatRule.parse(text) == nil, "\(text)")
    }

    @Test func aSeriesReturnsToItsDayAfterAShortMonth() throws {
        func series(_ phrase: String, from start: String, count: Int) throws -> [String] {
            var rule = try #require(RepeatRule.parse(phrase)), day = d(start), out: [String] = []
            for _ in 0..<count {
                let n = try #require(rule.next(completedOn: day, previousWhen: day, calendar: cal))
                (rule, day) = (n.rule, n.when)
                out.append(day.description)
            }
            return out
        }
        #expect(try series("every month", from: "2027-01-31", count: 4) == ["2027-02-28", "2027-03-31", "2027-04-30", "2027-05-31"])
        #expect(try series("every year", from: "2028-02-29", count: 5)
                == ["2029-02-28", "2030-02-28", "2031-02-28", "2032-02-29", "2033-02-28"])
        #expect(try series("every year", from: "2027-02-28", count: 2) == ["2028-02-28", "2029-02-28"])
        // No short month, no day pinned: moving an instance still moves the series.
        #expect(RepeatRule.parse("every month")?.next(completedOn: d("2027-01-21"), previousWhen: d("2027-01-21"), calendar: cal)?.rule.monthDay == nil)
    }
}
