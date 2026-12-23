import Foundation
import Testing
@testable import BureauKit

/// Lists, styles and lines as the editor's keys and menus change them. `|` is the cursor, or the ends of the selection.
struct MarkdownListTests {
    private static func parse(_ s: String) -> (text: String, selection: NSRange) {
        let parts = s.components(separatedBy: "|"), start = parts[0].utf16.count
        return (parts.joined(), NSRange(location: start, length: parts.count > 2 ? parts[1].utf16.count : 0))
    }

    private static func show(_ text: String, _ r: NSRange?) -> String {
        guard let r else { return text }
        let s = NSMutableString(string: text)
        if r.length > 0 { s.insert("|", at: NSMaxRange(r)) }
        s.insert("|", at: r.location)
        return s as String
    }

    /// An edit and the numbers put right after it, as the editors do it.
    private func run(_ s: String, isCommand: Bool = true, _ make: (String, NSRange) -> TextEdit?) -> String? {
        let (old, selection) = Self.parse(s)
        guard let e = make(old, selection) else { return nil }
        var new = (old as NSString).replacingCharacters(in: e.range, with: e.text), r = e.selection
        for x in MarkdownEditing.renumbering(from: old, to: new, change: e.range, length: e.text.utf16.count, isCommand: isCommand) {
            new = (new as NSString).replacingCharacters(in: x.range, with: x.text)
            func moved(_ p: Int) -> Int { p < NSMaxRange(x.range) || x.range.length == 0 && p < x.range.location ? p : p + x.text.utf16.count - x.range.length }
            r = r.map { NSRange(location: moved($0.location), length: moved(NSMaxRange($0)) - moved($0.location)) }
        }
        return Self.show(new, r)
    }

    private func enter(_ s: String) -> String? { run(s, isCommand: false) { MarkdownEditing.newline($0, $1) } }
    private func type(_ s: String, _ new: String) -> String? { run(s, isCommand: false) { _, r in TextEdit(r, new, selection: NSRange(location: r.location + new.utf16.count, length: 0)) } }
    private func tab(_ s: String, _ by: Int = 1) -> String? { run(s) { MarkdownEditing.indent($0, $1, by: by) } }
    private func move(_ s: String, up: Bool) -> String? { run(s) { MarkdownEditing.move($0, $1, up: up) } }
    private func wrap(_ mark: String, _ s: String) -> String? { run(s) { MarkdownEditing.wrap(mark, $0, $1) } }

    /// Moving puts lines in another order and never writes one twice, even past a code block that isn't closed.
    @Test func movingKeepsEveryLineOnce() {
        let parts = ["- item", "  ```", "  code", "last", "  ````", "```", "", "    - deeper", "1. one", "| a |", "|---|", "~~~"]
        var random = SystemRandomNumberGenerator(), texts = ["- item\n  ```\n  code\nlast", "- item\n  ````\n  code\n  ```\nmore\n"]
        for _ in 0..<5000 { texts.append((0..<Int.random(in: 2...8, using: &random)).map { _ in parts.randomElement()! }.joined(separator: "\n")) }
        // Lists number themselves again.
        func lines(_ s: String) -> [String] { s.components(separatedBy: "\n").map { $0.replacing(/^( *)\d+\./, with: { "\($0.output.1)1." }) }.sorted() }
        for text in texts {
            let at = Int.random(in: 0...text.utf16.count, using: &random)
            for (at, up) in [(at, true), (at, false), (2, false)] where at <= text.utf16.count {
                guard let e = MarkdownEditing.move(text, NSRange(location: at, length: 0), up: up) else { continue }
                let out = (text as NSString).replacingCharacters(in: e.range, with: e.text)
                #expect(lines(out) == lines(text), "\(text.debugDescription) at \(at), \(up ? "up" : "down"): \(out.debugDescription)")
            }
        }
    }

    @Test func numbersFollowWhatIsAddedAndRemoved() {
        #expect(enter("1. a|\n2. b\n3. c") == "1. a\n2. |\n3. b\n4. c")
        #expect(enter("5. |a\n6. b") == "5. \n6. |a\n7. b")
        #expect(type("1. a\n|2. b\n|3. c", "") == "1. a\n|2. c")
        #expect(type("|4. a\n|5. b\n6. c", "") == "|4. b\n5. c")
        #expect(type("9. a\n|11. x\n|12. y", "") == "9. a\n|10. y")
        // A list of its own keeps its start, and typing a number by hand is mine to do.
        #expect(enter("1. a|\n2. b\n\nText\n\n4. c\n5. d") == "1. a\n2. |\n3. b\n\nText\n\n4. c\n5. d")
        #expect(enter("1. a|\n2. b\n\n1. c\n2. d") == "1. a\n2. |\n3. b\n\n1. c\n2. d")
        #expect(enter("1. a|\n\n2. b\n\n3. c") == "1. a\n2. |\n\n3. b\n\n4. c")
        #expect(type("1. a\n|2|. b", "7") == "1. a\n7|. b")
        #expect(type("words|\n\n3. x", "\n") == "words\n|\n\n3. x")
        // In code they're only text.
        #expect(type("```\n1. a|\n2. b\n```", "\n2. x") == "```\n1. a\n2. x|\n2. b\n```")
        #expect(type("1. a\r\n|2. b\r\n|3. c", "") == "1. a\r\n|2. c")
    }

