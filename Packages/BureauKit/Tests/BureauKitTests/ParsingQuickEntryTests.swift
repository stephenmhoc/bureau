import Foundation
import Testing
@testable import BureauKit

private let cal = parsingCalendar()
/// A Wednesday.
private let wed = Day("2026-12-16")!
private let containers = ["Q1 Roadmap", "Home", "Home Renovation", "Work"]
private let tags = ["Errand", "Waiting For", "urgent"]

private func q(_ text: String) -> QuickEntry {
    QuickEntryParser.parse(text, containers: containers, tags: tags, today: wed, calendar: cal)
}

struct ParsingQuickEntryTests {
    @Test func trailingWhen() {
        let e = q("Call mom tomorrow 6pm")
        #expect(e.title == "Call mom")
        #expect(e.when == ParsedWhen(Day("2026-12-17")!, reminder: TimeOfDay(hour: 18)))
        #expect(e.tokens == [.init(range: 9..<21, kind: .when)])

        #expect(q("Dinner next friday at 7pm").when == ParsedWhen(Day("2026-12-25")!, reminder: TimeOfDay(hour: 19)))
        #expect(q("Dinner next friday at 7pm").title == "Dinner")
        #expect(q("Meet Anna on friday").title == "Meet Anna")
        #expect(q("Meet Anna on friday").when == ParsedWhen(Day("2026-12-18")!))
        #expect(q("Pay rent next month").when == ParsedWhen(Day("2027-01-01")!))
        #expect(q("Water plants tonight").when == ParsedWhen(wed, evening: true))
        #expect(q("Book flights someday").when == .someday)
        #expect(q("Renew passport dec 25").when == ParsedWhen(Day("2026-12-25")!))
        #expect(q("Call mom, tomorrow").title == "Call mom")
        #expect(q("Call mom tomorrow.").when == ParsedWhen(Day("2026-12-17")!))
        #expect(q("Pay rent the 15th").when == ParsedWhen(Day("2027-01-15")!))
        #expect(q("Water plants this evening").when == ParsedWhen(wed, evening: true))
        #expect(q("Plan this weekend").when == ParsedWhen(Day("2026-12-19")!))
    }

    @Test(arguments: ["Read Monday newsletter", "tomorrow", "tomorrow call mom", "Enjoy the sun", "Plan the weekend",
                      "Watch season 3", "Buy may", "Fix my friday", "Call Sat", "Write chapter 12.25", "Learn C#", "Take a week",
                      "6pm"])
    func titlesLeftAlone(_ text: String) {
        let e = q(text)
        #expect(e.title == text)
        #expect(e.when == nil)
        #expect(e.tokens.isEmpty)
    }

    @Test func containers() {
        let e = q("Buy milk #home @errand")
        #expect(e.title == "Buy milk")
        #expect(e.container == "Home")
        #expect(e.tags == ["Errand"])
        #expect(e.tokens == [.init(range: 9..<14, kind: .container), .init(range: 15..<22, kind: .tag)])

        #expect(q("Plan #q1 roadmap review").container == "Q1 Roadmap")
        #expect(q("Plan #q1 roadmap review").title == "Plan review")
        #expect(q("Paint #home renovation").container == "Home Renovation")
        #expect(q("Paint #home renovation").title == "Paint")
        #expect(q("Fix #Work, then rest").container == "Work")
        #expect(q("Fix #Work, then rest").title == "Fix , then rest")
        // Unmatched or not at a word start: left in the title.
        for text in ["Do #homework stuff", "Learn C# basics", "See https://x.com/#home", "Plan #q1 roadmapping"] {
            #expect(q(text).container == nil, "\(text)")
            #expect(q(text).title == text, "\(text)")
        }
        // Only the first match counts.
        let two = q("Move #home #work")
        #expect(two.container == "Home")
        #expect(two.title == "Move #work")
    }

    @Test func tagsMatchOrKeepAsTyped() {
        #expect(q("Pick up @newTag").tags == ["newTag"])
        #expect(q("Pick up @newTag").title == "Pick up")
        #expect(q("@URGENT fix it").tags == ["urgent"])
        #expect(q("@URGENT fix it").title == "fix it")
        let w = q("@waiting for reply from Sam")
        #expect(w.tags == ["Waiting For"])
        #expect(w.title == "reply from Sam")
        #expect(q("Email bob@example.com").tags.isEmpty)
        #expect(q("Email bob@example.com").title == "Email bob@example.com")
        #expect(q("Buy @errand stamps @Errand @x.").tags == ["Errand", "x"])
        #expect(q("Lone @ sign").tags.isEmpty)
        #expect(q("Lone @ sign").title == "Lone @ sign")
        let both = q("Call mom @home tomorrow")
        #expect(both.tags == ["home"])
        #expect(both.when == ParsedWhen(Day("2026-12-17")!))
        #expect(both.title == "Call mom")
    }

