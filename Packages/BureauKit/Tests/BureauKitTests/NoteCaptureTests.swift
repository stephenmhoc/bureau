import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// What other apps, the share sheet and Siri put in notes.
@MainActor
struct NoteCaptureTests {
    private let page = URL(string: "https://www.example.com/venues/")!

    @Test func aPageBecomesItsTitleAndALink() {
        let c = NoteCapture(title: "Venues [2027]", url: page, text: "By the sea.\n\nSleeps ten.")
        #expect(c.title == "Venues [2027]" && c.text.isEmpty)
        #expect(c.markdown(isNew: true) == "[example.com/venues](https://www.example.com/venues/)\n\n> By the sea.\n>\n> Sleeps ten.")
        #expect(c.markdown(isNew: false) == "[Venues 2027](https://www.example.com/venues/)\n\n> By the sea.\n>\n> Sleeps ten.", "named, where there's no title over it")
        var named = c
        named.title = "Ideas"
        named.text = "Look at this."
        #expect(named.markdown(isNew: true, files: ["![](a)"]).hasPrefix("Look at this.\n\n[Venues 2027](https"))
        #expect(named.markdown(isNew: true, files: ["![](a)"]).hasSuffix("\n\n![](a)"))
        #expect(NoteCapture(title: "T", url: URL(string: "https://a.example/b_(c)")).markdown(isNew: true).hasSuffix("(https://a.example/b_%28c%29)"))
        // Said again as text.
        #expect(NoteCapture(title: "T", url: page, text: page.absoluteString).quote.isEmpty && NoteCapture(title: "T", url: page, text: "T").quote.isEmpty)
        #expect(NoteCapture(text: "https://example.com/a").link == URL(string: "https://example.com/a"))
    }

    @Test func textIsNamedByItsFirstLine() {
        let c = NoteCapture(text: "Groceries\r\n\r\n- milk\r\n- eggs")
        #expect(c.title == "Groceries" && c.text == "- milk\n- eggs")
        #expect(c.markdown(isNew: true) == "- milk\n- eggs" && c.markdown(isNew: false) == "Groceries\n\n- milk\n- eggs")
        let long = String(repeating: "word ", count: 60).trimmingCharacters(in: .whitespaces)
        #expect(NoteCapture(text: long).title.isEmpty && NoteCapture(text: long).text == long, "a paragraph is no title")
        #expect(NoteCapture(adding: "- [ ] Milk\n- [ ] Eggs").markdown(isNew: false) == "- [ ] Milk\n- [ ] Eggs", "just as it is")
        #expect(NoteCapture(text: " \n ").isEmpty && NoteCapture().isEmpty)
    }

