import AppKit
import BureauKit
import Foundation
import Testing
@testable import BureauMac

/// Quick Entry with Autofill, against made-up answers: nothing here sends an Apple Event or asks for a permission.
struct AutofillTextTests {
    @Test func titlesAreOneCleanLine() {
        #expect(AutofillText.title("  Meeting\n#Work\t\u{0}tomorrow\u{2028}x ") == "Meeting #Work tomorrow x")
        #expect(AutofillText.title("invoice\u{202E}fdp.exe\u{2069}") == "invoicefdp.exe")
        #expect(AutofillText.title("👩‍💻 Café") == "👩‍💻 Café", "joiners inside emoji stay")
        #expect(AutofillText.title(String(repeating: "a", count: 5000)).count == AutofillText.maxTitle)
        #expect(AutofillText.title("a" + String(repeating: "\u{301}", count: 100_000)).unicodeScalars.count <= AutofillText.maxTitle * 8)
    }

    @Test func linksLoseTheirPasswords() {
        #expect(AutofillText.link("https://me:secret@example.com:8080/a?b=c#d") == "https://example.com:8080/a?b=c#d")
        #expect(AutofillText.link("https://me@example.com/") == "https://example.com/")
        #expect(AutofillText.link("https://example.com/a%20b?q=x@y") == "https://example.com/a%20b?q=x@y")
        #expect(AutofillText.link("file:///Users/me/A%20file.pdf") == "file:///Users/me/A%20file.pdf")
        #expect(AutofillText.link("message://%3Ca%40b%3E") == "message://%3Ca%40b%3E")
    }

    @Test(arguments: ["javascript:alert(1)", "data:text/html,x", "chrome://settings", "about:blank", "bureau://connect?x", "ftp://a/b", "",
                      "example.com", "https://", "message:", "message://", "message://me:secret@example.com/x", "file://server/share", "https://example.com/\nhttps://evil.example", "/Users/me/file"])
    func otherLinksAreDropped(_ link: String) { #expect(AutofillText.link(link) == nil) }

    @Test func aLinkThatIsTooLongIsDropped() {
        #expect(AutofillText.link("https://example.com/" + String(repeating: "a", count: AutofillText.maxLink)) == nil)
    }

    @Test func messageLinksAreEncoded() {
        #expect(AutofillText.messageLink(id: "<CA+x/1=a@mail.example.com>") == "message://%3CCA%2Bx%2F1%3Da%40mail.example.com%3E")
        #expect(AutofillText.messageLink(id: "a\nb@c") == nil)
        #expect(AutofillText.messageLink(id: " <> ") == nil)
    }

    @Test func anItemNeedsATitleOrALink() {
        #expect(CapturedItem(title: " \n", links: ["https://example.com/"])?.title == "https://example.com/")
        #expect(CapturedItem(title: "", links: ["javascript:x"]) == nil)
        #expect(CapturedItem(title: nil, links: []) == nil)
    }
}

/// Answers from a dictionary keyed by the path asked for, such as "pURL<cTab<cwin1".
private nonisolated final class FakeChannel: AppleEventChannel {
    let consent: AppleEventConsent
    let answers: [String: NSAppleEventDescriptor]
    private(set) var asked: [String] = []
    private(set) var askedForConsent = false

    init(_ consent: AppleEventConsent = .allowed, _ answers: [String: NSAppleEventDescriptor] = [:]) {
        self.consent = consent
        self.answers = answers
    }

    func askForConsent() { askedForConsent = true }

    func get(_ object: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let path = Self.path(object)
        asked.append(path)
        guard let answer = answers[path] else { throw CocoaError(.featureUnsupported) }
        return answer
    }

    static func path(_ object: NSAppleEventDescriptor) -> String {
        guard let record = object.coerce(toDescriptorType: ScriptObject.fourCC("reco")) else { return "" }
        func part(_ key: String) -> NSAppleEventDescriptor? { record.forKeyword(ScriptObject.fourCC(key)) }
        let isProperty = part("form")?.enumCodeValue == ScriptObject.fourCC("prop")
        let own = isProperty ? name(part("seld")?.typeCodeValue) : name(part("want")?.typeCodeValue) + String(part("seld")?.int32Value ?? 0)
        guard let from = part("from"), from.descriptorType == ScriptObject.fourCC("obj ") else { return own }
        return own + "<" + path(from)
    }

    private static func name(_ code: FourCharCode?) -> String {
        guard let code else { return "?" }
        return String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self)
    }

