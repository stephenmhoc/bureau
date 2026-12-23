import Foundation
import Testing
@testable import BureauKit

/// Pasting from other apps and copying to them.
struct RichTextTests {
    private func paste(_ html: String) -> String? { RichText(html: Data(html.utf8))?.markdown() }

    @Test func aWebPage() {
        #expect(paste("""
            <meta charset='utf-8'><h2 class="x">The <a href="https://example.com/a_(b)">plan</a></h2>
            <p>Some <strong>bold </strong>and <em>italic</em> words,&nbsp;with <del>one</del>
            gone &amp; <code>a_b</code>.<br>Next line</p><p>Second</p>
            <ul><li>One<ul><li>Deep</li></ul></li><li><p>Two</p><p>more</p></li></ul>
            <ol start="3"><li>Three<li>Four</ol><hr>
            <blockquote><p>Said</p><p>twice</p></blockquote>
            <pre><code class="language-swift">let a = "`"
              b
            </code></pre>
            """) == """
            ## The [plan](https://example.com/a_(b))

            Some **bold** and *italic* words, with ~~one~~ gone & `a_b`.
            Next line

            Second

            - One
              - Deep
            - Two

              more
            3. Three
            4. Four

            ---

            > Said
            >
            > twice

            ```swift
            let a = "`"
              b
            ```
            """)
    }

    @Test func googleDocs() {
        #expect(paste("""
            <meta charset="utf-8"><b style="font-weight:normal;" id="docs-internal-guid-1"><h1 dir="ltr"><span style="font-weight:400;">Title</span></h1>
            <p dir="ltr" style="line-height:1.38;margin-top:0pt;margin-bottom:0pt;"><span style="font-weight:700;font-style:normal">Bold</span><span style="font-weight:400"> and </span><span style="font-weight:700;font-style:italic">both</span></p><br />
            <ul style="margin-top:0"><li dir="ltr" role="checkbox" aria-checked="true" aria-level="1"><img src="data:image/png;base64,AAAA" alt="checked" aria-roledescription="checkbox" /><p dir="ltr" role="presentation"><span>Done</span></p></li>
            <li role="checkbox" aria-checked="false"><p role="presentation">Not</p></li><ul><li aria-level="2"><p>Under</p></li></ul></ul></b>
            """) == "# Title\n\n**Bold** and ***both***\n\n- [x] Done\n- [ ] Not\n  - Under")
    }

    @Test func word() {
        #expect(paste("""
            <html xmlns:o="urn"><head><style><!-- p {x} --></style><!--[if gte mso 9]><xml>junk</xml><![endif]--></head><body><!--StartFragment-->
            <p class=MsoListParagraphCxSpFirst style='text-indent:-.25in;mso-list:l0 level1 lfo1'><![if !supportLists]><span style='font-family:Symbol'><span style='mso-list:Ignore'>·<span style='font:7.0pt "Times"'>&nbsp;&nbsp; </span></span></span><![endif]>First <b>one</b><o:p></o:p></p>
            <p class=MsoListParagraphCxSpMiddle style='mso-list:l0 level2 lfo1'><span style='mso-list:Ignore'>1.<span>&nbsp; </span></span>Under it</p>
            <p class=MsoNormal><o:p>&nbsp;</o:p></p><p class=MsoNormal>After</p><!--EndFragment--></body></html>
            """) == "- First **one**\n  1. Under it\n\nAfter")
    }

    @Test func mailAndTables() {
        #expect(paste("<div>One</div><div><br></div><div><b>Two</b></div><div>Three</div><blockquote type=\"cite\"><div>Quoted</div></blockquote>") == "One\n\n**Two**\nThree\n\n> Quoted")
        #expect(paste("<table><tr><th>A</th><th>B</th></tr><tr><td>1 | 2</td><td><b>x</b><br>y</td></tr><tr><td>only</td></tr></table>") == "| A | B |\n| --- | --- |\n| 1 \\| 2 | **x** y |\n| only |  |")
        // Tables that only lay out a message are its words.
        #expect(paste("<table><tr><td><table><tr><td><h1>Hi</h1></td><td></td></tr></table></td></tr><tr><td>There, <i>you</i></td></tr></table>") == "# Hi\n\nThere, *you*")
    }

    @Test func plainAndCodeStayPlain() {
        #expect(paste("<p>Only words</p><p>and more</p>") == nil)
        #expect(paste("<meta charset='utf-8'><div style=\"color:#fff;font-family:Menlo, Monaco, 'Courier New', monospace;font-weight:normal;white-space:pre;\"><div><span style=\"color:#c00;font-weight:bold\">import</span><span> AppKit</span></div></div>") == nil)
        #expect(paste("<pre style=\"font-family:'JetBrains Mono',monospace\"><span style=\"color:red\">let</span> a</pre>") == nil)
        // A note's own copy has its Markdown beside it.
        #expect(paste(RichText(markdown: "**a**").html()) == nil)
    }

    @Test func nothingHarmfulComesIn() {
        #expect(paste("<b>a</b> <a href=\"javascript:alert(1)\">b</a> <a href=\"file:///etc/hosts\">c</a> <a href=\"bureau://add?title=x\">d</a><script>alert('</b>')</script><style>x</style><iframe src=\"https://a.com\">z</iframe><span style=\"display:none\">hidden</span>") == "**a** b c d")
        // An image is never fetched: one that says what it is becomes a link, and a tracker nothing.
        #expect(paste("<p>x</p><img src=\"https://t.example/p.gif\"><img alt=\"A chart\" src=\"https://e.example/c.png\"><img alt=\"y\" src=\"cid:1\">") == "x\n\n[A chart](https://e.example/c.png)")
        #expect(paste("a<sup><a href=\"https://a.com/#n\">[1] *x*</a></sup>") == "a[\\[1\\] \\*x\\*](https://a.com/#n)")
        // Words that look like Markdown or HTML stay words.
        #expect(paste("<b>x</b> *not* ![p](bureau://attachment/1) snake_case 2 * 3 &lt;script&gt;") == "**x** \\*not\\* !\\[p](bureau://attachment/1) snake_case 2 * 3 \\<script>")
    }

    /// However it's broken, it's read once and quickly.
    @Test func hostilePagesAreReadQuickly() {
        let many = 100_000
        for html in [String(repeating: "<div><b>", count: many) + "x", String(repeating: "<table><tr><td>", count: many) + "x", String(repeating: "<ul><li>a", count: many), "<b>" + String(repeating: "**a ", count: many),
                     "<b>" + String(repeating: "[", count: many * 2), "<b>x</b>" + String(repeating: "</div>", count: many), String(repeating: "<", count: many) + "<b>x</b>", "<b " + String(repeating: "a=b ", count: many),
                     "<b>x</b><!-- never ends", "<b>x<p title=\"never ends", "<table>" + String(repeating: "<tr><td>a<td>b", count: many), "<b>" + String(repeating: "`a", count: many), "<b>" + String(repeating: "&#x110000;&#0;&bad", count: many)] {
            let took = ContinuousClock().measure { _ = paste(html) }
            #expect(took < .seconds(5), "\(html.prefix(40)): \(took)")
        }
    }

    @Test func aCopyIsHTMLOfWhatShows() {
        let id = "0190aaaa-bbbb-7ccc-8ddd-eeeeffff0000"
        let html = RichText(markdown: "# T\n\none **two *x***\nnext\n\n- [ ] a\n- [x] b\n  1. c\n\n![Photo](bureau://attachment/\(id))\n\n[list](bureau://show?id=today) [w](https://a.com/?a=1&b=2) <script>\n\n> q\n\n| a | b |\n|---|---|\n| c | `d` |\n\n```\n<x>\n```").html()
        #expect(html.hasSuffix("""
            <body><h1>T</h1><p>one <b>two </b><b><i>x</i></b><br>next</p><ul style="list-style-type:none"><li>\u{2610} a</li><li>\u{2611} b<ol><li>c</li></ol></li></ul><p>Photo</p><p>list <a href="https://a.com/?a=1&amp;b=2">w</a> &lt;script&gt;</p><blockquote><p>q</p></blockquote><table border="1" cellspacing="0" cellpadding="4" style="border-collapse:collapse"><tr><th>a</th><th>b</th></tr><tr><td>c</td><td><code>d</code></td></tr></table><pre><code>&lt;x&gt;</code></pre></body></html>
            """))
        #expect(!html.contains("bureau://") && !html.contains("<img"))
        // Some words of a line are only words, not a paragraph.
        #expect(RichText(markdown: "a **b**").html().contains("<body>a <b>b</b></body>"))
    }

    /// What a copy says, read back as another app's page, is the same note.
    @Test func thereAndBack() {
        for note in ["## Head\n\nSome **bold *both*** and `co|de` ~~no~~\nnext line\n\nmore", "- a\n  - b\n    1. c\n    2. d\n- [x] e\n  - [ ] f", "5. a\n6. b", "> q\n>\n> **r**", "| a | b |\n| --- | --- |\n| c \\| d | *e* |",
                     "```\nlet a = 1\n\n  b\n```", "https://example.com/a_b_c and [x](https://en.wikipedia.org/wiki/A_(b))\n\n**b**", "a \\*b\\* **c**"] {
            let html = RichText(markdown: note).html().replacingOccurrences(of: RichText.generator, with: "")
            #expect(paste(html) == note, "\(html)")
        }
    }

    @Test func pastesGoWhereTheyFit() throws {
        func insert(_ html: String, _ text: String) throws -> String {
            let at = text.components(separatedBy: "|"), old = at.joined(), r = NSRange(location: at[0].utf16.count, length: at.count > 2 ? at[1].utf16.count : 0)
            let e = try #require(RichText(html: Data(html.utf8))).insertion(into: old, at: r)
            let new = NSMutableString(string: old)
            new.replaceCharacters(in: e.range, with: e.text)
            new.insert("|", at: try #require(e.selection).location)
            return new as String
        }
        let list = "<ul><li>a</li><li>b</li></ul>"
        #expect(try insert("<b>x</b>", "one |two| three") == "one **x**| three")
        #expect(try insert(list, "") == "- a\n- b|")
        #expect(try insert(list, "words| more") == "words\n\n- a\n- b|\n more")
        #expect(try insert(list, "- z\n  - |") == "- z\n  - a\n  - b|")
        #expect(try insert(list, "- z|\n- y") == "- z\n- a\n- b|\n- y")
        #expect(try insert("<h1>T</h1><p>x</p>", "a\r\n|\r\n") == "a\r\n# T\r\n\r\nx|\r\n")
        #expect(MarkdownEditing.isLiteral("a `b c` d", at: 4) && !MarkdownEditing.isLiteral("a `b c` d", at: 1) && MarkdownEditing.isLiteral("```\n\n```", at: 4))
    }

    @Test func partOfANoteIsCopiedWithItsLook() {
        func copy(_ s: String) -> (plain: String, body: String) {
            let p = s.components(separatedBy: "|"), text = p.joined(), r = MarkdownEditing.copied(text, NSRange(location: p[0].utf16.count, length: p[1].utf16.count))
            return ((text as NSString).substring(with: r), String(MarkdownEditing.formatted(text, r).split(separator: "<body>")[1].dropLast(14)))
        }
        #expect(copy("a **b|ol|d** c") == ("ol", "<b>ol</b>"))
        #expect(copy("a **|bold|** c") == ("bold", "<b>bold</b>"))
        #expect(copy("a |b **bo|ld** c") == ("b **bo", "b <b>bo</b>"))
        #expect(copy("- [ ] |a\n- [x] b|") == ("- [ ] a\n- [x] b", "<ul style=\"list-style-type:none\"><li>\u{2610} a</li><li>\u{2611} b</li></ul>"))
        #expect(copy("[w|or|d](https://a.com)") == ("or", "<a href=\"https://a.com\">or</a>"))
        #expect(copy("```\n|a *b* c|\n```") == ("a *b* c", "<pre><code>a *b* c</code></pre>"))
    }

    @Test func marksInLinesAreFoundOnce() {
        func kinds(_ s: String) -> [String] { MarkdownInline.spans(s).map { "\($0.kind)".prefix { $0 != "(" } + ":" + (s as NSString).substring(with: $0.inner) } }
        #expect(kinds("https://en.wikipedia.org/wiki/Foo_(bar)_baz, _x_") == ["address:https://en.wikipedia.org/wiki/Foo_(bar)_baz", "emphasis:x"])
        #expect(kinds("(https://a.com/_a_/b).") == ["address:https://a.com/_a_/b"])
        #expect(kinds("[w](https://a.com/x_(y)_z) *i*") == ["link:w", "emphasis:i"])
        #expect(kinds("**https://a.com/x_**") == ["address:https://a.com/x", "strong:https://a.com/x_"])
        #expect(kinds("***w***") == ["strong:*w*", "emphasis:w"])
        #expect(kinds("**a *b***") == ["strong:a *b*", "emphasis:b"])
        #expect(kinds("*a **b** c*") == ["strong:b", "emphasis:a **b** c"])
        #expect(kinds("\\*a* `\\` *b*") == ["code:\\", "escape:*", "emphasis:b"])
        #expect(kinds("snake_case_name 2*3*4") == [])
        #expect(kinds("[\\[1\\]](https://a.com)") == ["escape:[", "escape:]", "link:\\[1\\]"])
    }

    @Test func oddPastesAreReadRight() {
        #expect(paste("<p style=\"mso-list:l0 level0\"><b>a</b></p>") == "- **a**")
        #expect(paste("<blockquote><table><tr><td><b>hi</b></td></tr></table></blockquote>") == "> **hi**")
        // A backslash that was there stays one, and what's after it isn't a mark.
        let written = paste("<b>x</b> \\*b\\*") ?? ""
        #expect(RichText(markdown: written).blocks.first?.runs.map(\.text).joined() == "x \\*b\\*")
        #expect(MarkdownEditing.isLiteral("a `` b", at: 3) && !MarkdownEditing.isLiteral("a b", at: 1))
    }

    @Test func spacesAtTheEndsOfACopyDontShowItsMarks() {
        let text = "**one two three**"
        for (r, body) in [(NSRange(location: 6, length: 4), "<b>two</b> "), (NSRange(location: 5, length: 4), " <b>two</b>")] {
            #expect(MarkdownEditing.formatted(text, r).contains("<body>\(body)</body>"))
        }
    }

    @Test func aStyleAcrossCellsIsLeftAlone() {
        for text in ["| **a | b** |", "| `a | b` |"] {
            let r = NSRange(location: 0, length: text.utf16.count)
            for mark in ["*", "**", "`"] { _ = MarkdownEditing.wrap(mark, text, r) }
        }
    }

    /// Words from elsewhere stay words, whatever backslashes and backticks they have, and however many marks.
    @Test func pastedWordsAreNeverMarkup() {
        let tag = "\\<img src=x>", many = String(repeating: "*", count: 4000)
        for words in ["`\(tag)`", "`![t](https://a.com/p.png)`", "`[t](https://a.com)`", "``a `\(tag)` b``", "`**b**`", "``a`", "run ``x` now", "```a``b`", many + tag, many + "[t](https://a.com)", many + "**b**", "\\\\\(tag)"] {
            let out = MarkdownInline.literal(words), s = out as NSString
            #expect(MarkdownInline.spans(out).allSatisfy { if case .escape = $0.kind { true } else if case .address = $0.kind { true } else { false } }, "\(out.suffix(60))")
            for i in 0..<s.length where s.character(at: i) == 60 {
                var before = 0
                while i - before > 0, s.character(at: i - before - 1) == 92 { before += 1 }
                #expect(!before.isMultiple(of: 2), "\(out.suffix(60))")
            }
            // And read as they were.
            if words.count < 1000 { #expect(out.replacing(/\\([!-\/:-@\[-`{-~])/) { String($0.output.1) } == words) }
        }
    }

    /// Nor when taking one address away brings the ends of another together, or it's inside a link to the web.
    @Test func noAddressOfBureausIsLeftInAPage() {
        let split = "burea<bureau://x>u://connect?server=https://s.example&token=abc"
        for text in [split, "a **\(split)** b", "```\n\(split)\n```", "[x](https://example.com/?next=bureau://connect?token=abc)", "| a |\n|---|\n| \(split) |"] {
            let html = RichText(markdown: text).html()
            #expect(!html.contains("abc") && !html.lowercased().contains("bureau:"), "\(html)")
        }
        #expect(RichText(markdown: "[x](https://example.com/?a=1)").html().contains("<a href=\"https://example.com/?a=1\">x</a>"))
    }
}
