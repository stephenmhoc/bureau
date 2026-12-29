import AppKit
import BureauCore
import BureauEngine
import BureauKit
import SwiftUI
import Testing
@testable import BureauMac

/// Finding a note again: by searching, where it was left, by its tags, and in the order chosen.
@MainActor
struct NoteFindingTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))
    private static let long = (1...120).map { "Line \($0) of the log." }.joined(separator: "\n\n")

    private func inWindow(_ body: (WindowModel, NSWindow) async throws -> Void) async throws {
        let app = AppModel(library: library)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainWindow().environment(library).environment(app))
        window.orderBack(nil)
        defer { window.close() }
        try await quiet()
        try await body(try #require(app.windows.allObjects.first), window)
    }

    /// `ms` where something is timed or animated.
    private func settle(_ ms: Int? = nil) async throws { if let ms { try await Task.sleep(for: .milliseconds(ms)) } else { try await quiet() } }

    /// The text at the top of what's on screen, and all that's there.
    private func shown(_ e: NoteEditor) -> String {
        let r = e.page.visibleRect.offsetBy(dx: 0, dy: -e.page.textContainerOrigin.y)
        let glyphs = e.page.marks.glyphRange(forBoundingRect: r, in: e.page.textContainer!)
        return (e.page.string as NSString).substring(with: e.page.marks.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
    }

    @Test func aSearchResultOpensAtItsFirstMatch() async throws {
        let id = try #require(library.addNote("Log", body: Self.long + "\n\n| a | b |\n|---|---|\n| x | The **Lifeboat** |\n\nand the lifeboat again\n\n" + Self.long))
        try await inWindow { model, _ in
            model.searchText = "lifeboat"
            try await settle(300)
            model.revealNote(id, finding: SearchWords(model.searchText))
            let e = try #require(model.noteEditor)
            try await settle(500)
            #expect(shown(e).contains("The **Lifeboat"))
            // Pointed out as Find does: its cell, and only for a while.
            let cell = try #require(NoteTables.cell(at: (e.page.string as NSString).range(of: "Lifeboat").location, in: e.tableText))
            #expect(cell.place == .init(1, 1) && cell.grid.found == cell.place)
            #expect(NSPasteboard(name: .find).string(forType: .string) == "Lifeboat")
            #expect(e.page.window?.firstResponder !== e.page)
            // The same note, opened by its title: at the top.
            model.revealNote(id, finding: SearchWords("log"))
            model.revealNote(id, finding: SearchWords("line 60"))
            try await settle(500)
            #expect(shown(e).contains("Line 60 of"))
            e.page.find(.nextMatch)
            try await settle(200)
            #expect((e.page.string as NSString).substring(with: e.page.selectedRange()) == "Line 60")
            #expect(e.page.selectedRange().location > Self.long.utf16.count)
        }
    }

    @Test func aPlaceLeftInACellComesBackBesideTheTable() async throws {
        let id = try #require(library.addNote("Trip", body: "above\n| a | b |\n|---|---|\n| c | d |\nbelow"))
        try await inWindow { model, _ in
            model.revealNote(id)
            let e = try #require(model.noteEditor)
            try await settle(200)
            e.tables.open(.init(1, 1), at: 6, .end)
            #expect(e.tables.isOpen)
        }
        try await inWindow { model, _ in
            model.revealNote(id)
            let e = try #require(model.noteEditor)
            try await settle(300)
            #expect(e.page.selectedRange() == NSRange(location: 5, length: 0) && !e.tables.isOpen)
        }
    }

    @Test func aMatchOnTheFirstLineLeavesThePageAtItsTop() async throws {
        let id = try #require(library.addNote("Log", body: "Boat\n\n" + String(repeating: "More of it.\n\n", count: 200)))
        try await inWindow { model, _ in
            model.revealNote(id, finding: SearchWords("boat"))
            let e = try #require(model.noteEditor)
            try await settle(500)
            #expect(e.scroll.contentView.bounds.minY >= -e.scroll.contentInsets.top)
        }
    }

    @Test func aNoteReopensWhereItWasLeft() async throws {
        let id = try #require(library.addNote("Log", body: Self.long))
        var top = ""
        try await inWindow { model, _ in
            model.revealNote(id)
            let e = try #require(model.noteEditor)
            try await settle(300)
            e.page.setSelectedRange((e.page.string as NSString).range(of: "80 of"))
            e.scroll(to: (e.page.string as NSString).range(of: "Line 70").location, offset: 0)
            top = shown(e)
        }
        #expect(top.hasPrefix("Line 70"))
        // Another device adds to its start meanwhile.
        let session = try #require(library.noteSession(id))
        session.edit(text: "New\n\nlines\n\n" + session.text)
        session.save()
        try await inWindow { model, _ in
            model.revealNote(id)
            let e = try #require(model.noteEditor)
            try await settle(500)
            #expect(shown(e).hasPrefix("Line 70"))
            #expect((e.page.string as NSString).substring(from: e.page.selectedRange().location).hasPrefix("80 of"))
            // Scrolled back to the top, it opens there.
            e.arrival = nil
            e.page.scroll(NSPoint(x: 0, y: -e.scroll.contentInsets.top))
            e.page.setSelectedRange(NSRange())
            e.flush()
            #expect(library.notesHere.place(in: id) == nil)
        }
    }

    @Test func notesTakeTagsAndTheListFiltersByThem() async throws {
        let ids = ["Venue", "Bread", "Boat"].map { library.addNote($0)! }
        try await inWindow { model, window in
            model.go(to: .notes)
            model.noteSelection = [ids[0], ids[2]]
            model.tagNotes()
            #expect(Set(model.taggingNotes) == [ids[0], ids[2]])
            let undo = try #require(model.undo)
            library.changeTags(model.taggingNotes, ["work"], adding: true, undo: undo)
            #expect(library.snapshot.note(ids[2])?.tags == ["work"])
            model.taggingNotes = []
            model.tagFilter = "work"
            #expect(Set(model.orderedNotes.map(\.id)) == [ids[0], ids[2]])
            // One made here belongs here.
            model.newNote()
            #expect(model.noteEditor.flatMap { library.snapshot.note($0.id) }?.tags == ["work"])
            #expect(model.tagFilter == "work")
            // One the filter hides is still shown when asked for.
            model.revealNote(ids[1])
            #expect(model.tagFilter == nil && model.noteEditor?.id == ids[1])
            model.tagNotes()
            #expect(model.noteEditor?.isTagging == true)
            model.noteEditor?.isTagging = false
            undo.undo()
            #expect(library.snapshot.note(ids[2])?.tags == [] && library.snapshot.note(ids[0])?.tags == [])
        }
    }

    /// Pictures for looking at, when a folder is asked for: `TEST_RUNNER_BUREAU_LOOK=YES`, into the sandbox's temporary folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BUREAU_LOOK"] != nil)) func look() async throws {
        SampleData.fill(library)
        let offsite = library.snapshot.notes.first { $0.title == "Offsite" }!.id
        let folder = FileManager.default.temporaryDirectory.appending(path: "look")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for dark in [false, true] {
            try await inWindow { model, window in
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                @MainActor func shoot(_ name: String) async throws {
                    try await settle(900)
                    let view = window.contentView!, rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try rep.representation(using: .png, properties: [:])!.write(to: folder.appending(path: "mac-\(name)-\(dark ? "dark" : "light").png"))
                }
                model.go(to: .folder(library.snapshot.folders[0].id))
                try await shoot("folder")
                model.searchText = "review"
                try await shoot("search")
                model.revealNote(offsite, finding: SearchWords("review"))
                try await shoot("tags")
                model.revealNote(library.snapshot.notes.first { $0.title == "Why I switched tools" }!.id, finding: SearchWords("scheme"))
                try await shoot("found-table")
                model.tagFilter = "work"
                library.notesHere.setOrder(NoteOrder(by: .title), of: .notes)
                try await shoot("sorted")
                library.notesHere.setOrder(NoteOrder(), of: .notes)
            }
        }
    }
}