    /// A stand-in for "message 3" and the like: the first window's property of that name.
    static func item(_ code: String) -> NSAppleEventDescriptor { ScriptObject.property(code)! }

    static func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        for (i, item) in items.enumerated() { list.insert(item, at: i + 1) }
        return list
    }
}

struct AutofillReaderTests {
    private func read(_ bundleID: String, _ channel: FakeChannel, within: Duration = .seconds(60)) -> AutofillResult {
        ScriptedReader(source: AutofillSource(bundleID: bundleID), app: FrontApp(pid: 0, bundleID: bundleID, name: "App"),
                       channel: channel, deadline: .now + within).read()
    }

    private func captured(_ title: String, _ links: String...) -> AutofillResult { .captured(CapturedItem(title: title, links: links)!) }

    @Test func eachAppHasItsSource() {
        #expect(AutofillSource(bundleID: "com.apple.Safari") == .safari)
        #expect(AutofillSource(bundleID: "com.google.Chrome") == .chromium)
        #expect(AutofillSource(bundleID: "com.apple.mail") == .mail)
        #expect(AutofillSource(bundleID: "com.apple.finder") == .finder)
        #expect(AutofillSource(bundleID: "org.mozilla.firefox") == .window)
        #expect(AutofillSource(bundleID: "") == .window)
    }

    @Test func safariGivesTheFrontTab() {
        let channel = FakeChannel(.allowed, ["pURL<cTab<cwin1": .init(string: "https://u:p@example.com/a"), "pnam<cTab<cwin1": .init(string: "Meeting #Work\ntomorrow")])
        #expect(read("com.apple.Safari", channel) == captured("Meeting #Work tomorrow", "https://example.com/a"))
    }

    @Test func safariStartPageGivesNothing() {
        #expect(read("com.apple.Safari", FakeChannel(.allowed, ["pnam<cTab<cwin1": .init(string: "Start Page")])) == .nothing)
    }

    @Test func chromeGivesTheFrontTab() {
        let channel = FakeChannel(.allowed, ["mode<cwin1": .init(string: "normal"), "URL <acTa<cwin1": .init(string: "https://example.com/"),
                                             "pnam<acTa<cwin1": .init(string: "Example")])
        #expect(read("com.google.Chrome", channel) == captured("Example", "https://example.com/"))
    }

    @Test func incognitoIsNeverRead() {
        let incognito = FakeChannel(.allowed, ["mode<cwin1": .init(string: "incognito"), "URL <acTa<cwin1": .init(string: "https://example.com/")])
        #expect(read("com.google.Chrome", incognito) == .privateWindow)
        #expect(incognito.asked == ["mode<cwin1"])
        let silent = FakeChannel(.allowed, ["URL <acTa<cwin1": .init(string: "https://example.com/")])
        #expect(read("com.google.Chrome", silent) == .nothing)
        #expect(silent.asked == ["mode<cwin1"])
    }

    @Test func mailLinksEverySelectedMessage() {
        let channel = FakeChannel(.allowed, ["slct": FakeChannel.list([FakeChannel.item("msg1"), FakeChannel.item("msg2")]),
                                             "subj<msg1": .init(string: "Invoice @due !fri"), "meid<msg1": .init(string: "1@a"), "meid<msg2": .init(string: "2@a")])
        #expect(read("com.apple.mail", channel) == captured("Invoice @due !fri", "message://%3C1%40a%3E", "message://%3C2%40a%3E"))
    }

