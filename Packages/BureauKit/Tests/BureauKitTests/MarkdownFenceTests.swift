import Foundation
import Testing
@testable import BureauKit

/// Which lines are code: only a fence like the one that opened a block ends it.
struct MarkdownFenceTests {
    static let nested = "````\n```\n1. a\n1. b\n```\n````\n- after\n| a |\n|---|\n"

    @Test func onlyAFenceLikeTheFirstEndsCode() {
        let s = Self.nested as NSString, after = s.range(of: "- after").location
        #expect(MarkdownEditing.isInCode(s as String, at: s.range(of: "1. b").location) && !MarkdownEditing.isInCode(s as String, at: after))
        #expect(MarkdownFence.blocks(s).map(\.range) == [NSRange(location: 0, length: after)])
        #expect(MarkdownTable(s as String, at: after + 9) != nil && MarkdownTable("~~~\n```\n| a |\n|---|\n~~~\n", at: 9) == nil)
        for (text, isCode) in [("```\n~~~\nx", true), ("```\n``` js\nx", true), ("```js\n  ```  \nx", false), ("```\n`````\nx", false), ("~~~\r\n~~~\r\nx", false)] {
            #expect(MarkdownEditing.isInCode(text, at: text.utf16.count) == isCode, "\(text)")
        }
        #expect(RichText(markdown: Self.nested).blocks.filter { !$0.isBlank }.count == 3)
        #expect(MarkdownEditing.wrap("**", s as String, NSRange(location: 0, length: s.length))?.text.contains("1. **a**") == false)
        // A line that only looks like a fence moves as any other.
        #expect(MarkdownEditing.move("````\nx\n```\n````", NSRange(location: 5, length: 0), up: false)?.text == "```\nx\n")
        #expect(MarkdownEditing.move("````\nx\n````", NSRange(location: 5, length: 0), up: false) == nil)
    }

    /// A list the edit is nowhere in keeps the numbers it was given.
    @Test func otherListsKeepTheirNumbers() {
        func after(_ old: String, _ at: Int, _ new: String) -> [TextEdit] {
            MarkdownEditing.renumbering(from: old, to: (old as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: new), change: NSRange(location: at, length: 0), length: new.utf16.count, isCommand: false)
        }
        #expect(after("1. a\n1. b\n\n- x", 14, "\n- ") == [])
        #expect(after("- x\n\n1. a\n1. b", 3, "\n- y") == [])
        #expect(after("- x\n  1. a\n  1. b\n- z", 21, "\n- ") == [])
        #expect(after("1. a\n2. b\n3. c", 4, "\n2. ").count == 2)
    }

    /// Whatever is pasted, a tag in it is only words, and code stays in its fence and its quote.
    @Test func pastedTagsStayWords() {
        func paste(_ s: String) -> String { RichText(html: Data(s.utf8))?.markdown() ?? "" }
        #expect(paste("<p>a <i>&lt;</i>img src=x&gt; <b>b</b></p>") == "a \\<img src=x> **b**")
        #expect(paste("<p>a<i>\\</i>&lt;img src=x&gt; <b>b</b></p>").contains("\\\\\\<img"))
        for end in ["\r", "&#x2028;", "&#x2029;", "&#x85;", "\u{0B}"] {
            #expect(paste("<p>hi</p><blockquote><pre>x\(end)&lt;img src=x&gt;</pre></blockquote>") == "hi\n\n> ```\n> x\n> <img src=x>\n> ```", "\(end.debugDescription)")
        }
    }

    @Test func manyTablesAreQuickToPaste() {
        func time(_ n: Int) -> Duration { ContinuousClock().measure { _ = RichText(html: Data(String(repeating: "<table><tr><td>a</td></tr></table>", count: n).utf8)) } }
        _ = time(100)
        let few = time(4000), many = time(32000)
        #expect(many < few * 24, "\(few), then \(many) for eight times as many")
    }
}