    @Test func eachLevelCountsForItself() {
        #expect(enter("1. a\n   1. x|\n   2. y\n2. b") == "1. a\n   1. x\n   2. |\n   3. y\n2. b")
        #expect(tab("1. a\n2. b|\n3. c") == "1. a\n   1. b|\n2. c")
        #expect(tab("1. a\n   1. x\n2. b|\n3. c") == "1. a\n   1. x\n   2. b|\n2. c")
        #expect(tab("1. a\n   1. x|\n   2. y\n2. b", -1) == "1. a\n2. x|\n   1. y\n3. b")
        // The item takes what's under it along, and a longer number takes more room.
        #expect(tab("- a\n- b|\n  - c\n- d") == "- a\n  - b|\n    - c\n- d")
        #expect(tab("9. a\n10. b\n11. |c") == "9. a\n10. b\n    1. |c")
        #expect(type("8. a\n|9. x\n|10. b\n    - c", "") == "8. a\n|9. b\n   - c")
        #expect(enter("9. a|\n10. b\n    - c\n99. d")?.hasPrefix("9. a\n10. |\n11. b\n    - c\n12. d") == true)
    }

    @Test func tabOnlyGoesUnderSomething() {
        #expect(tab("- a|\n- b") == nil)
        #expect(tab("words\n1. a|") == nil)
        #expect(tab("- a\n  - b|") == nil)
        #expect(tab("```\n- a\n- b|\n```") == nil)
        #expect(tab("- [ ] a\n- [ ] b|") == "- [ ] a\n  - [ ] b|")
        #expect(tab("\t- a\n\t- b|") == "\t- a\n\t\t- b|")
        #expect(tab("|- a\n- b\n- c|") == nil)
        #expect(tab("- a\n|- b\n- c|") == "- a\n  |- b\n  - c|")
        #expect(tab("  - a|", -1) == "- a|")
        #expect(tab("- a|", -1) == nil)
    }

    @Test func returnBeforeATickedItemLeavesItTicked() {
        #expect(enter("- [x] |done\n- [ ] b") == "- [ ] \n- [x] |done\n- [ ] b")
        #expect(enter("- [x] do|ne") == "- [x] do\n- [ ] |ne")
        #expect(enter("- a\r\n- b|\r\n") == "- a\r\n- b\r\n- |\r\n")
    }

    @Test func aStyleComesOffWhereTheCursorIs() {
        #expect(wrap("**", "a **wo|rd** here") == "a wo|rd here")
        #expect(wrap("**", "a **two wo|rds** here") == "a two wo|rds here")
        #expect(wrap("*", "***wo|rd***") == "**wo|rd**")
        #expect(wrap("**", "***wo|rd***") == "*wo|rd*")
        #expect(wrap("**", "*wo|rd*") == "***wo|rd***")
        #expect(wrap("*", "**two wo|rds**") == "**two *wo|rds***")
        #expect(wrap("~~", "~~go|ne~~") == "go|ne")
        #expect(wrap("`", "`co|de`") == "co|de")
        // On, type, off again.
        #expect(wrap("**", "a |") == "a **|**")
        #expect(wrap("**", "a **|**") == "a |")
        #expect(wrap("**", "a **word|**") == "a **word**|")
        #expect(wrap("**", "a **word**|") == "a **word|**")
        #expect(wrap("**", "```\nwo|rd\n```") == nil)
    }

    @Test func aSelectionIsAllOnOrAllOff() {
        #expect(wrap("**", "|one two|") == "**|one two|**")
        #expect(wrap("**", "**one |two| three**") == "**one** |two| **three**")
        #expect(wrap("**", "|**one** two|") == "**|one two|**")
        #expect(wrap("**", "|**one**|") == "|one|")
        #expect(wrap("*", "|**one**|") == "*|**one**|*")
        #expect(wrap("**", "|- one\n- two|") == "- **|one**\n- **two|**")
        #expect(wrap("**", "|- **one**\n- **two**|") == "- |one\n- two|")
        #expect(wrap("**", "see https://a.com/f|o|o now") == "see **https://a.com/f|o|o** now")
        #expect(wrap("**", "|a \r\nb|")?.replacingOccurrences(of: "|", with: "") == "**a** \r\n**b**")
    }

    @Test func linesFromWindowsAreLinesToo() {
        #expect(MarkdownEditing.isInCode("```\r\ncode\r\n```\r\ntext", at: 6))
        #expect(!MarkdownEditing.isInCode("```\r\ncode\r\n```\r\ntext", at: 17))
        #expect(run("- [ ] a\r\n- [ ] b|\r\n") { MarkdownEditing.tick($0, $1) } == "- [ ] a\r\n- [x] b|\r\n")
        #expect(move("a\r\nb|", up: true) == "b|\r\na")
    }

