import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
import UIKit
@testable import Bureau

/// The note editor on a real text view: what another device sends arrives without disturbing the cursor, a word being composed or
/// undo, and nothing typed is lost.
@Suite(.serialized) @MainActor
struct NoteEditorTests {
    let library: Library
    let model: ScreenModel
    let window: UIWindow

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = ScreenModel(library: library)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
    }

    /// A note the server has, open and on screen.
    private func open(_ body: String, title: String = "Trip") throws -> NoteEditor {
        let id = try #require(library.addNote(title, body: body))
        try library.store.acknowledge(Dictionary(uniqueKeysWithValues: library.store.pending().map { ($0.id, .applied(seq: 1)) }))
        try arrive(id, body)
        model.openNote(id)
        let editor = try #require(model.note)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        editor.page.frame = controller.view.bounds
        controller.view.addSubview(editor.page)
        controller.view.layoutIfNeeded()
        return editor
    }

    /// Another device's version of a note's text.
    private func arrive(_ id: UUID, _ body: String) throws {
        var s = try #require(try library.store.record(RecordRef(.note, id)))
        s.fields["body"] = .string(body)
        s.seq += 1
        s.updatedBy = .agent(agent: "Claude Code", session: "s")
        try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
        library.reload()
    }

    private func body(_ e: NoteEditor) -> String? { library.snapshot.note(e.id)?.body }

    @Test func aChangeFromElsewhereKeepsTheSelectionAndUndo() async throws {
        let e = try open("one\ntwo\nthree\n")
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 8, length: 0)
        e.view.insertText("my ")
        e.view.selectedRange = NSRange(location: 11, length: 5)
        try arrive(e.id, "zero\none\ntwo\nthree\n")
        try await quiet()
        #expect(e.view.text == "zero\none\ntwo\nmy three\n")
        #expect((e.view.text as NSString).substring(with: e.view.selectedRange) == "three")
        #expect(body(e) == e.view.text)
        // Undo and redo still match the text they were made in.
        let undo = try #require(e.view.undoManager), after: String = e.view.text
        while undo.canUndo { undo.undo() }
        #expect(e.view.text == "zero\none\ntwo\nthree\n")
        #expect(e.session.text == e.view.text)
        while undo.canRedo { undo.redo() }
        #expect(e.view.text == after)
        #expect(e.session.text == after)
    }

    /// Undo is for what I did here: what an agent or another device wrote since stays.
    @Test func undoTakesBackOnlyWhatIDid() async throws {
        let e = try open("one\ntwo\nthree\n")
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 3, length: 0)
        e.view.insertText(" mine")
        try await quiet()
        try arrive(e.id, "one\ntwo\nthree, theirs\n")
        try await quiet()
        #expect(e.view.text == "one mine\ntwo\nthree, theirs\n")
        let undo = try #require(e.view.undoManager)
        #expect(undo.canUndo)
        undo.undo()
        #expect(e.view.text == "one\ntwo\nthree, theirs\n" && !undo.canUndo)
        #expect(e.session.text == e.view.text)
        e.session.save()
        #expect(body(e) == e.view.text)
        undo.redo()
        #expect(e.view.text == "one mine\ntwo\nthree, theirs\n" && !undo.canRedo)
        // An edit alone, with nothing of mine, leaves nothing to undo.
        while undo.canUndo { undo.undo() }
        try arrive(e.id, "one\ntwo\nthree, theirs again\n")
        try await quiet()
        #expect(!undo.canUndo)
    }

    @Test func typingUndoesARunAtATimeAndMovingStartsAnother() async throws {
        let e = try open("one\n"), undo = try #require(e.view.undoManager)
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 3, length: 0)
        for c in " two" { e.view.insertText(String(c)); try await Task.sleep(for: .milliseconds(20)) }
        e.view.selectedRange = NSRange(location: 0, length: 0)
        for c in "ab" { e.view.insertText(String(c)); try await Task.sleep(for: .milliseconds(20)) }
        e.view.deleteBackward()
        #expect(e.view.text == "aone two\n")
        undo.undo()
        #expect(e.view.text == "one two\n")
        undo.undo()
        #expect(e.view.text == "one\n" && !undo.canUndo)
        undo.redo()
        #expect(e.view.text == "one two\n" && e.view.selectedRange.location == 7)
    }

    @Test func commandsImagesAndVersionsAreStepsToUndo() async throws {
        let e = try open("one\ntwo\n"), undo = try #require(e.view.undoManager)
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 0, length: 3)
        e.format(.wrap("**"))
        #expect(e.view.text == "**one**\ntwo\n")
        e.format(.block(.check))
        let listed: String = e.view.text
        #expect(listed != "**one**\ntwo\n")
        e.use("an earlier version\n")
        #expect(e.view.text == "an earlier version\n" && body(e) == e.view.text)
        undo.undo()
        #expect(e.view.text == listed && e.session.text == listed)
        undo.undo()
        #expect(e.view.text == "**one**\ntwo\n")
        undo.undo()
        #expect(e.view.text == "one\ntwo\n" && e.view.selectedRange == NSRange(location: 0, length: 3) && !undo.canUndo)
        for _ in 0..<3 { undo.redo() }
        #expect(e.view.text == "an earlier version\n" && e.session.text == e.view.text)
    }

    @Test func aComposedWordIsOneStepAndIsntSavedUntilItsDone() async throws {
        let e = try open("one\n"), undo = try #require(e.view.undoManager)
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 3, length: 0)
        for part in ["n", "に", "にh", "にほ", "日本"] {
            e.view.setMarkedText(part, selectedRange: NSRange(location: part.utf16.count, length: 0))
            #expect(e.session.text == "one\n", "half a word was handed over")
        }
        e.view.unmarkText()
        try await quiet()
        #expect(e.session.text == "one日本\n")
        undo.undo()
        #expect(e.view.text == "one\n" && e.session.text == "one\n")
    }

    /// The app may not come back, and the note may not be opened again.
    @Test(arguments: ["background", "leaving", "save"]) func aWordStillBeingComposedIsKept(when: String) throws {
        let e = try open("one\n"), id = e.id
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 3, length: 0)
        e.view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0))
        switch when {
        case "background": library.saveNotes()
        case "leaving": model.closeNote()
        default: model.flushEdits()
        }
        #expect(library.snapshot.note(id)?.body == "oneにほ\n")
    }

    /// Accepting a word as it stands is heard of a moment later, which may be too late.
    @Test func aWordJustAcceptedIsKeptWhenLeavingAtOnce() throws {
        let e = try open("one\n"), id = e.id
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 3, length: 0)
        e.view.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0))
        e.view.unmarkText()
        e.view.title.setMarkedText("旅", selectedRange: NSRange(location: 1, length: 0))
        e.view.title.unmarkText()
        model.closeNote()
        let kept = library.snapshot.note(id)
        #expect(kept?.body == "one日本\n" && kept?.title.contains("旅") == true)
    }

    @Test func undoingInTheTitleLeavesATitleFromElsewhereAlone() async throws {
        let e = try open("one\n")
        e.view.title.becomeFirstResponder()
        e.view.title.selectedRange = NSRange(location: 4, length: 0)
        e.view.title.insertText(" to Rome")
        #expect(e.session.title == "Trip to Rome" && e.view.title.undoManager?.canUndo == true)
        e.session.save()
        library.set(RecordRef(.note, e.id), ["title": "Summer holiday"])
        try await quiet()
        #expect(e.view.title.text == "Summer holiday" && e.view.title.undoManager?.canUndo == false)
    }

    @Test func aTitleBeingComposedIsntSavedUntilItsDone() async throws {
        let e = try open("one\n")
        e.view.title.becomeFirstResponder()
        e.view.title.selectedRange = NSRange(location: 4, length: 0)
        e.view.title.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0))
        #expect(e.session.title == "Trip")
        library.saveNotes()
        #expect(library.snapshot.note(e.id)?.title == "Tripにほ")
    }

    @Test func aWordBeingComposedIsLeftAlone() async throws {
        let e = try open("one\ntwo\nthree\n")
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 13, length: 0)
        e.view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        #expect(e.view.markedTextRange != nil)
        try arrive(e.id, "one, theirs\ntwo\nthree\n")
        try await quiet()
        #expect(e.view.markedTextRange != nil, "the word ended")
        #expect(e.view.text == "one\ntwo\nthreeに\n")
        e.view.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0))
        e.view.unmarkText()
        e.view.insertText("!")
        try await quiet()
        #expect(e.view.text == "one, theirs\ntwo\nthree日本!\n")
        #expect(e.session.text == e.view.text)
        #expect(e.session.conflict == nil)
    }

    @Test func aWordAcceptedAsItStandsLetsTheChangeIn() async throws {
        let e = try open("one\ntwo\nthree\n")
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 13, length: 0)
        e.view.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0))
        try arrive(e.id, "one, theirs\ntwo\nthree\n")
        try await quiet()
        e.view.unmarkText()
        try await quiet()
        #expect(e.view.text == "one, theirs\ntwo\nthree日本\n")
        #expect(e.session.text == e.view.text)
    }

    @Test func aClosedNotesEditorGoesAway() async throws {
        weak var editor: NoteEditor?
        weak var session: NoteSession?
        try autoreleasepool {
            let id = try #require(library.addNote("Trip", body: "one"))
            model.openNote(id)
            _ = model.note?.page
            (editor, session) = (model.note, model.note?.session)
            #expect(editor != nil)
            model.closeNote()
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(editor == nil)
        #expect(session == nil)
    }

    @Test func voiceOverCanTickAndOpenWhatIsOnlyDrawn() throws {
        let e = try open("- [ ] Milk\n\nSee [the shop](https://example.com/a)\n")
        var opened: [String] = []
        e.openLink = { opened.append($0) }
        let actions = try #require(e.view.accessibilityCustomActions)
        #expect(actions.map(\.name) == ["Tick Milk", "Open the shop"])
        for a in actions { _ = a.actionHandler?(a) }
        #expect(e.view.text.hasPrefix("- [x] Milk"))
        #expect(opened == ["https://example.com/a"])
    }

    @Test func linksInNotesOnlyGoWhereTheyMay() {
        for ok in ["https://example.com", "mailto:a@example.com", "bureau://show?id=today"] { #expect(NoteEditor.url(ok)?.absoluteString == ok) }
        #expect(NoteEditor.url("example.com:8080/path")?.absoluteString == "https://example.com:8080/path")
        #expect(NoteEditor.url("bureau://show?id=\(UUID().uuidString)") != nil)
        for no in ["bureau://add?title=Pay%20them", "bureau://add?list=today", "bureau://connect?server=https://example.com", "javascript:alert(1)", "file:///etc/hosts", "shortcuts://run-shortcut?name=a"] { #expect(NoteEditor.url(no) == nil, "\(no)") }
    }

    @Test func typingJustAsAChangeArrivesKeepsBoth() async throws {
        let e = try open("one\ntwo\nthree\n")
        e.view.selectedRange = NSRange(location: 13, length: 0)
        try arrive(e.id, "one, theirs\ntwo\nthree\n")
        // Before the editor has heard of it.
        e.view.insertText("!")
        try await quiet()
        #expect(e.view.text == "one, theirs\ntwo\nthree!\n")
        e.session.save()
        #expect(body(e) == e.view.text)
    }

    @Test(arguments: ["background", "other note", "other list", "close", "command", "delete"])
    func whatIsTypedIsSavedBefore(_ command: String) throws {
        let e = try open("one"), id = e.id, other = try #require(library.addNote("Other"))
        e.view.selectedRange = NSRange(location: 3, length: 0)
        e.view.insertText(" more")
        #expect(library.snapshot.note(id)?.body == "one")
        switch command {
        case "background": model.saveEdits()
        case "other note": model.openNote(other)
        case "other list": model.go(to: .today)
        case "close": model.closeNote()
        case "command": model.flushEdits()
        default: model.deleteNote(id)
        }
        let saved = try library.store.record(RecordRef(.note, id))
        #expect(saved?.fields["body"] == "one more")
        #expect(saved?.deleted == (command == "delete"))
    }

    @Test func aNewNoteLeftBlankGoesAndOneWithWordsStays() throws {
        model.newNote()
        #expect(model.shown == .notes)
        let blank = try #require(model.noteID)
        model.newNote()
        #expect(library.snapshot.note(blank) == nil)
        let kept = try #require(model.note)
        kept.session.edit(title: "Kept")
        model.shown = nil
        #expect(library.snapshot.notes(in: .notes).map(\.title) == ["Kept"])
        #expect(library.trashCount == 0)
    }

    @Test func deletingABlankNoteLeavesNothingBehind() throws {
        model.newNote()
        let id = try #require(model.noteID)
        model.deleteNote(id)
        #expect(model.note == nil)
        #expect(library.trashCount == 0)
        #expect(model.session.lastError == nil)
    }

    @Test func tickingLeavesTheCursorAndTheKeyboard() throws {
        let e = try open("- [ ] Milk\n- [ ] Bread\n")
        e.view.selectedRange = NSRange(location: 8, length: 0)
        e.toggleCheck(at: 11)
        #expect(e.view.text == "- [ ] Milk\n- [x] Bread\n")
        #expect(e.view.selectedRange == NSRange(location: 8, length: 0))
        #expect(!e.view.isFirstResponder)
        e.toggleCheck(at: 11)
        #expect(e.view.text == "- [ ] Milk\n- [ ] Bread\n")
    }

    @Test func returnAndBackspaceInAList() throws {
        let e = try open("- [x] Milk")
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 10, length: 0)
        e.view.insertText("\n")
        #expect(e.view.text == "- [x] Milk\n- [ ] ")
        #expect(e.view.selectedRange.location == 17)
        e.view.deleteBackward()
        #expect(e.view.text == "- [x] Milk\n")
        // The cursor never stops inside the mark, where nothing shows.
        e.view.selectedRange = NSRange(location: 2, length: 0)
        #expect(e.view.selectedRange.location == 6)
        // An item under another goes out a level first.
        let nested = try open("- a\n  - b")
        nested.view.becomeFirstResponder()
        nested.view.selectedRange = NSRange(location: 8, length: 0)
        nested.view.deleteBackward()
        #expect(nested.view.text == "- a\n- b")
        nested.view.deleteBackward()
        #expect(nested.view.text == "- a\nb")
    }

    @Test func numbersFollowTheirItemsInOneStep() throws {
        let e = try open("1. a\n2. b\n3. c"), undo = try #require(e.view.undoManager)
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 4, length: 0)
        e.view.insertText("\n")
        #expect(e.view.text == "1. a\n2. \n3. b\n4. c" && e.view.selectedRange == NSRange(location: 8, length: 0))
        #expect(e.session.text == e.view.text)
        undo.undo()
        #expect(e.view.text == "1. a\n2. b\n3. c")
        e.view.selectedRange = NSRange(location: 9, length: 0)
        e.view.onTab(1)
        #expect(e.view.text == "1. a\n   1. b\n2. c" && undo.undoActionName == "Indent")
        undo.undo()
        #expect(e.view.text == "1. a\n2. b\n3. c")
        // The first has nothing to go under, and a tab in it would help nobody.
        e.view.selectedRange = NSRange(location: 4, length: 0)
        e.view.onTab(1)
        #expect(e.view.text == "1. a\n2. b\n3. c")
    }

    @Test func returnOnAnEmptyItemGoesOutAndRenumbers() throws {
        let e = try open("1. a\n   1. \n   2. b\n2. c")
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 11, length: 0)
        e.view.insertText("\n")
        #expect(e.view.text == "1. a\n2. \n   1. b\n3. c")
        e.view.undoManager?.undo()
        #expect(e.view.text == "1. a\n   1. \n   2. b\n2. c")
    }

    @Test func tabInTheTitleGoesToTheText() throws {
        let e = try open("one")
        e.view.title.becomeFirstResponder()
        // The text's own Tab, which the title is inside, isn't offered.
        #expect(e.view.keyCommands?.contains { $0.input == "\t" } != true)
        let tab = try #require(e.view.title.keyCommands?.first { $0.input == "\t" }?.action)
        _ = e.view.title.perform(tab)
        #expect(e.view.isFirstResponder && e.view.text == "one" && e.view.title.text == "Trip")
        // And back, where there's no list to take it.
        e.view.onTab(-1)
        #expect(e.view.title.isFirstResponder)
    }

    @Test func movingAndCheckingAreStepsToUndo() throws {
        let e = try open("- [x] a\n- [ ] b\n- [ ] c"), undo = try #require(e.view.undoManager)
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 7, length: 0)
        e.format(.move(up: false))
        #expect(e.view.text == "- [ ] b\n- [x] a\n- [ ] c" && e.view.selectedRange.location == 15)
        e.format(.moveTicked)
        e.format(.tick)
        #expect(e.view.text == "- [ ] b\n- [ ] c\n- [ ] a")
        e.format(.tickAll(true))
        #expect(e.view.text == "- [x] b\n- [x] c\n- [x] a")
        for _ in 0..<4 { undo.undo() }
        #expect(e.view.text == "- [x] a\n- [ ] b\n- [ ] c")
    }

    @Test func formattedTextIsPastedAsMarkdownUnlessPlainIsAskedFor() throws {
        let e = try open("see  now\n```\n\n```"), was: String = e.view.text
        defer { UIPasteboard.general.items = [] }
        e.view.becomeFirstResponder()
        UIPasteboard.general.setItems([["public.html": Data("<ul><li>x</li></ul><p>the <b>plan</b></p>".utf8), "public.utf8-plain-text": "x\n3. *plan*"]])
        e.view.selectedRange = NSRange(location: 4, length: 0)
        e.view.paste(nil)
        #expect(e.view.text == "see \n\n- x\n\nthe **plan** now\n```\n\n```")
        e.view.undoManager?.undo()
        #expect(e.view.text == was)
        // The words as they came, and in code always.
        e.view.selectedRange = NSRange(location: 4, length: 0)
        #expect(e.view.canPerformAction(#selector(UIResponderStandardEditActions.pasteAndMatchStyle(_:)), withSender: nil))
        e.view.pasteAndMatchStyle(nil)
        #expect(e.view.text == "see x\n3. *plan* now\n```\n\n```")
        e.view.undoManager?.undo()
        e.view.selectedRange = NSRange(location: 13, length: 0)
        e.view.paste(nil)
        #expect(e.view.text == "see  now\n```\nx\n3. *plan*\n```")
    }

    @Test func aCopyHasTheMarkdownAndItFormatted() throws {
        let e = try open("- [ ] a **b**\n- [x] c")
        defer { UIPasteboard.general.items = [] }
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 6, length: 15)
        e.view.copy(nil)
        #expect(UIPasteboard.general.string == "- [ ] a **b**\n- [x] c")
        let html = try #require(UIPasteboard.general.data(forPasteboardType: "public.html").map { String(decoding: $0, as: UTF8.self) })
        #expect(html.contains("<li>\u{2610} a <b>b</b></li>"))
        // Back in Bureau, it's the same.
        e.view.selectedRange = NSRange(location: 21, length: 0)
        e.view.insertText("\n\n")
        e.view.paste(nil)
        #expect(e.view.text.hasSuffix("\n\n- [ ] a **b**\n- [x] c"))
        e.view.selectedRange = NSRange(location: 8, length: 5)
        e.view.cut(nil)
        #expect(e.view.text.hasPrefix("- [ ] a") && !e.view.text.hasPrefix("- [ ] a **") && UIPasteboard.general.string == "**b**")
    }

    /// Share and dragging take the words as they are.
    @Test func aSetupLinkIsNotSharedOrDragged() throws {
        let link = "bureau://connect?token=abc", e = try open("the key \(link)\n\n| a |\n|---|\n| \(link) |\n")
        let edit = UIMenu(identifier: .standardEdit, children: []), share = UIMenu(identifier: .share, children: [])
        let all = NSRange(location: 0, length: 8 + link.utf16.count), words = NSRange(location: 0, length: 7), cell = NoteCellView()
        #expect(e.view.safe([edit, share], for: all) == [edit] && e.view.safe([edit, share], for: words) == [edit, share])
        #expect(e.view.textDragDelegate != nil && e.view.title.textDragDelegate != nil && cell.textDragDelegate === cell)
        #expect(e.view.holdsSetupLink(all) && !e.view.holdsSetupLink(words) && !e.view.holdsSetupLink(NSRange(location: 0, length: 9999)))
    }

    /// Bureau's own addresses, one of which can hold a key, are only for Bureau.
    @Test func whatsCopiedHasNoAddressOfBureausForOtherApps() throws {
        let plan = try #require(library.addNote("Plan", body: "x")), image = "bureau://attachment/\(UUID.v7().uuidString.lowercased())"
        let text = "**See [Plan](\(RecordLink.url(plan)))** and bureau://connect?token=abc\n- [ ] ![Hills](\(image)) `bureau://connect?token=abc`", e = try open(text), board = UIPasteboard.general
        defer { board.items = [] }
        func copied(_ view: UITextView, _ range: NSRange) -> [String] {
            view.selectedRange = range
            view.copy(nil)
            return [board.string ?? "", board.data(forPasteboardType: "public.html").map { String(decoding: $0, as: UTF8.self) } ?? ""]
        }
        e.view.becomeFirstResponder()
        let all = copied(e.view, NSRange(location: 0, length: text.utf16.count))
        #expect(all[0].hasPrefix("**See Plan** and") && all[0].contains("- [ ] Hills") && !all.contains { $0.lowercased().contains("bureau:") || $0.contains("abc") }, "\(all)")
        // In Bureau it's all there, either way it's pasted.
        for paste in [#selector(UIResponderStandardEditActions.paste(_:)), #selector(UIResponderStandardEditActions.pasteAndMatchStyle(_:))] {
            let other = try open("")
            other.view.becomeFirstResponder()
            other.view.perform(paste, with: nil)
            #expect(other.view.text == text)
        }
        // Only an address is nothing at all elsewhere, and still a link here. Nor is it left there while it's cut.
        let one = try open(RecordLink.url(plan) + " the words\n")
        one.view.becomeFirstResponder()
        one.view.selectedRange = NSRange(location: 0, length: RecordLink.url(plan).utf16.count)
        one.view.cut(nil)
        #expect(one.view.text == "the words\n" && !board.hasStrings && board.words == RecordLink.url(plan))
        one.undo()
        #expect(one.view.text == RecordLink.url(plan) + " the words\n")
        one.view.selectedRange = (one.view.text as NSString).range(of: "words")
        #expect(one.view.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        one.view.paste(nil)
        #expect(one.view.text == RecordLink.url(plan) + " the [words](\(RecordLink.url(plan)))\n")
        // A title, too.
        one.view.title.text = "Key bureau://connect?token=abc"
        one.view.title.becomeFirstResponder()
        one.view.title.selectedRange = NSRange(location: 0, length: one.view.title.text.utf16.count)
        one.view.title.copy(nil)
        #expect(board.string?.hasPrefix("Key") == true && board.string?.contains("abc") == false && board.copied?.raw == one.view.title.text)
        // The line's end goes with something bold.
        let bold = try open("**bold**\nhello world")
        bold.view.becomeFirstResponder()
        bold.view.selectedRange = NSRange(location: 0, length: 9)
        bold.view.copy(nil)
        bold.view.selectedRange = NSRange(location: 15, length: 0)
        bold.view.paste(nil)
        #expect(bold.view.text == "**bold**\nhello **bold**\nworld")
        // Out of a cell, into a cell.
        let t = try open("| a | b |\n|---|---|\n| see [Plan](\(RecordLink.url(plan))) |  |\n")
        t.tables.open(.init(1, 0), at: 0, .all)
        #expect(!copied(t.view.cell, NSRange(location: 0, length: t.view.cell.text.utf16.count)).contains { $0.contains("bureau:") } && board.string == "see Plan")
        t.tables.open(.init(1, 1), at: 0, .end)
        t.view.cell.paste(nil)
        #expect(t.tables.grid?.table.text(1, 1) == "see [Plan](\(RecordLink.url(plan)))")
    }

    /// Copy Link on a note, then pasted over some words, in the text or in a cell.
    @Test func aCopiedLinkPastedOverWordsLinksThem() throws {
        let plan = try #require(library.addNote("Plan", body: "x")), e = try open("the words\n\n| a |\n|---|\n| cell |\n")
        defer { UIPasteboard.general.items = [] }
        NoteLinker.copy(plan, in: library.snapshot)
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 4, length: 5)
        e.view.paste(nil)
        e.tables.open(.init(1, 0), at: (e.view.text as NSString).range(of: "| a").location, .all)
        e.view.cell.paste(nil)
        #expect(e.view.text == "the [words](\(RecordLink.url(plan)))\n\n| a |\n|---|\n| [cell](\(RecordLink.url(plan))) |\n")
    }

    @Test func aNoteIsReadOutWithoutItsMarkup() throws {
        let e = try open("- [ ] Milk\n  - [x] Eggs, see [Plan](\(RecordLink.url(.v7())))\n[Costs](bureau://attachment/\(UUID.v7().uuidString))\n")
        #expect(e.view.accessibilityValue == "Unchecked, Milk\n  Checked, Eggs, see Plan\nFile: Costs\n")
    }

    /// An input method, dictation or autocorrect that holds on to a place finds the word it meant there, or is refused.
    @Test func aLateReplacementLandsWhereItsWordWent() async throws {
        let e = try open("teh cat\n")
        e.view.becomeFirstResponder()
        let word = try #require(e.view.textRange(NSRange(location: 0, length: 3)))
        try arrive(e.id, "one\nteh cat\n")
        try await quiet()
        if e.view.text(in: word) == "teh" { e.view.replace(word, withText: "the") }
        try await quiet()
        #expect(["one\nteh cat\n", "one\nthe cat\n"].contains(e.view.text))
        #expect(e.session.text == e.view.text)
    }

    @Test func aNoteDeletedElsewhereComesBackIfIKeepTyping() throws {
        let e = try open("one")
        library.delete(RecordRef(.note, e.id))
        #expect(library.snapshot.note(e.id) == nil)
        e.view.selectedRange = NSRange(location: 3, length: 0)
        e.view.insertText("!")
        e.session.save()
        #expect(body(e) == "one!")
    }

    /// The title is inside the text, which UIKit gives the cursor to when the title lets go of it: the keyboard then came
    /// back only to leave again, and the app stood still for most of a second.
    @Test func leavingTheTitleDoesntBringTheKeyboardBack() throws {
        let e = try open("")
        e.view.title.becomeFirstResponder()
        #expect(e.view.title.isFirstResponder)
        nonisolated(unsafe) var began = 0
        let seen = NotificationCenter.default.addObserver(forName: UITextView.textDidBeginEditingNotification, object: e.view, queue: nil) { _ in began += 1 }
        defer { NotificationCenter.default.removeObserver(seen) }
        e.stopEditing()
        #expect(began == 0 && !e.view.isWriting && !e.view.title.isFirstResponder)
        e.view.becomeFirstResponder()
        #expect(e.view.isFirstResponder, "it can be written in again")
    }

    private static let wide = "| Option | What it costs |\n|---|---|\n| Keep going | Nothing now, but a day or two of somebody's time every month |\n| Buy | A lot of money, though someone else fixes it when it breaks |\n\nAfter\n"

    /// A long note isn't all laid out, so where its last line is can only be guessed at first.
    @Test(arguments: [false, true]) func theCursorIsOnScreenAtTheEndOfALongNote(hasTables: Bool) async throws {
        let e = try open((hasTables ? Self.wide : "") + String(repeating: "## A heading\n\nSome words that go on for long enough to need a second line on a phone.\n\n- one\n", count: 1000))
        e.view.selectedRange = NSRange(location: e.view.text.utf16.count, length: 0)
        e.view.becomeFirstResponder()
        e.page.covered.bottom = 300
        e.page.layoutIfNeeded()
        func place() throws -> (caret: CGRect, seen: CGRect) {
            (e.view.caretRect(for: try #require(e.view.selectedTextRange?.end)), e.view.bounds.inset(by: e.view.contentInset))
        }
        func isSeen() throws -> Bool { let (caret, seen) = try place(); return seen.contains(CGPoint(x: caret.midX, y: caret.midY)) }
        // And it stays there. What's laid out late can move it for a frame.
        var held = 0
        for _ in 0..<150 where held < 10 {
            held = try isSeen() ? held + 1 : 0
            try await Task.sleep(for: .milliseconds(20))
        }
        let (caret, seen) = try place()
        #expect(held == 10, "the cursor is at \(caret.midY), and \(seen.minY) to \(seen.maxY) shows")
    }

    /// A long note takes a key in about 6 ms here, unoptimised. The limit only catches it becoming slow to type in.
    @Test(arguments: [false, true]) func aLongNoteTakesKeysQuickly(hasTables: Bool) throws {
        let part = (hasTables ? Self.wide + "\n" : "") + "## A heading\n\nSome words with **bold**, *italic*, `code` and [a link](https://example.com) among them, to fill a line or two.\n\n- one\n- two\n- [ ] three\n\n> A quote.\n\n"
        let text = String(repeating: part, count: 100 * 1024 / part.utf8.count)
        let clock = ContinuousClock()
        var e: NoteEditor!
        let opening = try clock.measure { e = try open(text) }
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: text.utf16.count / 2 / part.utf16.count * part.utf16.count + (part as NSString).range(of: "words with").location, length: 0)
        var keys: [Duration] = []
        for _ in 0..<30 { keys.append(clock.measure { e.view.insertText("a"); e.view.layoutIfNeeded() }) }
        keys.sort()
        let save = clock.measure { e.session.save() }
        print("LONG NOTE tables \(hasTables) opening \(opening), key median \(keys[15]) worst \(keys[29]), save \(save)")
        #expect(keys[15] < .milliseconds(40))
    }
}
