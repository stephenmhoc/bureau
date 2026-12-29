import AppKit
import BureauCore
import BureauEngine
import BureauKit
import SwiftUI
import Testing
@testable import BureauMac

/// A handwritten note on the Mac: its page and its text together, what arrives while it's open, and finding it.
@MainActor
@Suite(.serialized)
struct HandwrittenPageTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))

    private func inWindow(width: CGFloat = 1200, _ body: (WindowModel, AppModel, NSWindow) async throws -> Void) async throws {
        let app = AppModel(library: library)
        NoteEditor.setPageMode(.both)
        defer { NoteEditor.setPageMode(.both) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainWindow().environment(library).environment(app))
        window.orderBack(nil)
        defer { window.close() }
        try await quiet()
        let model = try #require(app.windows.allObjects.first)
        // With the column of notes beside the page.
        model.go(to: .notes)
        try await body(model, app, window)
    }

    private func settle(_ ms: Int = 250) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    private func bring(_ id: UUID, _ page: Int, body: String? = nil, _ app: AppModel, isAway: Bool = false) throws {
        var p = SampleHandwriting.pages[page]
        if let body { p.body = body }
        SampleHandwriting.bring(p, as: id, to: library, try #require(app.attachments), isAway: isAway)
    }

    /// Where the text begins and ends in the page.
    private func text(_ page: NoteTextView) -> NSRect {
        let used = page.marks.usedRect(for: page.textContainer!)
        return NSRect(x: page.textContainerOrigin.x, y: page.textContainerOrigin.y, width: page.textContainer!.size.width, height: used.height)
    }

    @Test func thePageIsBesideItsTextOrAboveItOrAlone() async throws {
        let id = UUID.v7()
        try await inWindow { model, app, window in
            try bring(id, 0, app)
            library.addTodo("Mine", at: .inbox)
            model.revealNote(id)
            try await settle()
            let page = try #require(model.noteEditor).page, paper = try #require(page.paper)
            #expect(text(page).minX > paper.frame.maxX && text(page).minY <= paper.frame.minY + 1)
            #expect(paper.frame.height / paper.frame.width > 1.3 && page.frame.height >= paper.frame.maxY)

            window.setContentSize(NSSize(width: 900, height: 800))
            try await settle()
            #expect(text(page).minY > paper.frame.maxY && text(page).minX == paper.frame.minX)

            NoteEditor.setPageMode(.page)
            #expect(page.hidesText && !page.isEditable && !page.isSelectable && !paper.isHidden)
            // None of the text shows, below the page either.
            let below = NSRect(x: paper.frame.minX, y: paper.frame.maxY + 2, width: 300, height: 60), rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 60, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            page.draw(below)
            NSGraphicsContext.restoreGraphicsState()
            #expect(UnsafeBufferPointer(start: rep.bitmapData, count: rep.bytesPerRow * 60).allSatisfy { $0 == 0 })
            model.noteEditor?.focus()
            #expect(window.firstResponder !== page && page.hidesText)
            // Finding needs the text.
            model.noteEditor?.showFind()
            #expect(PageMode.saved == .page && !page.hidesText && page.isEditable, "only for now")

            // So does taking back what was typed in it, and nothing hidden is selected.
            let editor = try #require(model.noteEditor), was = page.string
            page.insertText("Mine ", replacementRange: NSRange(location: 0, length: 0))
            page.setSelectedRange(NSRange(location: 0, length: 4))
            NoteEditor.setPageMode(.page)
            #expect(page.selectedRange().length == 0 && page.accessibilityValue() == "")
            editor.undoLast()
            #expect(page.string == was && !page.hidesText && PageMode.saved == .page)

            NoteEditor.setPageMode(.text)
            #expect(paper.isHidden && page.isEditable && text(page).height > 60)
        }
    }

    /// A command that needs the text shows it, there and then.
    @Test func whatNeedsTheTextBringsItBackHereOnly() async throws {
        let id = UUID.v7()
        try await inWindow { model, app, window in
            try bring(id, 0, app)
            let other = NSWindow(contentRect: window.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            other.isReleasedWhenClosed = false
            other.contentView = NSHostingView(rootView: MainWindow().environment(library).environment(app))
            other.orderBack(nil)
            defer { other.close() }
            try await settle(400)
            let second = try #require(app.windows.allObjects.first { $0 !== model })
            for m in [model, second] { m.revealNote(id) }
            try await settle()
            let editor = try #require(model.noteEditor), page = editor.page, there = try #require(second.noteEditor).page
            NoteEditor.setPageMode(.page)
            #expect(page.hidesText && there.hidesText, "chosen, it's for every window")
            let needs: [(String, () -> Void)] = [
                ("Checklist", { editor.perform(.block(.check)) }), ("Table", { editor.perform(.table) }), ("Return in the title", { page.title.insertNewline(nil) }),
                ("Return in the list", { editor.focusText() }), ("Find Next", { editor.showText() }),
            ]
            for (name, act) in needs {
                NoteEditor.setPageMode(.page)
                let was = page.string
                act()
                #expect(!page.hidesText && page.isEditable && there.hidesText && PageMode.saved == .page, "\(name)")
                if name == "Checklist" || name == "Table" { #expect(page.string != was, "\(name)") }
                editor.tables.close()
            }
            // Written, and then only the page: ⌘Z still finds it.
            editor.focusText()
            NoteEditor.setPageMode(.text)
            let was = page.string
            page.insertText("Mine ", replacementRange: NSRange(location: 0, length: 0))
            NoteEditor.setPageMode(.page)
            #expect(window.firstResponder === page)
            page.undo(nil)
            #expect(page.string == was && !page.hidesText)
            // Back to it later, it's as I chose.
            let next = try #require(library.addNote("Other", body: "x"))
            model.revealNote(next)
            try await settle()
            model.revealNote(id)
            try await settle()
            #expect(model.noteEditor === editor && page.hidesText)
        }
    }

    @Test func aFoundPageShowsWhatWasFound() async throws {
        let id = UUID.v7()
        try await inWindow { model, app, _ in
            try bring(id, 0, app)
            NoteEditor.setPageMode(.page)
            model.searchText = "agents"
            try await settle(500)
            model.selection = [id]
            try await settle(400)
            let page = try #require(model.foundEditor).page
            #expect(!page.hidesText && PageMode.saved == .page && page.selectedRange().location > 0)
            #expect(page.paper?.subviews.contains { $0.accessibilityIdentifier() == "pageMatch" } == true)
        }
    }

    @Test func typingInATranscriptMovesItsToDosAndIsUndone() async throws {
        let id = UUID.v7(), todo = try #require(library.addTodo("On the page", at: .inbox))
        try await inWindow { model, app, _ in
            try bring(id, 0, body: "One", app)
            library.link(RecordRef(.todo, todo), to: RecordRef(.note, id))
            model.revealNote(id)
            NoteEditor.setPageMode(.text)
            try await settle()
            let editor = try #require(model.noteEditor), before = editor.page.frame.height
            editor.focusText()
            editor.page.setSelectedRange(NSRange(location: 3, length: 0))
            editor.page.insertText(String(repeating: "\nmore", count: 60), replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(editor.page.frame.height > max(before, text(editor.page).maxY))
            editor.undoLast()
            #expect(editor.page.string == "One")
        }
    }

    @Test func aNewImageAndTranscriptComeInWhileItsOpen() async throws {
        let id = UUID.v7()
        try await inWindow { model, app, _ in
            try bring(id, 1, app)
            model.revealNote(id)
            try await settle()
            let editor = try #require(model.noteEditor), paper = try #require(editor.page.paper), was = paper.id
            #expect(library.snapshot.note(id)?.isUnread == true && editor.page.string.isEmpty)
            try bring(id, 0, body: "First line\n\nSecond line\n", app)
            try await settle()
            #expect(editor.page.paper === paper && paper.id != was && paper.id == library.snapshot.note(id)?.page)
            #expect(editor.page.string == "First line\n\nSecond line\n")
            // Read again while I'm in it: the cursor stays by its word.
            editor.focusText()
            editor.page.setSelectedRange(NSRange(location: 18, length: 0))
            try bring(id, 0, body: "A title\n\nFirst line\n\nSecond line\n", app)
            try await settle()
            #expect(editor.page.selectedRange().location == 27)
        }
    }

    @Test func aPageThatIsntHereSaysWhyAndCanBeTriedAgain() async throws {
        let id = UUID.v7()
        try await inWindow { model, app, _ in
            try bring(id, 0, app, isAway: true)
            model.revealNote(id)
            try await settle(500)
            let paper = try #require(model.noteEditor?.page.paper)
            #expect(paper.accessibilityHelp() == AttachmentStore.Failure.offline.description)
            #expect(paper.menu(for: NSEvent())?.items.contains { $0.title == "Try Again" } == true)
            #expect(paper.accessibilityLabel() == "Handwritten page, Page 2 of Offsite")
            // Copying what can't be had leaves what was copied before.
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("kept", forType: .string)
            paper.copyPage(to: board)
            try await settle()
            #expect(board.string(forType: .string) == "kept")
            try bring(id, 0, app)
            try await settle(500)
            #expect(paper.accessibilityHelp() == "Shows the page large")
        }
    }

    @Test func copyingThePageGivesThePictureAsItWasWritten() async throws {
        let id = UUID.v7(), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try await inWindow { model, app, _ in
            try bring(id, 0, app)
            model.revealNote(id)
            try await settle()
            try #require(model.noteEditor?.page.paper).copyPage(to: board)
            try await settle()
            #expect(board.data(forType: .png) == SampleHandwriting.image(of: SampleHandwriting.pages[0]))
            // Nothing that would be a broken image in another note.
            #expect(board.string(forType: .string) == nil)

            let note = try #require(library.snapshot.note(id)), files = NoteFiles(app: app)
            files.room = 500
            for only in [false, true] {
                let printed = NotePrint.view(for: note, pageOnly: only, width: 500, files: files)
                var pages: [UUID] = []
                printed.textStorage!.enumerateAttribute(.noteImage, in: NSRange(location: 0, length: printed.textStorage!.length)) { v, _, _ in if let v = v as? NoteImage { pages.append(v.id) } }
                #expect(pages == [note.page] && printed.string.contains("Personal sync") == !only)
            }
        }
    }

    @Test func sharingItsTextLeavesThePageOut() async throws {
        let id = UUID.v7()
        try await inWindow { _, app, _ in
            try bring(id, 0, app)
            let made = try await NoteSharing.text(of: try #require(library.snapshot.note(id)), files: app.attachments)
            #expect(made.text.string.contains("Personal sync") && made.missing == 0)
            #expect(!made.text.string.contains("\u{FFFC}") && !made.text.string.contains("Page 2"))
        }
    }

    @Test func darkPaperHasLightInkAndColoursStay() throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func look(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, dark: Bool) throws -> [Int] {
            let c = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            let out = try #require(PageLook.make(c.makeImage()!, dark: dark)?.dataProvider?.data) as Data
            return out.prefix(3).map(Int.init)
        }
        func isNear(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 2 } }
        let night = try look(1, 1, 1, dark: true)
        #expect(isNear(night, [0x2E, 0x2D, 0x2B]))
        #expect(try look(0, 0, 0, dark: true).allSatisfy { $0 > 230 })
        let day = try look(1, 1, 1, dark: false)
        #expect(isNear(day, [0xF9, 0xF8, 0xF4]))
        #expect(try look(0, 0, 0, dark: false) == [0, 0, 0])
        // What isn't drawn on is paper.
        let clear = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let blank = try #require(PageLook.make(clear.makeImage()!, dark: true)?.dataProvider?.data) as Data
        #expect(isNear(blank.prefix(3).map(Int.init), night))
        // Red ink is still red.
        let red = try look(0.8, 0.1, 0.1, dark: true)
        #expect(red[0] > red[1] + 60 && red[0] > red[2] + 60)
    }

    @Test func aFoundNoteOpensBesideTheResults() async throws {
        let id = UUID.v7(), other = try #require(library.addNote("Lunch", body: "nothing")), todo = try #require(library.addTodo("Sync server", at: .inbox))
        try await inWindow { model, app, _ in
            try bring(id, 0, app)
            model.revealNote(other)
            model.searchText = "sync server"
            try await settle(500)
            #expect(Set(model.foundOrder) == [id, todo] && model.shownEditor == nil)
            #expect(model.goToResults() && model.selection == [model.foundOrder[0]])
            model.selection = [id]
            try await settle()
            let found = try #require(model.foundEditor)
            #expect(found.id == id && model.shownEditor === found && found.page.window != nil && model.noteEditor?.id == other)
            // What's typed there is kept when another is chosen.
            found.page.insertText("Mine. ", replacementRange: NSRange(location: 0, length: 0))
            // Written so it's no longer what was looked for, it stays until I look for something else.
            let id2 = try #require(library.addNote("Sync server costs", body: "a"))
            try await settle(500)
            model.selection = [id2]
            try await settle()
            let mine = try #require(model.foundEditor)
            // Commands are for the note chosen, and to-dos for those listed.
            #expect(model.noteTargets == [id2] && model.targets.isEmpty && model.visibleTodos.map(\.id) == [todo])
            mine.page.title.insertText("Costs", replacementRange: NSRange(location: 0, length: 17))
            mine.flush()
            try await settle(500)
            #expect(!model.foundOrder.contains(id2) && model.foundEditor === mine && mine.page.window != nil)
            model.selection = [todo]
            try await settle()
            #expect(model.foundEditor == nil && model.targets == [todo] && library.snapshot.note(id)?.body.hasPrefix("Mine. ") == true)

            model.selection = [id]
            try await settle()
            library.deleteNotes([id])
            try await settle(500)
            #expect(model.foundEditor == nil && model.selection.isEmpty)
            model.searchScope = .todos
            model.searchText = ""
            #expect(model.shownEditor?.id == other && model.searchScope == .all && model.noteSelection == [other])
        }
    }
}
