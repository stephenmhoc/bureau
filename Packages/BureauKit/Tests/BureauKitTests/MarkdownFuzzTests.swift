import Foundation
import Testing
@testable import BureauKit

/// Agents write notes, so a text can be anything. Nothing that reads one may crash on it, and every edit has to be of what's there.
@Suite struct MarkdownFuzzTests {
    static let bits = ["a", "b", " ", " ", "\n", "\n", "\r\n", "|", "|", "\\", "*", "**", "_", "`", "```", "~~~", "~~", "[", "]", "(", ")", "<", ">", "- ", "1. ", "2) ", "- [ ] ", "- [x] ", "> ", ">>", "# ", "---",
                       "| --- |", "|---|", ":", "://", "https://a.b/c", "bureau://show?id=6f1c1e7e-1111-4222-8333-444455556666", "bureau://connect?t=x", "😀", "é", "e\u{301}", "\t", "    ", "<br>",
                       "![x](bureau://attachment/6f1c1e7e-1111-4222-8333-444455556666)", "\u{2028}", "x", "10. ", "0. ", "\\|", "word"]

    @Test func anyTextCanBeReadAndEdited() {
        func random(_ n: Int) -> Int { Int.random(in: 0..<max(1, n)) }
        func some(_ n: Int) -> String { (0..<random(n)).map { _ in Self.bits.randomElement()! }.joined() }
        for _ in 0..<(ProcessInfo.processInfo.environment["FUZZ"].flatMap(Int.init) ?? 3000) {
            let text = some(40), s = text as NSString, a = random(s.length + 1), sel = NSRange(location: a, length: random(3) == 0 ? 0 : random(s.length - a + 1))
            func check(_ what: String, _ e: TextEdit?, in s: NSString? = nil) {
                if let e, e.range.location < 0 || NSMaxRange(e.range) > (s ?? text as NSString).length { Issue.record("\(what) is out of range: \(e.range) in \(text.debugDescription), \(sel)") }
            }
            for b in [MarkdownEditing.Block.body, .title, .bullet, .number, .check, .quote] { check("\(b)", MarkdownEditing.toggle(b, text, sel)) }
            for m in ["**", "*", "~~", "`"] { check(m, MarkdownEditing.wrap(m, text, sel)) }
            for n in [1, -1] { check("indent \(n)", MarkdownEditing.indent(text, sel, by: n)); check("move \(n)", MarkdownEditing.move(text, sel, up: n > 0)) }
            check("tick", MarkdownEditing.tick(text, sel))
            check("tick all", MarkdownEditing.tickAll(true, text, sel))
            check("move ticked", MarkdownEditing.moveTickedDown(text, sel))
            check("toggle check", MarkdownEditing.toggleCheck(text, at: a))
            check("return", MarkdownEditing.newline(text, sel))
            check("link", MarkdownEditing.link(text, pasting: "https://x.y", over: sel))
            check("insert table", MarkdownTable.inserting(in: text, at: sel)?.edit)
            _ = (MarkdownEditing.link(in: text, at: sel), MarkdownEditing.canLink(text, sel), MarkdownEditing.formatted(text, MarkdownEditing.copied(text, sel)), LinkTyping.query(text, at: a), RecordLink.shareable(text))
            let new = Self.bits.randomElement()!, now = s.replacingCharacters(in: sel, with: new) as NSString
            for e in MarkdownEditing.renumbering(from: text, to: now as String, change: sel, length: new.utf16.count, isCommand: random(2) == 0, isPaste: random(2) == 0) { check("renumber", e, in: now) }
            check("beside a table", MarkdownTable.protecting(s, sel, new, table: { MarkdownTable(s, at: $0)?.range }))
            let rich = RichText(markdown: text)
            _ = (rich.html(), rich.markdown(), rich.oneLine(), rich.cellWords())
            check("paste", rich.insertion(into: now as String, at: NSRange(location: min(a, now.length), length: 0)), in: now)
        }
    }
}
