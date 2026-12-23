import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// Links between notes: how they're written, found, typed and changed.
@MainActor
struct RecordLinkTests {
    let library: Library
    let id = UUID(), other = UUID()

    init() throws { library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test")) }

    private func query(_ text: String) -> LinkTyping.Query? { LinkTyping.query(text, at: text.utf16.count) }
    private func after(_ e: TextEdit, _ text: String) -> String { (text as NSString).replacingCharacters(in: e.range, with: e.text) }

    @Test func anyTitleMakesALinkThatReadsBack() {
        let titles = ["Trip", "a [b] c", "x ] y", "[", "one | two", "back\\", "a\\]b", "*stars* and `code`", "![p](q)", "line\nbreak", "https://a.com", "📌 naïve", "a_b_c", "<b>x</b>", "\\", "``", "`]("]
        for title in titles {
            let link = RecordLink.markdown(title, id)
            #expect(RecordLink.ids(in: "See \(link).") == [id], "\(title)")
            #expect(RecordLink.ids(in: "| a |\n|---|\n| \(link) |") == [id], "\(title)")
            // Read back, the words are the title's.
            #expect(RichText(markdown: link).blocks.flatMap(\.runs).map(\.text).joined() == title.replacing("\n", with: " "), "\(title)")
        }
        #expect(RecordLink.markdown("Trip", id) == "[Trip](bureau://show?id=\(id.uuidString.lowercased()))")
    }

    @Test func onlyRealLinksCount() {
        let link = RecordLink.markdown("A", id)
        for text in ["`\(link)`", "```\n\(link)\n```", "[A](bureau://show?id=today)", "[A](bureau://add?id=\(id))", "[A](bureau://show?id=\(id)x)", "\\" + link, "bureau://show?id=", "::::"] {
            #expect(RecordLink.ids(in: text).isEmpty, "\(text)")
        }
        #expect(RecordLink.ids(in: "\(link) \(RecordLink.markdown("B", other))\n- \(link)") == [id, other])
        #expect(RecordLink.id(RecordLink.url(id).uppercased()) == id)
    }

    @Test func outsideTheyAreWords() {
        let text = "# See \(RecordLink.markdown("A [1]", id)) and **[b](\(RecordLink.url(other)))**, [w](https://a.com), `\(RecordLink.url(id))`\n\n- \(RecordLink.markdown("x", id))"
        #expect(RecordLink.outside(text) == "# See A \\[1\\] and **b**, [w](https://a.com), `\(RecordLink.url(id))`\n\n- x")
        #expect(RecordLink.outside(text) { $0 == id ? URL(string: "https://blog.example.com/a/") : nil }
            == "# See [A \\[1\\]](https://blog.example.com/a/) and **b**, [w](https://a.com), `\(RecordLink.url(id))`\n\n- [x](https://blog.example.com/a/)")
        #expect(RecordLink.outside("Nothing here: at all") == "Nothing here: at all")
    }

    @Test func upperCaseIsTheSameAddress() {
        let text = "one\n[A](BUREAU://Show?id=\(id.uuidString)) x\ntwo"
        #expect(RecordLink.ids(in: text) == [id])
        #expect(RecordLink.outside(text) == "one\nA x\ntwo")
    }

    @Test func whatOfASelectionCanBeALink() {
        let text = "one\n- the plan \n## Title\n"
        func words(_ s: String) -> String { (text as NSString).substring(with: MarkdownEditing.linkable(text, (text as NSString).range(of: s))) }
        #expect(words("- the plan \n") == "the plan" && words(" plan ") == "plan" && words("## Title\n") == "Title" && words("e pl") == "e pl")
        #expect(MarkdownEditing.linkable(text, NSRange(location: 2, length: 0)) == NSRange(location: 2, length: 0))
    }

    @Test func pastingAnAddressOverWords() {
        func pasted(_ text: String, _ words: String) -> String? {
            MarkdownEditing.link(text, pasting: "https://a.com", over: (text as NSString).range(of: words)).map { after($0, text) }
        }
        #expect(pasted("see *it* now", "*it*") == "see [*it*](https://a.com) now")
        #expect(pasted("see item [1", "item [1") == "see [item \\[1](https://a.com)")
        #expect(pasted("see [it](https://b.com) now", "it") == "see [it](https://a.com) now", "a link goes there instead")
        #expect(pasted("see [it all](https://b.com)", "it ") == nil && pasted("see https://b.com", "https://b.com") == nil && pasted("`code`", "code") == nil && pasted("a\nb", "a\nb") == nil)
    }