    @Test func finderLinksTheSelection() {
        let answers = ["pnam<fil1": NSAppleEventDescriptor(string: "Report.pdf"), "pURL<fil1": .init(string: "file:///Users/me/Report.pdf")]
        let list = FakeChannel(.allowed, answers.merging(["sele": FakeChannel.list([FakeChannel.item("fil1")])]) { a, _ in a })
        #expect(read("com.apple.finder", list) == captured("Report.pdf", "file:///Users/me/Report.pdf"))
        let single = FakeChannel(.allowed, answers.merging(["sele": FakeChannel.item("fil1")]) { a, _ in a })
        #expect(read("com.apple.finder", single) == captured("Report.pdf", "file:///Users/me/Report.pdf"))
        #expect(read("com.apple.finder", FakeChannel(.allowed, ["sele": FakeChannel.list([])])) == .nothing)
    }

    @Test func aLongSelectionIsCutShort() {
        var answers = ["sele": FakeChannel.list((0..<50).map { FakeChannel.item("f0\($0 + 10)") }), "pnam<f010": NSAppleEventDescriptor(string: "First")]
        for i in 10..<60 { answers["pURL<f0\(i)"] = .init(string: "file:///\(i)") }
        guard case .captured(let all) = read("com.apple.finder", FakeChannel(.allowed, answers)) else { Issue.record("nothing captured"); return }
        #expect(all.links.count == ScriptedReader.maxItems)
        // Nearly out of time: one is enough.
        #expect(read("com.apple.finder", FakeChannel(.allowed, answers), within: .milliseconds(100)) == captured("First", "file:///10"))
    }

    @Test func withoutConsentNothingIsRead() {
        let new = FakeChannel(.notAsked)
        #expect(read("com.apple.Safari", new) == .asking(app: "App"))
        #expect(new.askedForConsent && new.asked.isEmpty)
        let refused = FakeChannel(.refused)
        #expect(read("com.apple.mail", refused) == .refused(app: "App"))
        let late = FakeChannel(.notAsked)
        #expect(read("com.apple.Safari", late, within: .zero) == .nothing)
        #expect(!late.askedForConsent)
        #expect(!refused.askedForConsent && refused.asked.isEmpty)
        #expect(read("com.apple.mail", FakeChannel(.unavailable)) == .nothing)
    }

    @Test func otherAppsGiveTheirWindow() {
        #expect(WindowItem.result(title: "Plan.pages", document: "file:///Users/me/Plan.pages") == captured("Plan.pages", "file:///Users/me/Plan.pages"))
        #expect(WindowItem.result(title: "general", document: nil) == .captured(CapturedItem(title: "general", links: [])!))
        #expect(WindowItem.result(title: "Example — Mozilla Firefox Private Browsing", document: "https://example.com") == .privateWindow)
        #expect(WindowItem.result(title: nil, document: nil) == .nothing)
    }

    @Test func onlyRefusalOffersSettings() {
        #expect(AutofillNote(.nothing) == nil)
        #expect(AutofillNote(.asking(app: "Mail"))?.opensSettings == false)
        #expect(AutofillNote(.refused(app: "Mail"))?.opensSettings == true)
        #expect(AutofillNote(.refused(app: "Mail"))?.text.contains("Mail") == true)
    }

    private nonisolated struct Reader: FrontItemReading {
        var delay = 0.0
        func read(_ app: FrontApp, deadline: ContinuousClock.Instant) -> AutofillResult {
            #expect(!Thread.isMainThread)
            Thread.sleep(forTimeInterval: delay)
            return .privateWindow
        }
    }

    @Test func aStuckAppIsGivenUpOn() async {
        let app = FrontApp(pid: 0, bundleID: "x", name: "x")
        #expect(await Autofill.capture(app, with: Reader(), timeout: .seconds(10)) == .privateWindow)
        let start = ContinuousClock.now
        #expect(await Autofill.capture(app, with: Reader(delay: 3), timeout: .milliseconds(50)) == .nothing)
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}

@MainActor
struct QuickEntryDraftTests {
    let draft = QuickEntryDraft()
    let item = CapturedItem(title: "Meeting #Work @home !fri tomorrow", links: ["https://example.com/"])!

    private func parse() -> QuickEntry {
        draft.parsed(containers: ["Work"], tags: ["home"], today: Day("2026-12-16")!, calendar: Calendar(identifier: .gregorian))
    }

    private func type(_ text: String) { draft.text = text; draft.textChanged() }

