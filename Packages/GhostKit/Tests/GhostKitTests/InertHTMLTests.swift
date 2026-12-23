import Testing
@testable import GhostKit

struct InertHTMLTests {
    @Test func htmlInATextIsWords() {
        let html = EntryBuilder.inertHTML(fromMarkdown: "a <b onclick=x>b</b>\n\n<script>\nfetch('/')\n</script>\n\n<img src=https://example.com/t.gif>\n\n[go](javascript:alert) <javascript:alert(1)>\n\n![x](data:text/html,hi)")
        #expect(!html.contains("<b") && !html.contains("<script") && !html.contains("<img src=https"))
        #expect(html.contains("&lt;script&gt;") && html.contains("&lt;b onclick=x&gt;b"))
        #expect(!html.contains("\"javascript:") && !html.contains("\"data:text"))
    }

    @Test func linesTablesAndTasksStay() {
        let html = EntryBuilder.inertHTML(fromMarkdown: "one\ntwo\n\n- [x] done\n- [ ] not\n\n| a | b |\n|---|--:|\n| 1 | ~~2~~ |\n")
        #expect(html.contains("one<br />\ntwo") && html.contains("<th align=\"right\">b</th>") && html.contains("<del>2</del>"))
        #expect(html.contains("<input type=\"checkbox\" checked=\"\" disabled=\"\" />"))
    }
}