    @Test func copyingALinkAndCopyingText() {
        #expect(RichText(html: Data(RecordLink.html("A & <b>", id).utf8))?.markdown() == "[A & \\<b>](\(RecordLink.url(id)))")
        let copied = RichText(markdown: "See " + RecordLink.markdown("Plan", id)).html()
        #expect(copied.contains("See Plan") && !copied.contains("bureau://"))
    }

    @Test func whereTypingOffersNotes() {
        #expect(query("See >>") == .init(range: NSRange(location: 4, length: 2), words: "", startsLine: false))
        #expect(query("See >>the plan")?.words == "the plan")
        #expect(query(">>Trip")?.startsLine == true && query("- >>Trip")?.startsLine == false)
        #expect(query("(>>a") != nil && query("日本>>a") != nil && query("one\n>>") != nil)
        for no in [">", ">> ", ">> quoted", "a>>b", "x >>> y", "->>", "<<>>", "`a >>", "```\na >>", "See >>one\ntwo", "See >>one  ", "    \n```sh\ncat >>file", "a >>" + String(repeating: "x", count: 90)] {
            #expect(query(no) == nil, "\(no)")
        }
        let text = "See >>pl", q = query(text)!, e = LinkTyping.link(q, to: "Plan", id)
        #expect(after(e, text) == "See " + RecordLink.markdown("Plan", id) && e.selection?.location == after(e, text).utf16.count)
    }