    @Test func nothingThatRunsOrReadsFilesComesIn() {
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "bureau://note/1"] {
            #expect(NoteCapture(title: "T", url: URL(string: bad)).link == nil, "\(bad)")
            #expect(NoteCapture(text: bad).link == nil, "\(bad)")
        }
        #expect(NoteCapture(text: "a\u{202E}b\u{0}c").title == "abc")
    }

    @Test func whatCantBeSeenIsLeftOutButForWhatEmojiAndScriptsNeed() {
        func clean(_ s: String) -> String { Outside.clean(s, limit: 500, lines: true) }
        for fine in ["👩‍👩‍👧 ❤️‍🔥 👍🏽 1️⃣", "🏴󠁧󠁢󠁷󠁬󠁳󠁿 and 🏴‍☠️", "می‌خواهم", "क्‍ष", "葛󠄀"] { #expect(clean(fine) == fine, "\(fine)") }
        let hidden = String(String.UnicodeScalarView("ignore this and more".unicodeScalars.map { Unicode.Scalar(0xE0000 + $0.value)! }))
        #expect(clean("a\(hidden)b\u{200B}c\u{FEFF}d\u{2060}") == "abcd")
        #expect(clean("🏴\(hidden)").unicodeScalars.count <= 7, "no more than a flag has")
        #expect(clean("a\(String(repeating: "\u{200D}\u{FE0F}\u{200C}", count: 9))b").unicodeScalars.count == 3)
        #expect(Outside.clean(String(repeating: "ab ", count: 1000), limit: 500, lines: false).count == 500)
        #expect(Outside.clean(String(repeating: "👩‍👩‍👧", count: 600), limit: 500, lines: false).count == 500)
    }

    /// Such a link could run a shortcut or change a setting when it's tapped later, so it's words.
    @Test func anotherAppsLinkIsOnlyWords() {
        for other in ["shortcuts://run-shortcut?name=x", "x-apple.systempreferences:com.apple.preference", "obsidian://open?vault=a", "vbscript:x", "http:///a", "https:"] {
            let c = NoteCapture(title: "T", url: URL(string: other))
            #expect(c.link == nil && !c.isEmpty && !c.markdown(isNew: true).contains("]("), "\(other)")
        }
        #expect(NoteCapture(title: "T", url: URL(string: "obsidian://open?vault=a")).markdown(isNew: true) == "obsidian://open?vault=a", "not lost")
        #expect(NoteCapture(title: "T", url: URL(string: "obsidian://open?vault=a"), text: "Mine").markdown(isNew: true) == "Mine\n\nobsidian://open?vault=a")
        #expect(NoteCapture(title: "T", url: URL(string: "obsidian://open?vault=a"), text: "obsidian://open?vault=a\n").markdown(isNew: true) == "obsidian://open?vault=a", "said twice")
        for bad in ["file:///Users/me/a", "bureau://connect?k=secret", "javascript:alert(1)"] { #expect(NoteCapture(title: "T", url: URL(string: bad)).markdown(isNew: true).isEmpty, "\(bad)") }
        for fine in ["https://a.example", "HTTP://a.example/b", "mailto:a@example.com", "tel:123"] { #expect(NoteCapture(title: "T", url: URL(string: fine)).link != nil, "\(fine)") }
    }

    @Test func textGoesAtTheEndOfANote() throws {
        let library = Library(store: try ReplicaStore(actor: .user(device: "phone"), node: "phone"))
        let id = try #require(library.addNote("Trip", body: "One.")), blank = try #require(library.addNote("Empty"))
        #expect(library.append("Two.", toNote: id) && library.append("First.", toNote: blank))
        #expect(library.snapshot.note(id)?.body == "One.\n\nTwo." && library.snapshot.note(blank)?.body == "First.")
        // Open here, with something typed and not written yet.
        let session = try #require(library.noteSession(id))
        session.edit(text: "One.\n\nTwo.\n\nTyped.\n")
        #expect(library.append("Three.", toNote: id))
        #expect(session.text == "One.\n\nTwo.\n\nTyped.\n\nThree." && library.snapshot.note(id)?.body == session.text)
        library.deleteNotes([blank])
        #expect(!library.append("x", toNote: blank) && !library.append("x", toNote: UUID()))
    }

    /// An extension reads no notes into its library.
    @Test func anExtensionAddsToANoteItDoesntShow() throws {
        let store = try ReplicaStore(actor: .user(device: "phone"), node: "phone")
        let id = try #require(Library(store: store).addNote("Trip", body: "One."))
        let small = Library(store: store, doneSince: .now)
        #expect(small.snapshot.notes.isEmpty)
        #expect(small.append("Two.", toNote: id))
        #expect(try store.record(RecordRef(.note, id))?.fields[Schema.body]?.string == "One.\n\nTwo.")
    }

    @Test func notesToChooseFrom() throws {
        let store = try ReplicaStore(actor: .user(device: "phone"), node: "phone"), library = Library(store: store)
        let area = try #require(library.addArea("Home"))
        let old = try #require(library.addNote("Garden plans", body: "Dig.", in: NotePlace(area: area)))
        let untitled = try #require(library.addNote("", body: "## Roses\n\nin the garden"))
        let gone = try #require(library.addNote("Garden, deleted"))
        library.deleteNotes([gone])
        _ = try store.perform(.create(["title": "Garden at night", "body": "", "kind": .string(NoteKind.journal.rawValue)]), on: RecordRef(.note, .v7()))
        let all = try NoteSummary.notes(in: store)
        #expect(all.map(\.id) == [untitled, old], "edited last first")
        #expect(all.map(\.title) == ["Roses", "Garden plans"] && all[1].place == NotePlace(area: area) && abs(all[0].editedAt.timeIntervalSinceNow) < 60)
        #expect(Set(try NoteSummary.notes(in: store, matching: "gard").map(\.id)) == [old, untitled])
        #expect(try NoteSummary.notes(in: store, matching: "gard").first?.id == old, "its title says so")
        #expect(try NoteSummary.notes(in: store, matching: "zebra").isEmpty)
        #expect(try NoteSummary.notes(in: store, limit: 1).map(\.id) == [untitled])
    }
}