    @Test func linesMove() {
        #expect(move("a\nb|b\nc", up: true) == "b|b\na\nc")
        #expect(move("a|\nb", up: false) == "b\na|")
        #expect(move("a|\nb\n", up: true) == nil)
        #expect(move("a\nb|\n", up: false) == nil)
        #expect(move("a\n|b\nc|\nd", up: false) == "a\nd\n|b\nc|")
        // An item with what's under it, past a whole item.
        #expect(move("1. a\n   - x\n2. b|\n   - y\n3. c", up: true) == "1. b|\n   - y\n2. a\n   - x\n3. c")
        #expect(move("- a|\n  - x\n- b\n  - y", up: false) == "- b\n  - y\n- a|\n  - x")
        // A table and a code block in one piece.
        let table = "a\n| x |\n|---|\n| 1 |\n"
        let e = MarkdownEditing.move(table, NSRange(location: 0, length: 0), up: false)
        #expect(e?.text == "| x |\n|---|\n| 1 |\na\n")
        #expect(move("a|\n```\nx\n```\nb", up: false) == "```\nx\n```\na|\nb")
        #expect(move("```\nx|\ny\n```", up: false) == "```\ny\nx|\n```")
        #expect(move("```\nx|\ny\n```", up: true) == nil)
    }

    @Test func ticking() {
        #expect(run("|- [ ] a\n- [x] b|\n- [ ] c") { MarkdownEditing.tick($0, $1) } == "|- [x] a\n- [x] b|\n- [ ] c")
        #expect(run("|- [x] a\n- [x] b|\n- [ ] c") { MarkdownEditing.tick($0, $1) } == "|- [ ] a\n- [ ] b|\n- [ ] c")
        #expect(run("wor|ds") { MarkdownEditing.tick($0, $1) } == nil)
        let list = "- [ ] other\n\n- [ ] a|\n  - [x] b\n- [ ] c\nText\n- [ ] d"
        #expect(run(list) { MarkdownEditing.tickAll(true, $0, $1) } == "- [ ] other\n\n- [x] a|\n  - [x] b\n- [x] c\nText\n- [ ] d")
        #expect(run(list) { MarkdownEditing.tickAll(false, $0, $1) } == "- [ ] other\n\n- [ ] a|\n  - [ ] b\n- [ ] c\nText\n- [ ] d")
        #expect(run("- [x] a|\n  - [x] x\n  - [ ] y\n- [ ] b\n- [x] c\n- [ ] d") { MarkdownEditing.moveTickedDown($0, $1) }
            == "- [ ] b\n- [ ] d\n- [x] a|\n  - [ ] y\n  - [x] x\n- [x] c")
        #expect(run("- [ ] a|\n- [x] b") { MarkdownEditing.moveTickedDown($0, $1) } == nil)
    }

    /// Whatever is done to a list, no words are lost and doing it is one edit that fits the text.
    @Test func commandsKeepEveryWord() {
        let pieces = ["1. a\n", "2. b\n", "   1. c\n", "   - d\n", "- [x] e\n", "  - [ ] f\n", "\n", "words\n", "```\n", "| g |\n", "10. h\r\n", "\t- i\n", "    j\n"]
        func words(_ s: String) -> [Character] { s.filter { "abcdefghij".contains($0) }.sorted() }
        var random = SystemRandomNumberGenerator()
        for _ in 0..<4000 {
            let text = (0..<Int.random(in: 1...9)).map { _ in pieces.randomElement()! }.joined(), n = text.utf16.count
            let at = Int.random(in: 0...n, using: &random), r = NSRange(location: at, length: Bool.random() ? 0 : Int.random(in: 0...(n - at)))
            for (i, e) in [MarkdownEditing.indent(text, r, by: 1), MarkdownEditing.indent(text, r, by: -1), MarkdownEditing.move(text, r, up: true), MarkdownEditing.move(text, r, up: false),
                           MarkdownEditing.moveTickedDown(text, r), MarkdownEditing.tickAll(true, text, r), MarkdownEditing.tick(text, r), MarkdownEditing.toggle(.number, text, r), MarkdownEditing.wrap("*", text, r)].enumerated() {
                guard let e else { continue }
                var new = (text as NSString).replacingCharacters(in: e.range, with: e.text)
                if let s = e.selection { #expect(NSMaxRange(s) <= new.utf16.count, "\(i) \(text.debugDescription) \(r)") }
                for x in MarkdownEditing.renumbering(from: text, to: new, change: e.range, length: e.text.utf16.count, isCommand: true) { new = (new as NSString).replacingCharacters(in: x.range, with: x.text) }
                #expect(words(new) == words(text), "\(i) \(text.debugDescription) \(r) → \(new.debugDescription)")
            }
        }
    }
}
