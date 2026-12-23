import AppKit
import BureauCore
import BureauEngine
import BureauKit
import SwiftUI
import Testing
@testable import BureauMac

/// Lists, Undo, pasting and copying in the note editor. Pasteboards are ones of their own: the Mac's is the person's.
@MainActor
struct NoteTypingTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))

    private func open(_ text: String, _ body: (NoteEditor, WindowModel, AppModel) async throws -> Void) async throws {
        let app = AppModel(library: library)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainWindow().environment(library).environment(app))
        window.orderBack(nil)
        defer { window.close() }
        try await settle(400)
        let model = try #require(app.windows.allObjects.first), id = try #require(library.addNote("Trip", body: text))
        model.revealNote(id)
        try await settle(150)
        try await body(try #require(model.noteEditor), model, app)
    }

    private func settle(_ ms: Int = 60) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    private func type(_ s: String, in e: NoteEditor) {
        for c in s { e.page.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }

    private func arrive(_ id: UUID, _ body: String) throws {
        var s = try #require(try library.store.record(RecordRef(.note, id)))
        s.fields["body"] = .string(body)
        s.seq += 1
        try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
        library.reload()
    }

    private func acknowledge() throws { try library.store.acknowledge(Dictionary(uniqueKeysWithValues: library.store.pending().map { ($0.id, .applied(seq: 1)) })) }

    private func pasteboard(_ items: [NSPasteboard.PasteboardType: String]) -> NSPasteboard {
        let p = NSPasteboard.withUniqueName()
        for (type, s) in items { p.setData(Data(s.utf8), forType: type) }
        return p
    }

    @Test func numbersFollowTheirItemsInOneStep() async throws {
        try await open("1. a\n2. b\n3. c") { e, _, _ in
            e.page.setSelectedRange(NSRange(location: 4, length: 0))
            e.page.insertNewline(nil)
            #expect(e.page.string == "1. a\n2. \n3. b\n4. c" && e.page.selectedRange() == NSRange(location: 8, length: 0))
            #expect(e.session.text == e.page.string)
            e.page.undo(nil)
            #expect(e.page.string == "1. a\n2. b\n3. c")
            e.page.redo(nil)
            #expect(e.page.string == "1. a\n2. \n3. b\n4. c")
            // In under the first, and those after it close up.
            e.page.setSelectedRange(NSRange(location: 13, length: 0))
            e.page.insertTab(nil)
            #expect(e.page.string == "1. a\n2. \n   1. b\n3. c" && e.page.selectedRange().location == 16)
        }
    }

    @Test func tabOnTheFirstItemTypesNothing() async throws {
        try await open("- a") { e, _, _ in
            e.page.setSelectedRange(NSRange(location: 3, length: 0))
            e.page.insertTab(nil)
            #expect(e.page.string == "- a")
        }
        try await open("a") { e, _, _ in
            e.page.setSelectedRange(NSRange(location: 1, length: 0))
            e.page.insertTab(nil)
            #expect(e.page.string == "a\t")
        }
    }

    @Test func aStyleSwitchesOffWithTheCursorInIt() async throws {
        try await open("a **bold** b") { e, _, _ in
            e.page.setSelectedRange(NSRange(location: 6, length: 0))
            e.perform(.bold)
            #expect(e.page.string == "a bold b" && e.page.selectedRange() == NSRange(location: 4, length: 0))
        }
    }

    /// Typing, a step of the window's, and typing again come back in the order they were done.
    @Test func undoGoesInTheOrderThingsWereDone() async throws {
        try await open("one") { e, model, _ in
            @MainActor func pinned() -> Bool { library.snapshot.note(e.id)?.pinned ?? false }
            e.page.setSelectedRange(NSRange(location: 3, length: 0))
            type("A", in: e)
            try await settle()
            library.setPinned([e.id], true, undo: model.undo)
            try await settle()
            type("B", in: e)
            try await settle()
            #expect(e.page.string == "oneAB" && pinned())
            e.page.undo(nil)
            #expect(e.page.string == "oneA" && pinned())
            e.page.undo(nil)
            #expect(e.page.string == "oneA" && !pinned())
            try await settle()
            e.page.undo(nil)
            #expect(e.page.string == "one")
            #expect(e.nextUndo() == nil)
            e.page.redo(nil)
            #expect(e.page.string == "oneA" && !pinned())
            e.page.redo(nil)
            #expect(e.page.string == "oneA" && pinned())
            try await settle()
            e.page.redo(nil)
            #expect(e.page.string == "oneAB" && e.nextRedo() == nil)
        }
    }

    /// When what was typed last is gone, because it was changed elsewhere, ⌘Z doesn't take back something from before it.
    @Test func undoNeverFallsThroughToAnOlderStepOfTheWindow() async throws {
        try await open("one") { e, model, _ in
            library.setPinned([e.id], true, undo: model.undo)
            try await settle()
            e.page.setSelectedRange(NSRange(location: 3, length: 0))
            type(" mine", in: e)
            e.session.save()
            try acknowledge()
            try arrive(e.id, "theirs")
            try await settle(150)
            #expect(e.page.string == "theirs" && !e.history.canUndo)
            #expect(e.nextUndo() == nil)
            e.page.undo(nil)
            #expect(library.snapshot.note(e.id)?.pinned == true)
        }
    }

    /// The note's own window closes with its note, so the main window's Undo has it.
    @Test func deletingInANotesOwnWindowCanBeUndone() async throws {
        try await open("one") { e, model, app in
            let own = NoteWindowModel(NoteEditor(try #require(library.noteSession(e.id)), in: library, app: app), in: library, app: app)
            own.undo = UndoManager()
            own.deleteNotes([e.id])
            #expect(library.snapshot.note(e.id) == nil && own.undo?.canUndo == false)
            try await settle()
            model.undo?.undo()
            #expect(library.snapshot.note(e.id) != nil)
        }
    }

    @Test func voiceOverFindsAndTicksBoxes() async throws {
        try await open("words\n- [ ] **milk**\n- [x] eggs") { e, _, _ in
            e.page.window?.layoutIfNeeded()
            let boxes = e.page.boxElements().compactMap { $0 as? NoteBoxElement }
            #expect(boxes.map { $0.accessibilityLabel() } == ["milk", "eggs"] && boxes.map { $0.accessibilityValue() as? Int } == [0, 1])
            #expect(boxes.allSatisfy { $0.accessibilityRole() == .checkBox && !$0.accessibilityFrame().isEmpty })
            let first = try #require(boxes.first)
            #expect(first.accessibilityPerformPress())
            #expect(e.page.string == "words\n- [x] **milk**\n- [x] eggs")
        }
    }

    @Test func addressesAreStyledWhole() async throws {
        try await open("x\nsee https://en.wikipedia.org/wiki/A_(b)_c, and [w](https://a.com/x_(y)_z)") { e, _, _ in
            var found: [String] = []
            let storage = try #require(e.page.textStorage)
            storage.enumerateAttribute(.noteLink, in: NSRange(location: 0, length: storage.length)) { value, _, _ in if let s = value as? String { found.append(s) } }
            #expect(found == ["https://en.wikipedia.org/wiki/A_(b)_c", "https://a.com/x_(y)_z"])
        }
    }

    @Test func aLateCorrectionLeavesTextFromElsewhereAlone() async throws {
        try await open("teh cat") { e, _, _ in
            try acknowledge()
            try arrive(e.id, "one teh cat")
            try await settle()
            let late = NSTextCheckingResult.correctionCheckingResult(range: NSRange(location: 0, length: 3), replacementString: "the")
            e.page.handleTextCheckingResults([late], forRange: NSRange(location: 0, length: 7), types: NSTextCheckingResult.CheckingType.correction.rawValue, orthography: NSOrthography(dominantScript: "Latn", languageMap: [:]), wordCount: 2)
            #expect(e.page.string == "one teh cat")
        }
    }

    @Test func whatArrivesBetweenSavingAndSendingIsMerged() async throws {
        try await open("one\ntwo\nthree") { e, _, _ in
            try acknowledge()
            e.page.setSelectedRange(NSRange(location: 13, length: 0))
            type(" mine", in: e)
            e.session.save()
            // Sent from here, and answered with what another device had written, while more is typed.
            try acknowledge()
            type("!", in: e)
            try arrive(e.id, "one, theirs\ntwo\nthree mine")
            try await settle(150)
            #expect(e.page.string == "one, theirs\ntwo\nthree mine!")
            e.flush()
            #expect(library.snapshot.note(e.id)?.body == e.page.string)
        }
    }

    @Test func formattedTextIsPastedAsMarkdownInOneStep() async throws {
        try await open("see  now\n```\n\n```") { e, _, _ in
            let html = pasteboard([.html: "<a href=\"https://a.com\">the <b>plan</b></a>", .string: "the plan"])
            e.page.setSelectedRange(NSRange(location: 4, length: 0))
            #expect(e.pasteRich(from: html))
            #expect(e.page.string == "see [the **plan**](https://a.com) now\n```\n\n```")
            #expect(e.history.undos.last?.name == "Paste")
            e.page.undo(nil)
            #expect(e.page.string == "see  now\n```\n\n```")
            // In code, and from an editor, it's left to the plain words.
            e.page.setSelectedRange(NSRange(location: 13, length: 0))
            #expect(!e.pasteRich(from: html))
            e.page.setSelectedRange(NSRange(location: 4, length: 0))
            #expect(!e.pasteRich(from: pasteboard([.html: "<pre style=\"font-family:Menlo,monospace\"><b>let</b> a</pre>", .string: "let a"])))
            #expect(!e.pasteRich(from: pasteboard([.string: "1. *a*"])))
        }
    }

    /// A list that's pasted keeps the numbers it has, and one it's pasted into goes on.
    @Test func plainTextIsPastedAsItIs() async throws {
        try await open("") { e, _, _ in
            e.insert(text: "3. a\n7. b *c*\n\n  x", at: NSRange())
            #expect(e.page.string == "3. a\n7. b *c*\n\n  x")
        }
        try await open("1. a\n2. b") { e, _, _ in
            e.insert(text: "\n1. x", at: NSRange(location: 4, length: 0))
            #expect(e.page.string == "1. a\n2. x\n3. b")
        }
    }

    @Test func rtfIsReadByHowItLooks() throws {
        let text = NSMutableAttributedString()
        func add(_ s: String, _ size: CGFloat, _ traits: NSFontDescriptor.SymbolicTraits = [], _ more: [NSAttributedString.Key: Any] = [:]) {
            let d = NSFont(name: "Helvetica", size: size)!.fontDescriptor.withSymbolicTraits(traits)
            text.append(NSAttributedString(string: s, attributes: [.font: NSFont(descriptor: d, size: size)!].merging(more) { $1 }))
        }
        add("Plan\n", 24, .bold)
        add("Some ", 12); add("bold", 12, .bold); add(" and ", 12); add("gone", 12, [], [.strikethroughStyle: 1]); add(" ", 12); add("link", 12, [], [.link: URL(string: "https://a.com")!]); add("\n", 12)
        let list = NSMutableParagraphStyle()
        list.textLists = [NSTextList(markerFormat: .disc, options: 0)]
        add("\t•\tone\n\t•\ttwo\n", 12, [], [.paragraphStyle: list])
        let numbers = NSMutableParagraphStyle()
        numbers.textLists = [NSTextList(markerFormat: .disc, options: 0), NSTextList(markerFormat: .decimal, options: 0)]
        add("\t1.\ta\n\t2.\tb", 12, [], [.paragraphStyle: numbers])
        let rtf = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        #expect(RichPaste.read(html: nil, rtf: rtf)?.markdown() == "# Plan\n\nSome **bold** and ~~gone~~ [link](https://a.com)\n\n- one\n- two\n  1. a\n  2. b")
        // From a code editor, it's code.
        let code = NSAttributedString(string: "let a = 1", attributes: [.font: NSFont(name: "Menlo-Bold", size: 12)!])
        #expect(RichPaste.read(html: nil, rtf: try code.data(from: NSRange(location: 0, length: 9), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])) == nil)
    }

    @Test func aCopyHasTheMarkdownAndItFormatted() async throws {
        try await open("- [ ] a **b**\n- [x] c\n\n![p](bureau://attachment/0190aaaa-bbbb-7ccc-8ddd-eeeeffff0000)") { e, _, _ in
            let p = NSPasteboard.withUniqueName()
            e.page.setSelectedRange(NSRange(location: 6, length: e.page.string.utf16.count - 6))
            #expect(e.page.writeSelection(to: p, types: e.page.writablePasteboardTypes))
            #expect(p.string(forType: .string) == "- [ ] a **b**\n- [x] c\n\np" && p.copied?.raw == e.page.string)
            let html = try #require(p.string(forType: .html))
            #expect(html.contains("<li>\u{2610} a <b>b</b></li>") && !html.contains("bureau://"))
            // Apps that take RTF first would get the marks hidden rather than gone.
            #expect(p.data(forType: .rtf) == nil)
            // Back in Bureau, it's the same Markdown.
            #expect(RichPaste.read(html: p.data(forType: .html), rtf: nil) == nil)
        }
    }

    @Test func linesMoveAndTicksGather() async throws {
        try await open("- [x] a\n- [ ] b\n- [ ] c") { e, _, _ in
            e.page.setSelectedRange(NSRange(location: 7, length: 0))
            e.perform(.move(up: false))
            #expect(e.page.string == "- [ ] b\n- [x] a\n- [ ] c" && e.page.selectedRange().location == 15)
            e.perform(.moveTicked)
            #expect(e.page.string == "- [ ] b\n- [ ] c\n- [x] a")
            e.perform(.tickAll(true))
            #expect(e.page.string == "- [x] b\n- [x] c\n- [x] a")
            for _ in 0..<3 { e.page.undo(nil) }
            #expect(e.page.string == "- [x] a\n- [ ] b\n- [ ] c")
        }
    }

    /// A step taken back before something new was done, wherever that was, isn't done again.
    @Test func redoForgetsWhatWasUndoneBeforeSomethingNew() async throws {
        try await open("one") { e, model, _ in
            e.page.setSelectedRange(NSRange(location: 3, length: 0))
            library.setPinned([e.id], true, undo: model.undo)
            try await settle()
            e.page.undo(nil)
            #expect(library.snapshot.note(e.id)?.pinned == false)
            #expect(e.nextRedo()?.place == .window)
            type("B", in: e)
            #expect(e.nextRedo() == nil)
            e.page.undo(nil)
            #expect(e.page.string == "one" && e.nextRedo()?.place == .text)
            e.page.redo(nil)
            #expect(e.page.string == "oneB" && library.snapshot.note(e.id)?.pinned == false)
        }
    }

    @Test func aTitleFromElsewhereLeavesOlderStepsAlone() async throws {
        try await open("one") { e, model, _ in
            library.setPinned([e.id], true, undo: model.undo)
            try await settle()
            e.page.title.focusAtEnd()
            e.page.title.insertText("s", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(e.nextUndo()?.place == .title)
            e.page.title.show("Theirs")
            #expect(e.nextUndo() == nil)
        }
    }

    @Test func aTitlesWordAcceptedAsItStandsIsKept() async throws {
        try await open("one") { e, _, _ in
            e.page.title.focusAtEnd()
            e.page.title.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(e.session.title == "Trip")
            e.page.title.unmarkText()
            e.pull()
            #expect(e.page.title.string == "Trip日本" && e.session.title == "Trip日本")
        }
    }

    @Test func aCommandStraightAfterComposingHasTheWord() async throws {
        try await open("hello") { e, _, _ in
            e.page.setSelectedRange(NSRange(location: 5, length: 0))
            e.page.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            e.page.unmarkText()
            e.page.setSelectedRange(NSRange(location: 5, length: 2))
            e.perform(.bold)
            #expect(e.page.string == "hello**日本**" && e.session.text == e.page.string)
        }
    }

    @Test func returnOnAnEmptyItemGoesOutAndRenumbers() async throws {
        try await open("1. a\n   1. \n   2. b\n2. c") { e, _, _ in
            e.page.setSelectedRange(NSRange(location: 11, length: 0))
            e.page.insertNewline(nil)
            #expect(e.page.string == "1. a\n2. \n   1. b\n3. c")
            e.page.undo(nil)
            #expect(e.page.string == "1. a\n   1. \n   2. b\n2. c")
        }
    }

    @Test func theCursorGoesBeforeAWholeWindowsLineEnding() async throws {
        try await open("one\r\n- two") { e, _, _ in
            e.page.setSelectedRange(NSRange(location: 7, length: 0))
            e.page.moveLeft(nil)
            #expect(e.page.selectedRange().location == 3)
        }
    }
}