    @Test func deadlines() {
        #expect(q("Submit report !fri").deadline == Day("2026-12-18"))
        #expect(q("Submit report !fri").title == "Submit report")
        #expect(q("Submit report !fri").tokens == [.init(range: 14..<18, kind: .deadline)])
        #expect(q("Taxes !dec 25 now").deadline == Day("2026-12-25"))
        #expect(q("Taxes !dec 25 now").title == "Taxes now")
        #expect(q("Pay rent due fri").deadline == Day("2026-12-18"))
        #expect(q("Pay rent due fri").title == "Pay rent")
        #expect(q("Ship deadline dec 25").deadline == Day("2026-12-25"))
        #expect(q("File taxes due by fri").deadline == Day("2026-12-18"))
        #expect(q("File taxes due by fri").title == "File taxes")
        #expect(q("Due fri: send invoice").deadline == Day("2026-12-18"))
        // A deadline and a when together.
        let e = q("Pay rent due fri #home tomorrow")
        #expect(e.deadline == Day("2026-12-18"))
        #expect(e.when == ParsedWhen(Day("2026-12-17")!))
        #expect(e.container == "Home")
        #expect(e.title == "Pay rent")
        #expect(e.tokens.map(\.kind) == [.deadline, .container, .when])
        // Not deadlines.
        #expect(q("Pay dues").deadline == nil)
        #expect(q("Wow! great").deadline == nil)
        #expect(q("Pay rent !tonight").deadline == nil)
    }

    @Test func offsetsAreCharacters() {
        let e = q("🎉 Party tomorrow")
        #expect(e.title == "🎉 Party")
        #expect(e.tokens == [.init(range: 8..<16, kind: .when)])
        let tag = q("Café @naïve")
        #expect(tag.tags == ["naïve"])
        #expect(tag.tokens == [.init(range: 5..<11, kind: .tag)])
    }

    @Test func whenAcrossATag() {
        let e = q("Call mom tomorrow @errand 6pm")
        #expect(e.when == ParsedWhen(Day("2026-12-17")!, reminder: TimeOfDay(hour: 18)))
        #expect(e.title == "Call mom")
        #expect(e.tokens.map(\.kind) == [.when, .tag, .when])
    }

    @Test func whitespaceTidied() {
        #expect(q("  Buy   milk  ").title == "Buy milk")
        #expect(q("").title == "")
        #expect(q("").when == nil)
    }

    @Test func aLiteralPrefixIsNotRead() {
        func filled(_ text: String, _ literal: String) -> QuickEntry {
            QuickEntryParser.parse(text, literalPrefix: literal.count, containers: ["Home", "Work"], tags: ["urgent"], today: wed, calendar: cal)
        }
        let title = "Meeting #Work @urgent !fri tomorrow"
        #expect(filled(title, title) == QuickEntry(title: title))
        let e = filled(title + " #Home dec 25", title)
        #expect(e.title == title)
        #expect(e.container == "Home")
        #expect(e.when == ParsedWhen(Day("2026-12-25")!))
        #expect(e.deadline == nil && e.tags.isEmpty)
        #expect(e.tokens == [.init(range: 36..<41, kind: .container), .init(range: 42..<48, kind: .when)])
        #expect(filled("Plan the weekend", "").title == "Plan the weekend")
    }

    @Test func aLiteralPrefixMayEndInASpace() {
        let e = QuickEntryParser.parse("Meeting #Work tomorrow", literalPrefix: 14, containers: ["Work"], tags: [], today: wed, calendar: cal)
        #expect(e == QuickEntry(title: "Meeting #Work", when: ParsedWhen(Day("2026-12-17")!), tokens: [.init(range: 14..<22, kind: .when)]))
        #expect(QuickEntryParser.parse("  tomorrow", literalPrefix: 2, containers: [], tags: [], today: wed, calendar: cal).title == "tomorrow")
    }

    @Test func aDeadlineAroundAListClaimsOnlyItsOwnWords() {
        let e = q("Submit due #Work dec 25")
        #expect(e.deadline == Day("2026-12-25") && e.container == "Work" && e.title == "Submit")
        #expect(e.tokens == [.init(range: 7..<10, kind: .deadline), .init(range: 11..<16, kind: .container), .init(range: 17..<23, kind: .deadline)])
    }
}