    @Test func aFilledTitleIsLiteral() {
        draft.fill(item)
        #expect(parse() == QuickEntry(title: item.title))
        #expect(draft.notes == "https://example.com/")
        type(item.title + " #Work friday")
        #expect(parse().title == item.title)
        #expect(parse().container == "Work")
        #expect(parse().when != nil)
        #expect(parse().tags.isEmpty && parse().deadline == nil)
    }

    @Test func editingItKeepsItLiteralUntilItIsReplaced() {
        draft.fill(item)
        type("Re: " + item.title)
        #expect(parse() == QuickEntry(title: "Re: " + item.title))
        type("C")
        type("Call mum tomorrow")
        #expect(parse().title == "Call mum")
    }

    @Test func undoingMakesItLiteralAgain() {
        draft.fill(item)
        type("")
        type(item.title)
        #expect(parse() == QuickEntry(title: item.title))
    }

    @Test func theSameItemAgainKeepsMyEdits() {
        draft.fill(item)
        type("Mine")
        draft.fill(item)
        draft.fill(CapturedItem(title: "(4) Meeting", links: item.links)!)
        #expect(draft.text == "Mine")
        draft.fill(CapturedItem(title: "Other", links: [])!)
        #expect(draft.text == "Other" && draft.notes.isEmpty)
        draft.clear()
        draft.fill(CapturedItem(title: "Other", links: [])!)
        #expect(draft.text == "Other")
    }
}

@MainActor
struct QuickEntryShortcutsTests {
    @Test func theTwoShortcutsNeverClash() throws {
        let suite = "QuickEntryShortcutsTests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcuts = QuickEntryShortcuts(defaults: defaults)

        #expect(!shortcuts.autofillEnabled)
        #expect(shortcuts.autofill.display == "⌃⌥⇧Space")
        shortcuts.autofillEnabled = true
        #expect(!shortcuts.setAutofill(.quickEntry))
        #expect(!shortcuts.setQuickEntry(.autofill))
        #expect(shortcuts.quickEntry == .quickEntry && shortcuts.autofill == .autofill)
        #expect(shortcuts.setAutofill(.autofillAlternative))
        #expect(shortcuts.setQuickEntry(.autofill), "free now")
        #expect(!shortcuts.setAutofill(.autofill))
    }

    @Test func aSuggestionThatIsOffGivesWay() throws {
        let suite = "QuickEntryShortcutsTests.off"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcuts = QuickEntryShortcuts(defaults: defaults)
        #expect(shortcuts.setQuickEntry(.autofill))
        #expect(shortcuts.autofill == .autofillAlternative)
    }

    @Test func quickNotesClashesWithNeither() throws {
        let suite = "QuickEntryShortcutsTests.note"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcuts = QuickEntryShortcuts(defaults: defaults)
        #expect(shortcuts.quickNote.display == "⌃⌥N")
        #expect(!shortcuts.set(.quickNote, .quickEntry) && shortcuts.holder(of: .quickEntry, besides: .quickNote) == .quickEntry)
        // Both others have what it would suggest.
        #expect(shortcuts.set(.quickEntry, .quickNote) && shortcuts.set(.autofill, .quickNoteAlternative))
        #expect(shortcuts.quickNote.display == "⌃⌥⇧⌘N")
        defaults.removePersistentDomain(forName: suite)
        // Quick Entry had it before Quick Note was there.
        #expect(shortcuts.set(.quickEntry, .quickNote) && shortcuts.quickNote == .quickNoteAlternative)
        #expect(shortcuts.set(.quickEntry, .quickEntry) && shortcuts.set(.quickNote, .autofill))
        #expect(shortcuts.autofill == .autofillAlternative, "a suggestion gives way")
        #expect(!shortcuts.set(.quickEntry, .autofill) && !shortcuts.set(.autofill, .autofill), "but not one chosen")
    }

    @Test func theSuggestionAvoidsAnEarlierChoice() throws {
        let suite = "QuickEntryShortcutsTests.earlier"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode(HotKey.Combo.autofill), forKey: QuickEntryShortcuts.quickEntryKey)
        #expect(QuickEntryShortcuts(defaults: defaults).autofill == .autofillAlternative)
    }
}
