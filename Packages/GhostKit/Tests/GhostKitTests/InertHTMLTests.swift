import Testing
@testable import GhostKit

struct InertHTMLTests {
    private func html(_ markdown: String) -> String {
        EntryBuilder.inertHTML(fromMarkdown: markdown) { $0.url.hasPrefix("https:") && !$0.isImage ? .to($0.url) : $0.isImage ? .link("https://example.com/image", words: "image") : .words($0.words) }
    }

    @Test func htmlInATextIsWords() {
        let html = html("a <b onclick=x>b</b>\n\n<script>\nfetch('/')\n</script>\n\n<img src=https://example.com/t.gif>\n\n- <iframe src=x></iframe>\n")
        #expect(!["<b ", "<b>", "<script", "<img", "<iframe"].contains(where: html.contains))
        #expect(html.contains("a &lt;b onclick=x&gt;b&lt;/b&gt;"))
        #expect(html.contains("&lt;script&gt;<br />\nfetch('/')<br />\n&lt;/script&gt;"))
    }

    @Test func linksAndImagesGoOnlyWhereTheyAreSentTo() {
        #expect(html("[go **now**](javascript:alert) <file:///etc/passwd>") == "<p>go now file:///etc/passwd</p>\n")
        #expect(html("[![pic](https://example.com/a.png)](https://example.com)") == "<p><a href=\"https://example.com\">image</a></p>\n")
        #expect(html("![x](https://example.com/t.gif \"title\")") == "<p><a href=\"https://example.com/image\">image</a></p>\n")
        #expect(html("[here](https://example.com \"\\\" onclick=x\")") == "<p><a href=\"https://example.com\" title=\"&quot; onclick=x\">here</a></p>\n")
        // Even one that's let through.
        #expect(!EntryBuilder.inertHTML(fromMarkdown: "[a](javascript:x)") { .to($0.url) }.contains("javascript"))
    }

    @Test func linesTablesAndTasksStay() {
        let html = html("one\ntwo\n\n- [x] done\n- [ ] not\n\n| a | b |\n|---|--:|\n| 1<br>2 | ~~2~~ |\n")
        #expect(html.contains("one<br />\ntwo") && html.contains("<th align=\"right\">b</th>") && html.contains("<del>2</del>"))
        #expect(html.contains("<td>1<br />\n2</td>"))
        #expect(html.contains("<input type=\"checkbox\" checked=\"\" disabled=\"\" />"))
    }
}