    @Test func theLinkAtTheCursor() throws {
        let text = "a [b *c*](https://x.com) d https://y.com ![p](bureau://attachment/\(UUID().uuidString.lowercased())) `[z](https://z.com)`"
        let l = try #require(MarkdownEditing.link(in: text, at: NSRange(location: 4, length: 0)))
        #expect(l.words == "b *c*" && l.url == "https://x.com" && !l.isBare)
        #expect(MarkdownEditing.link(in: text, at: NSRange(location: 2, length: 0)) == nil, "before it")
        #expect(MarkdownEditing.link(in: text, at: NSRange(location: 2, length: 22)) != nil, "all of it selected")
        #expect(MarkdownEditing.link(in: text, at: NSRange(location: 0, length: 10)) == nil)
        #expect(MarkdownEditing.link(in: text, at: NSRange(location: 32, length: 0))?.isBare == true)
        for inside in ["![p", "[z]"] { #expect(MarkdownEditing.link(in: text, at: NSRange(location: (text as NSString).range(of: inside).location + 2, length: 0)) == nil) }
        #expect(after(MarkdownEditing.unlink(l), text).hasPrefix("a b *c* d"))
        #expect(MarkdownEditing.canLink(text, NSRange(location: 0, length: 24)) && !MarkdownEditing.canLink(text, NSRange(location: 0, length: 6)), "all of a link, or none")
        #expect(!MarkdownEditing.canLink(text, NSRange(location: 40 + 6, length: 0)) && !MarkdownEditing.canLink("a\nb", NSRange(location: 0, length: 3)))
    }

    @Test func writingALink() {
        #expect(MarkdownEditing.link(named: "b c", as: "b *c*", to: "https://x.com") == "[b *c*](https://x.com)")
        #expect(MarkdownEditing.link(named: "a b d", as: "a [b](https://y.com) d", to: "https://x.com") == "[a b d](https://x.com)", "no link in a link")
        #expect(MarkdownEditing.link(named: "x]", as: "x]", to: "https://x.com") == "[x\\]](https://x.com)")
        #expect(MarkdownEditing.link(named: " ", to: "https://x.com/a") == "https://x.com/a")
        #expect(MarkdownEditing.link(named: "", to: "https://x.com/a b)") .hasPrefix("[https://x.com/a b)]("))
        #expect(MarkdownEditing.link(named: "", to: "mailto:me@a.com") == "[me@a.com](mailto:me@a.com)")
        #expect(MarkdownEditing.link(named: "Plan", to: RecordLink.url(id)) == RecordLink.markdown("Plan", id))
    }

    @Test func whatIsAnAddress() {
        #expect(LinkAddress.read(" example.com/a?b=1 ") == "https://example.com/a?b=1")
        #expect(LinkAddress.read("https://a.com") == "https://a.com" && LinkAddress.read("me@a.com") == "mailto:me@a.com")
        #expect(LinkAddress.read(RecordLink.url(id).uppercased()) == RecordLink.url(id))
        for no in ["", "plan", "the plan.com", "javascript:alert(1)", "file:///etc/hosts", "bureau://connect?u=x", "bureau://add?title=x", "https://", "3.14", "a..b"] { #expect(LinkAddress.read(no) == nil, "\(no)") }
    }

    @Test func notesToChooseFrom() throws {
        let ids = try ["Trip plan", "The trip", "Groceries", "Tripod"].map { try #require(library.addNote($0, body: "x")) }
        library.addNote("", body: "")
        let s = library.snapshot
        #expect(s.notes(titled: "", except: ids[3], limit: 9).count == 3, "not this one, nor a blank one")
        #expect(Set(s.notes(titled: "trip", except: nil, limit: 2).map(\.id)) == [ids[0], ids[3]], "those that start with it first")
        #expect(s.notes(titled: "plan TRIP", except: nil, limit: 9).map(\.id) == [ids[0]])
    }

    @Test func whatLinksHereAndWhatIsGone() throws {
        let plan = try #require(library.addNote("Plan", body: "x"))
        let a = try #require(library.addNote("A", body: "See \(RecordLink.markdown("Plan", plan))"))
        library.addNote("B", body: "`\(RecordLink.url(plan))`")
        #expect(library.snapshot.notes(linkingTo: plan).map(\.id) == [a])
        #expect(library.snapshot.title(of: plan) == "Plan" && library.snapshot.title(of: other) == nil)
        library.delete(RecordRef(.note, plan), undo: nil)
        #expect(library.snapshot.title(of: plan) == nil && library.missing(plan).contains("Trash"))
        #expect(library.missing(other).contains("isn’t on this device"))
    }

    /// The list at the foot of a note reads every note once; after that, only those that changed.
    @Test func findingWhatLinksHereIsQuick() {
        let body = NoteSpeedTests.body(1, bytes: 2000)
        let notes = (0..<5000).map { i in body + (i % 500 == 0 ? RecordLink.markdown("x", id) : "") }
        let took = ContinuousClock().measure { #expect(notes.count { !RecordLink.ids(in: $0).isEmpty } == 10) }
        print("SPEED links in 5,000 notes: \(took)")
        #expect(took < .seconds(2))
    }

    /// All of it goes, whatever is in the device's name and however it's written: it holds a key.
    @Test func nothingIsLeftOfASetupLink() {
        let link = "bureau://connect?u=https://a.example&k=KEY&d=Ada's%20Mac%20(2)&t=bud_SECRET"
        for body in [link, "x \(link) y", "[setup](\(link))", "![s](\(link))", "<\(link)>", "`\(link)`", "| a |\n|---|\n| \(link) |", "[a\\]b](\(link))", "```\n\(link)\n```", "[s][1]\n\n[1]: \(link)",
                     "bureau:\\/\\/connect?t=bud_SECRET", "bureau&#58;//connect?t=bud_SECRET", "bureau://connect?u=x&t=bud\\_SECRET", "bureau:connect?t=bud_SECRET", "bureau&#58//connect?t=bud_SECRET", "bureau&#9;://connect?t=bud_SECRET", "&#98;ureau://c&#x6f;nnect?t=bud_SECRET", "bureau-dev://connect?t=bud_SECRET", "bureau://\\connect?t=bud_SECRET", "BUREAU://CONNECT?T=bud_SECRET", "bureau://connect?d=a\"b|c&t=bud_SECRET"] {
            #expect(RecordLink.hasSetupLink(body), "\(body)")
            for out in [RecordLink.shareable(body), RecordLink.withoutAddresses(body), RecordLink.publishable(body), RichText(markdown: body).html()] {
                #expect(!out.contains("SECRET") && !out.contains("KEY"), "\(body) gave \(out)")
            }
        }
        #expect(RecordLink.shareable("x \(link) y") == "x y" && RecordLink.shareable("[setup](\(link)) y") == "setup y" && RecordLink.shareable("Bureau: connect it") == "Bureau: connect it")
    }
}
