import Foundation
import Testing
@testable import BureauKit

/// Bold, italic and strikethrough put on words and taken off again, whatever is there already.
struct MarkdownStylesTests {
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state &+= 0x9E37_79B9_7F4A_7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
    }

    /// What someone sees: the characters, marks that aren't marks among them, and how each looks.
    private func seen(_ text: String) -> [StyledLine.Unit] { StyledLine.seen(line(text).pieces) }
    private func line(_ text: String) -> StyledLine {
        let from = MarkdownLine(text).prefix
        return StyledLine(text as NSString, from: from, spans: MarkdownInline.spans(text, from: from))
    }

    private func toggled(_ mark: String, _ text: String, _ selection: NSRange) -> (String, NSRange)? {
        guard let e = MarkdownEditing.wrap(mark, text, selection) else { return nil }
        return ((text as NSString).replacingCharacters(in: e.range, with: e.text), e.selection ?? selection)
    }

    @Test func stylesThatOverlapStayApart() throws {
        let all = NSRange(location: 0, length: 15), (italic, _) = try #require(toggled("*", "hello **world**", all))
        #expect(seen(italic).allSatisfy { $0.unit == 32 || $0.style.contains(.italic) } && seen(italic).count == 11)
        let (plain, _) = try #require(toggled("**", italic, (italic as NSString).range(of: "world")))
        #expect(plain == "*hello world*")
        let (part, words) = try #require(toggled("**", "***one two three***", NSRange(location: 7, length: 3)))
        #expect(String(decoding: seen(part).map(\.unit), as: UTF16.self) == "one two three" && seen(part).allSatisfy { $0.unit == 32 || $0.style.contains(.italic) }, "\(part)")
        #expect((part as NSString).substring(with: words) == "two")
        #expect(try #require(toggled("**", part, words)).0 == "***one two three***")
        // Taking marks away doesn't make a list of the line.
        let (unlisted, _) = try #require(toggled("*", "_* a_*two", NSRange(location: 2, length: 0)))
        #expect(MarkdownLine(unlisted).prefix == 0 && seen(unlisted).map(\.unit) == Array("* a*two".utf16), "\(unlisted)")
    }

    /// Part of a word can be italic too, but a sum isn't, nor is a name with underscores.
    @Test func marksInTheMiddleOfAWord() {
        func kinds(_ s: String) -> [MarkdownInline.Kind] { MarkdownInline.spans(s).map(\.kind) }
        #expect(kinds("h*ell*o") == [.emphasis] && kinds("**Note:**this") == [.strong] && kinds("**a***b*") == [.strong, .emphasis])
        #expect(kinds("2*3*4 snake_case_name a * b *c") == [] && kinds("*a [b* c](https://a.com)").contains(.emphasis) == false)
    }

    /// Only the words chosen change, no mark is left standing, and doing it again undoes it.
    @Test func togglingTwiceChangesNothing() {
        let seed = UInt64.random(in: 0...UInt64.max)
        var random = Seeded(state: seed), done = 0, refused = 0
        let bits = ["one", "two ", " three", "a", " ", " ", "*", "**", "*", "**", "***", "_", "~~", " `co*de`", "[link *w*](https://a.com/x_y)", " https://a.com/b_c ", "é", "😀", ".", "(", "\"", "\\*", "2", "日本"]
        for n in 0..<(ProcessInfo.processInfo.environment["FUZZ"].flatMap(Int.init) ?? 6000) {
            let text = ["", "- ", "# ", ""].randomElement(using: &random)! + (0..<Int.random(in: 1...9, using: &random)).map { _ in bits.randomElement(using: &random)! }.joined(), s = text as NSString
            let line = MarkdownLine(text)
            guard line.kind != .table, line.kind != .rule, line.kind != .fence, s.length > line.prefix else { continue }
            let from = Int.random(in: line.prefix..<s.length, using: &random), selection = NSRange(location: from, length: Int.random(in: 1...(s.length - from), using: &random))
            let (mark, style) = [("**", StyledLine.Style.bold), ("*", .italic), ("~~", .strike)].randomElement(using: &random)!
            let styled = self.line(text), touched = styled.touched(by: selection).filter { !styled.pieces[$0].isSpace }
            // With only a cursor it's a word, or some styled ones, and the cursor stays in them.
            // Between two marks with nothing in them, they go.
            let isEmpty = from > line.prefix && "*_~".utf16.contains(s.character(at: from)) && s.character(at: from) == s.character(at: from - 1)
            if !isEmpty, let (now, caret) = toggled(mark, text, NSRange(location: from, length: 0)), now.utf16.count != s.length, !now.contains(mark + mark) {
                #expect(seen(now).map(\.unit) == seen(text).map(\.unit), "seed \(seed), \(n): \(mark) in \(text) at \(from) gave \(now)")
                #expect(caret.length == 0 && caret.location <= now.utf16.count)
            }
            guard !touched.isEmpty else { continue }
            done += 1
            guard let (once, chosen) = toggled(mark, text, selection) else { refused += 1; continue }
            let isOn = !touched.allSatisfy { styled.pieces[$0].style.contains(style) }
            var expected = styled.pieces
            for i in touched { if isOn { expected[i].style.insert(style) } else { expected[i].style.remove(style) } }
            #expect(seen(once) == StyledLine.seen(expected), "seed \(seed), \(n): \(mark) in \(text) at \(selection) gave \(once)")
            guard let (twice, again) = toggled(mark, once, chosen) else { refused += 1; continue }
            for i in touched { if isOn { expected[i].style.remove(style) } else { expected[i].style.insert(style) } }
            #expect(seen(twice) == StyledLine.seen(expected), "seed \(seed), \(n): \(mark) twice in \(text) at \(selection) gave \(once), then \(twice)")
            guard let (thrice, _) = toggled(mark, twice, again) else { refused += 1; continue }
            #expect(seen(thrice) == seen(once), "seed \(seed), \(n): \(mark) three times in \(text) at \(selection) gave \(once), \(twice), \(thrice)")
        }
        // Some things Markdown has no way to say, and then nothing happens.
        #expect(refused * 100 < done, "\(refused) of \(done), seed \(seed)")
    }

    @Test func aTablesDashesAreNeverStyled() throws {
        let text = "hello\n| a | b |\n|---|:-:|\n| 1 | - |\n", all = NSRange(location: 0, length: text.utf16.count)
        for mark in ["**", "*", "~~", "`"] {
            let edit = try #require(MarkdownEditing.wrap(mark, text, all)), new = (text as NSString).replacingCharacters(in: edit.range, with: edit.text)
            #expect(new == "\(mark)hello\(mark)\n| \(mark)a\(mark) | \(mark)b\(mark) |\n|---|:-:|\n| \(mark)1\(mark) | \(mark)-\(mark) |\n")
        }
    }
}
