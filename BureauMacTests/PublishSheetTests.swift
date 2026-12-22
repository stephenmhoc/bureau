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
