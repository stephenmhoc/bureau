import AppKit
import BureauEngine
import BureauKit
import BureauPublish
import SwiftUI
import Testing
@testable import BureauMac

/// The publish sheet's Return key: it's Publish Now's, except while a text field has it. Nothing here reaches a site.
@MainActor
struct PublishSheetTests {
    @Test func returnInATextFieldNeverPublishes() async throws {
        let library = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac")), publishing = Publishing.unconnected()
        publishing.attach(library, outbox: nil)
        try publishing.add(PublishSite(kind: .ghost, name: "My Site", address: URL(string: "https://blog.example.com")!, key: "a:" + String(repeating: "ab", count: 32)))
        let note = try #require(library.addNote("Why", body: "Words."))
        let draft = try #require(PublishDraft(note, publishing: publishing, library: library, defaults: UserDefaults(suiteName: UUID().uuidString)!))
        #expect(draft.canPublish)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PublishSheet(draft: draft, publishing: publishing, showHistory: {}, showsOptions: true))
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(400))

        let fields = Self.fields(in: window.contentView!)
        #expect(fields.count == 3, "address, excerpt and tags")
        for field in fields {
            #expect(window.makeFirstResponder(field))
            try await Task.sleep(for: .milliseconds(150))
            try Self.pressReturn(in: window)
            try await Task.sleep(for: .milliseconds(150))
            #expect(publishing.jobs.isEmpty)
        }
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(150))
        try Self.pressReturn(in: window)
        try await Task.sleep(for: .milliseconds(150))
        #expect(publishing.jobs.count == 1, "elsewhere, Return is Publish Now")
    }

    /// A draft on one site and a new post on another: what goes in the outbox is what the rows, the fields and the text said.
    @Test func publishNowQueuesWhatWasShown() async throws {
        let library = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac")), publishing = Publishing.unconnected()
        publishing.attach(library, outbox: nil)
        let ghost = PublishSite(kind: .ghost, name: "My Site", address: URL(string: "https://blog.example.com")!, key: "a:" + String(repeating: "ab", count: 32))
        let micro = PublishSite(kind: .microblog, name: "My Blog", address: URL(string: "https://example.micro.blog/")!, key: "token")
        try publishing.add(ghost)
        try publishing.add(micro)
        let note = try #require(library.addNote("Why", body: "Words."))
        try library.recordPublished([Publication(site: ghost.id, post: "1", status: .draft, at: .now)], on: note)
        let draft = try #require(PublishDraft(note, publishing: publishing, library: library, defaults: UserDefaults(suiteName: UUID().uuidString)!))
        draft.toggle(micro.id)
        #expect(draft.destinations.map(draft.summary) == ["Updates the draft, which stays a draft", "New public post: the whole note"])

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PublishSheet(draft: draft, publishing: publishing, showHistory: {}, showsOptions: true))
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(400))
        // Typed into the tags field, as shown, and changed in the note after the sheet opened.
        let tags = try #require(Self.fields(in: window.contentView!).first { $0.placeholderString?.contains("commas") == true || $0.placeholderAttributedString?.string.contains("commas") == true })
        window.makeFirstResponder(tags)
        (window.firstResponder as? NSTextView)?.insertText("life, tools", replacementRange: NSRange(location: NSNotFound, length: 0))
        window.makeFirstResponder(nil)
        try library.store.editNote(.init(.note, note), body: "Changed since.")
        library.reload()
        try await Task.sleep(for: .milliseconds(200))
        try Self.pressReturn(in: window)
        try await Task.sleep(for: .milliseconds(150))
        let jobs = publishing.jobs
        #expect(jobs.map(\.site) == [ghost.id, micro.id] && jobs.map(\.post) == ["1", nil] && jobs.map(\.status) == [nil, .published])
        #expect(jobs.allSatisfy { $0.title == "Why" && $0.body == "Words." && $0.tags == ["life", "tools"] && $0.form == .whole })
    }

    private static func fields(in view: NSView) -> [NSTextField] {
        (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? view.subviews.flatMap(fields)
    }

    private static func pressReturn(in window: NSWindow) throws {
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        // As the app does it: a button's key first, then whatever has the keyboard.
        if !window.performKeyEquivalent(with: key) { window.sendEvent(key) }
    }
}
