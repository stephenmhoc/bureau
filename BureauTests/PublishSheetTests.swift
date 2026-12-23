import BureauEngine
import BureauKit
import BureauPublish
import SwiftUI
import Testing
import UIKit
@testable import Bureau

/// The publish sheet on the iPhone, pressed as VoiceOver would. Nothing here reaches a site.
@MainActor
struct PublishSheetTests {
    /// A draft on one site and a new post on another: what goes in the outbox is what the rows and the text said.
    @Test func publishNowQueuesWhatWasShown() async throws {
        let library = Library(store: try ReplicaStore(actor: .user(device: "iphone"), node: "iphone")), app = AppModel(library: library), publishing = app.publishing
        let ghost = PublishSite(kind: .ghost, name: "My Site", address: URL(string: "https://blog.example.com")!, key: "a:" + String(repeating: "ab", count: 32))
        let micro = PublishSite(kind: .microblog, name: "My Blog", address: URL(string: "https://example.micro.blog/")!, key: "token")
        try publishing.add(ghost)
        try publishing.add(micro)
        let note = try #require(library.addNote("Why", body: "Words."))
        // Typed just before Publish was tapped, and not written yet.
        let session = try #require(library.noteSession(note))
        session.edit(text: "Words, and more.")
        try library.recordPublished([Publication(site: ghost.id, post: "1", status: .draft, at: .now)], on: note)

        Self.setAccessibility(on: true)
        defer { Self.setAccessibility(on: false) }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PublishSheet(note: note, library: library) {}.environment(library).environment(app))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(600))
        #expect(library.snapshot.note(note)?.body == "Words, and more.")
        let row = try #require(Self.element("My Blog", in: window))
        #expect(Self.element("Updates the draft, which stays a draft", in: window) != nil)
        #expect(row.accessibilityActivate())
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.element("New public post: the whole note", in: window) != nil)
        // Changed on another device after the sheet opened.
        try library.store.editNote(.init(.note, note), body: "Changed since.")
        library.reload()
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.element("This note changed after you opened this.", in: window) != nil)
        #expect(try #require(Self.element("Publish Now", in: window)).accessibilityActivate())
        let jobs = publishing.jobs
        #expect(jobs.map(\.site) == [ghost.id, micro.id] && jobs.map(\.post) == ["1", nil] && jobs.map(\.status) == [nil, .published])
        #expect(jobs.allSatisfy { $0.title == "Why" && $0.body == "Words, and more." && $0.form == .whole } && jobs.map(\.tags) == [nil, []])
    }

    /// SwiftUI only says what's on screen while something is asking, as UI tests do through this switch.
    private static func setAccessibility(on: Bool) {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW), let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(on ? 1 : 0)
    }

    /// The first thing VoiceOver would read those words for.
    private static func element(_ words: String, in root: NSObject) -> NSObject? {
        if root.isAccessibilityElement, root.accessibilityLabel?.contains(words) == true { return root }
        let count = root.accessibilityElementCount(), counted = count == NSNotFound ? [] : (0..<count).compactMap { root.accessibilityElement(at: $0) as? NSObject }
        let children = (root.accessibilityElements as? [NSObject] ?? counted) + ((root as? UIView)?.subviews ?? [])
        for child in children { if let found = element(words, in: child) { return found } }
        return nil
    }
}
