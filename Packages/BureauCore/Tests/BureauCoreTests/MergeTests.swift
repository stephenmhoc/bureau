import Testing
@testable import BureauCore

@Suite struct MergeExamples {
    let base = "# Plan\n\nOne\nTwo\nThree\n\n| a | b |\n|---|---|\n| 1 | 2 |\n"

    @Test func trivialCases() {
        #expect(TextMerge.merge(base: base, current: base, incoming: base).text == base)
        let edited = base.replacingOccurrences(of: "Two", with: "Two!")
        #expect(TextMerge.merge(base: base, current: edited, incoming: base).text == edited)
        #expect(TextMerge.merge(base: base, current: base, incoming: edited).text == edited)
        #expect(TextMerge.merge(base: base, current: edited, incoming: edited).text == edited)
    }

    @Test func separateLinesBothApply() {
        let current = base.replacingOccurrences(of: "One", with: "One (me)")
        let incoming = base.replacingOccurrences(of: "| 1 | 2 |", with: "| 1 | 3 |")
        let r = TextMerge.merge(base: base, current: current, incoming: incoming)
        #expect(r.isClean)
        #expect(r.text == base.replacingOccurrences(of: "One", with: "One (me)").replacingOccurrences(of: "| 1 | 2 |", with: "| 1 | 3 |"))
    }

    @Test func adjacentLineEditsDontConflict() {
        let current = base.replacingOccurrences(of: "One", with: "Uno")
        let incoming = base.replacingOccurrences(of: "Two", with: "Dos")
        let r = TextMerge.merge(base: base, current: current, incoming: incoming)
        #expect(r.isClean)
        #expect(r.text.contains("Uno\nDos\n"))
    }

    @Test func sameLineDifferentlyIsAConflictAndCurrentWins() {
        let current = base.replacingOccurrences(of: "Two", with: "Two (mine)")
        let incoming = base.replacingOccurrences(of: "Two", with: "Two (agent)")
        let r = TextMerge.merge(base: base, current: current, incoming: incoming)
        #expect(r.conflicts == 1)
        #expect(r.text == current)
    }

    @Test func bothAppendingKeepsBoth() {
        let r = TextMerge.merge(base: base, current: base + "From the phone\n", incoming: base + "From the agent\n")
        #expect(r.isClean)
        #expect(r.text == base + "From the phone\nFrom the agent\n")
    }

    @Test func windowsLineEndings() {
        let r = TextMerge.merge(base: "a\r\n", current: "a\r\nb\n", incoming: "a\r\nc\r\n")
        #expect(r.isClean && r.text == "a\r\nb\nc\r\n")
        let cut = TextMerge.merge(base: "a\r\nb\r\n", current: "a!\r\nb\r\n", incoming: "a\r\nb\r\nc")
        #expect(cut.isClean && cut.text == "a!\r\nb\r\nc")
    }

    @Test func textWithoutFinalNewline() {
        let r = TextMerge.merge(base: "a\nb", current: "a!\nb", incoming: "a\nb!")
        #expect(r.isClean && r.text == "a!\nb!")
    }
}

/// Generated edits: the merge must never lose text silently.
@Suite struct MergeProperties {
    struct Rng: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return state
        }
    }

    static func randomDoc(_ rng: inout Rng) -> [String] {
        (0..<Int.random(in: 0...12, using: &rng)).map { _ in ["alpha", "beta", "gamma", "| x | y |", "", "- [ ] task"].randomElement(using: &rng)! }
    }

    /// Edits a document, tagging every new line with `tag` so we can find it later.
    static func edit(_ doc: [String], tag: String, _ rng: inout Rng) -> [String] {
        var d = doc
        var n = 0
        for _ in 0..<Int.random(in: 1...4, using: &rng) {
            n += 1
            let choice = d.isEmpty ? 0 : Int.random(in: 0..<3, using: &rng)
            switch choice {
            case 0: d.insert("\(tag)-\(n)", at: Int.random(in: 0...d.count, using: &rng))
            case 1: d.remove(at: Int.random(in: 0..<d.count, using: &rng))
            default: d[Int.random(in: 0..<d.count, using: &rng)] = "\(tag)-\(n)"
            }
        }
        return d
    }

    static func text(_ lines: [String]) -> String { lines.map { $0 + "\n" }.joined() }

    @Test func noInsertedLineIsLostWhenClean() {
        var rng = Rng(state: 0x9E37_79B9_7F4A_7C15)
        for _ in 0..<3000 {
            let base = Self.randomDoc(&rng)
            let a = Self.edit(base, tag: "A", &rng), b = Self.edit(base, tag: "B", &rng)
            let r = TextMerge.merge(base: Self.text(base), current: Self.text(a), incoming: Self.text(b))
            let merged = Set(TextMerge.lines(r.text).map { String($0.dropLast()) })
            // Lines a side added are in the result, unless the other side changed the same region (a conflict),
            // in which case the current side is kept whole.
            for line in a where line.hasPrefix("A-") && r.isClean { #expect(merged.contains(line)) }
            for line in b where line.hasPrefix("B-") && r.isClean { #expect(merged.contains(line), "lost \(line)") }
            if !r.isClean { #expect(r.text == Self.text(a) || a.filter { $0.hasPrefix("A-") }.allSatisfy(merged.contains)) }
        }
    }

    @Test func identitiesHold() {
        var rng = Rng(state: 42)
        for _ in 0..<2000 {
            let base = Self.text(Self.randomDoc(&rng))
            let a = Self.text(Self.edit(TextMerge.lines(base).map { String($0.dropLast()) }, tag: "A", &rng))
            #expect(TextMerge.merge(base: base, current: a, incoming: base).text == a)
            #expect(TextMerge.merge(base: base, current: base, incoming: a).text == a)
            #expect(TextMerge.merge(base: base, current: a, incoming: a).text == a)
        }
    }
}

/// Cases from the code review.
@Suite struct MergeRegressions {
    @Test func aLineAddedAfterAnUnterminatedLastLineStaysSeparate() {
        let r = TextMerge.merge(base: "a\n", current: "a\nb", incoming: "a\nc")
        #expect(r.text.contains("b\n") && r.text.contains("c"))
        #expect(!r.text.contains("bc"))
        let r2 = TextMerge.merge(base: "x\nc\n", current: "x\nc", incoming: "x\nc\nA89\n")
        #expect(!r2.text.contains("cA89"))
    }

    @Test func windowsLineEndingsSplitIntoLines() {
        #expect(TextMerge.lines("a\r\nb\r\n").count == 2)
        let r = TextMerge.merge(base: "a\r\nb\r\nc\r\n", current: "A\r\nb\r\nc\r\n", incoming: "a\r\nb\r\nC\r\n")
        #expect(r.isClean && r.text == "A\r\nb\r\nC\r\n")
    }

    @Test func hugeRewritesOnBothSidesKeepCurrent() {
        let base = (0..<3000).map { "b\($0)\n" }.joined()
        let a = (0..<3000).map { "a\($0)\n" }.joined(), b = (0..<3000).map { "c\($0)\n" }.joined()
        let r = TextMerge.merge(base: base, current: a, incoming: b)
        #expect(r.conflicts == 1 && r.text == a)
    }
}
