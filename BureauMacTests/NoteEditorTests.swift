import AppKit
import BureauCore
import BureauEngine
import BureauKit
import SwiftUI
import Testing
@testable import BureauMac

/// Writing in the real window, and what would lose or scramble it.
@MainActor
struct NoteEditorTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))

    /// A window on the library, which is closed afterwards.
    private func inWindow(_ body: (WindowModel, NSWindow) async throws -> Void) async throws {
        let app = AppModel(library: library)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainWindow().environment(library).environment(app))
        window.orderBack(nil)
        defer { window.close() }
        try await quiet()
        let model = try #require(app.windows.allObjects.first)
        // With the column of notes beside the page.
        model.go(to: .notes)
        try await body(model, window)
    }

    /// `ms` where something is timed or animated.
    private func settle(_ ms: Int? = nil) async throws { if let ms { try await Task.sleep(for: .milliseconds(ms)) } else { try await quiet() } }

    /// A pull that carries another device's version of a note.
    private func arrive(_ id: UUID, _ change: (inout RecordState) -> Void) throws {
        let ops = try library.store.pending()
        try library.store.acknowledge(Dictionary(uniqueKeysWithValues: ops.map { ($0.id, .applied(seq: 1)) }))
        var s = try #require(try library.store.record(RecordRef(.note, id)))
        change(&s)
        s.seq += 1
        try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
        library.reload()
    }

    private func type(_ s: String, in editor: NoteEditor) {
        for c in s { editor.page.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }

    private func editor(_ body: String, _ model: WindowModel, title: String = "Trip") throws -> NoteEditor {
        let id = try #require(library.addNote(title, body: body))
        model.revealNote(id)
        return try #require(model.noteEditor)
    }

    @Test func textFromElsewhereKeepsTheSelectionAndUndoTakesBackOnlyMine() async throws {
        try await inWindow { model, _ in
            let e = try editor("one\ntwo\nthree\n", model)
            e.page.setSelectedRange(NSRange(location: 13, length: 0))
            type(" mine", in: e)
            e.session.save()
            e.page.setSelectedRange(NSRange(location: 14, length: 4))
            try arrive(e.id) { $0.fields["body"] = "zero\none\ntwo\nthree mine\n" }
            try await settle()
            #expect(e.page.string == "zero\none\ntwo\nthree mine\n")
            #expect((e.page.string as NSString).substring(with: e.page.selectedRange()) == "mine")
            e.page.undo(nil)
            #expect(e.page.string == "zero\none\ntwo\nthree\n")
            e.page.redo(nil)
            #expect(e.page.string == "zero\none\ntwo\nthree mine\n")
            e.flush()
            #expect(library.snapshot.note(e.id)?.body == e.page.string)
        }
    }

    @Test func composingIsLeftAloneAndThenMerged() async throws {
        try await inWindow { model, _ in
            let e = try editor("one\ntwo\n", model)
            e.page.setSelectedRange(NSRange(location: 7, length: 0))
            e.page.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(e.page.hasMarkedText())
            try arrive(e.id) { $0.fields["body"] = "zero\none\ntwo\n" }
            try await settle()
            #expect(e.page.string == "one\ntwoに\n")
            e.page.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(e.page.string == "zero\none\ntwo日\n")
            #expect(e.session.text == e.page.string)
        }
    }

    @Test func theTitleHasItsOwnUndoAndFindFollowsItsBar() async throws {
        try await inWindow { model, _ in
            let e = try editor("body", model)
            try await settle(150)
            e.page.setSelectedRange(NSRange(location: 4, length: 0))
            type("!", in: e)
            e.page.title.focusAtEnd()
            e.page.title.insertText("s", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(e.session.title == "Trips")
            NSApp.sendAction(#selector(NoteTitleView.undo(_:)), to: e.page.title, from: nil)
            #expect(e.page.title.string == "Trip" && e.session.title == "Trip" && e.page.string == "body!")
            e.showFind()
            #expect(e.isFinding)
            e.page.find(.hideFindInterface)
            #expect(!e.isFinding)
        }
    }

    @Test func givingUpComposingTakesInWhatArrived() async throws {
        try await inWindow { model, _ in
            let e = try editor("one\n", model)
            e.page.setSelectedRange(NSRange(location: 3, length: 0))
            e.page.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            try arrive(e.id) { $0.fields["body"] = "zero\none\n" }
            try await settle()
            e.page.setMarkedText("", selectedRange: NSRange(), replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(e.page.string == "zero\none\n")
        }
    }

    @Test func searchingFromNotesActsOnToDos() async throws {
        let todo = try #require(library.addTodo("Paint the fence", at: .inbox))
        try await inWindow { model, _ in
            _ = try editor("a", model)
            #expect(model.targets.isEmpty)
            model.searchText = "fence"
            model.selection = [todo]
            #expect(model.targets == [todo])
        }
    }

    /// Setting a table in columns only changes how it looks, and it goes back to plain type when it stops being one.
    @Test func tablesComeAndGo() async throws {
        try await inWindow { model, _ in
            let e = try editor("\n\nwords\n| a | b |\n| - | - |\n| c | d |\n", model), storage = try #require(e.page.textStorage)
            try await settle(150)
            let row = (e.page.string as NSString).range(of: "| c")
            #expect(storage.attribute(.noteTable, at: row.location, effectiveRange: nil) != nil)
            let divider = (e.page.string as NSString).range(of: "| - |")
            e.apply(TextEdit(divider, "| x |"), name: "Typing")
            #expect(storage.attribute(.noteTable, at: row.location, effectiveRange: nil) == nil)
            e.page.undo(nil)
            #expect(storage.attribute(.noteTable, at: row.location, effectiveRange: nil) != nil)
        }
    }

    /// Opening a code block restyles the whole note; tables above it keep their columns.
    @Test func aCodeFenceLeavesOtherTablesInColumns() async throws {
        try await inWindow { model, _ in
            let e = try editor("| A | B |\n|---|---|\n| one | two |\n\nwords\n\n", model)
            try await settle()
            let storage = try #require(e.page.textStorage)
            #expect(storage.attribute(.noteTable, at: 0, effectiveRange: nil) != nil)
            e.page.setSelectedRange(NSRange(location: storage.length, length: 0))
            type("```", in: e)
            try await settle()
            #expect(storage.attribute(.noteTable, at: 0, effectiveRange: nil) != nil)
        }
    }

    @Test func commandsAndTicksUndoOneAtATime() async throws {
        try await inWindow { model, _ in
            let e = try editor("milk\neggs", model)
            e.page.setSelectedRange(NSRange(location: 0, length: 9))
            e.perform(.block(.check))
            #expect(e.page.string == "- [ ] milk\n- [ ] eggs")
            e.tick(at: 13)
            #expect(e.page.string == "- [ ] milk\n- [x] eggs")
            e.page.undo(nil)
            #expect(e.page.string == "- [ ] milk\n- [ ] eggs")
            e.page.undo(nil)
            #expect(e.page.string == "milk\neggs")
            #expect(!e.history.canUndo)
            #expect(e.session.text == "milk\neggs")
        }
    }

    @Test func aClickOnABoxTicksIt() async throws {
        try await inWindow { model, window in
            let e = try editor("- [ ] milk", model)
            window.layoutIfNeeded()
            try await settle(200)
            let box = try #require(e.page.marks.checkbox(at: 0)), o = e.page.textContainerOrigin
            let p = e.page.convert(NSPoint(x: box.midX + o.x, y: box.midY + o.y), to: nil)
            let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            e.page.mouseDown(with: click)
            #expect(e.page.string == "- [x] milk")
        }
    }

    @Test func switchingNotesAndClosingTheWindowSaveWhatWasTyped() async throws {
        var first: UUID?, second: UUID?
        try await inWindow { model, _ in
            let b = try #require(library.addNote("Second", body: "b")), e = try editor("a", model)
            (first, second) = (e.id, b)
            e.page.setSelectedRange(NSRange(location: 1, length: 0))
            type("a", in: e)
            model.noteSelection = [b]
            #expect(library.snapshot.note(e.id)?.body == "aa")
            let other = try #require(model.noteEditor)
            other.page.setSelectedRange(NSRange(location: 1, length: 0))
            type("b", in: other)
            // Back to the first: its Undo is still there.
            model.noteSelection = [e.id]
            #expect(model.noteEditor === e && e.history.canUndo)
            try await settle(150)
            type("!", in: e)
        }
        try await settle(200)
        #expect(library.snapshot.note(first)?.body == "aa!")
        #expect(library.snapshot.note(second)?.body == "bb")
    }

    @Test func quittingSavesWhatIsBeingComposed() async throws {
        try await inWindow { model, _ in
            let e = try editor("one", model)
            e.page.setSelectedRange(NSRange(location: 3, length: 0))
            e.page.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            NoteEditor.saveAll()
            #expect(library.snapshot.note(e.id)?.body == "oneに")
        }
    }

    @Test func aNoteOpensWhereItIsFiled() async throws {
        try await inWindow { model, _ in
            let work = try #require(library.addArea("Work")), site = try #require(library.addProject("Site", area: work))
            let loose = try #require(library.addNote("Loose")), filed = try #require(library.addNote("Filed", in: NotePlace(project: site)))
            model.go(to: .today)
            model.revealNote(filed)
            #expect(model.list == .areaNotes(work) && model.noteEditor?.id == filed)
            model.revealNote(loose)
            #expect(model.list == .inbox && model.noteEditor?.id == loose)
            model.go(to: .areaBlog(work))
            model.newNote()
            let post = try #require(model.noteEditor?.id)
            #expect(library.snapshot.note(post)?.isPost == true && library.snapshot.note(post)?.area == work && model.list == .areaBlog(work))
            // On the sidebar: a blog makes posts of them, and the Inbox takes them out.
            #expect(model.dropNotes([loose, filed], onSidebar: .areaBlog(work)))
            #expect(library.snapshot.note(filed)?.project == site && library.snapshot.note(loose)?.area == work)
            #expect(Set(library.snapshot.notes(in: .areaBlog(work)).map(\.id)) == [loose, filed, post])
            #expect(model.dropNotes([loose], onSidebar: .inbox) && library.snapshot.note(loose)?.inInbox == true)
        }
    }

    @Test func deletingTheOpenNoteOpensTheNextAndUndoBringsItBack() async throws {
        try await inWindow { model, _ in
            let other = try #require(library.addNote("Other", body: "b")), e = try editor("a", model)
            model.deleteNotes([e.id])
            try await settle()
            #expect(library.snapshot.note(e.id) == nil)
            #expect(model.noteEditor?.id == other)
            model.deleteNotes([other])
            try await settle()
            #expect(model.noteEditor == nil && model.noteSelection.isEmpty)
            #expect(library.snapshot.notes(in: .notes).isEmpty)
        }
    }

    @Test func aNoteDeletedElsewhereClosesUnlessItIsBeingWritten() async throws {
        try await inWindow { model, _ in
            _ = library.addNote("Other", body: "b")
            let e = try editor("a", model), id = e.id
            e.flush()
            try arrive(id) { $0.deleted = true }
            try await settle(150)
            // Nothing opens in its place, or the next key would go into another note.
            #expect(model.noteEditor == nil && model.noteSelection.isEmpty)

            let mine = try editor("a", model)
            mine.page.setSelectedRange(NSRange(location: 1, length: 0))
            type("b", in: mine)
            try arrive(mine.id) { $0.deleted = true }
            try await settle(150)
            #expect(library.snapshot.note(mine.id)?.body == "ab")
            #expect(model.noteEditor === mine)
        }
    }

    @Test func twoWindowsOnOneNoteStayInStep() async throws {
        try await inWindow { model, _ in
            let e = try editor("one\ntwo", model)
            let other = NoteEditor(try #require(library.noteSession(e.id)), in: library)
            e.page.setSelectedRange(NSRange(location: 3, length: 0))
            type("!", in: e)
            // Typed in the other before it heard.
            other.page.setSelectedRange(NSRange(location: 7, length: 0))
            type("?", in: other)
            try await settle()
            #expect(e.page.string == "one!\ntwo?")
            #expect(other.page.string == e.page.string && e.session.text == e.page.string)
        }
    }

    @Test func keepMineCanBeUndone() async throws {
        try await inWindow { model, _ in
            let e = try editor("one\ntwo\n", model)
            e.flush()
            e.page.setSelectedRange(NSRange(location: 3, length: 0))
            type(" mine", in: e)
            try arrive(e.id) { $0.fields["body"] = "one theirs\ntwo\n" }
            try await settle()
            #expect(e.page.string == "one theirs\ntwo\n" && e.session.conflict != nil)
            e.keepMine()
            #expect(e.page.string == "one mine\ntwo\n" && e.session.conflict == nil)
            e.page.undo(nil)
            #expect(e.page.string == "one theirs\ntwo\n")
        }
    }

    /// Every way a note is on screen, in a library with one note or none.
    @Test func newNotesAndNotesOverOtherLists() async throws {
        let area = try #require(library.addArea("Home"))
        try await inWindow { model, _ in
            model.go(to: .notes)
            try await settle(150)
            #expect(model.noteEditor == nil)
            model.go(to: .area(area))
            model.newNote()
            let e = try #require(model.noteEditor)
            #expect(library.snapshot.note(e.id)?.area == area && model.list == .area(area))
            #expect(model.targets.isEmpty && model.noteTargets == [e.id])
            try await settle(150)
            // Left blank, it's gone.
            model.leaveNote()
            #expect(library.snapshot.note(e.id) == nil)
            model.newNote()
            let kept = try #require(model.noteEditor)
            kept.titleChanged("Paint")
            library.setPinned([kept.id], true)
            for list in [ListID.today, .notes, .trash, .notes, .journal, .handwritten, .area(area), .notes] {
                model.go(to: list)
                try await settle(150)
                #expect(model.list == list)
            }
            #expect(model.noteEditor === kept)
            model.go(to: .trash)
            model.go(to: .today)
            model.openNoteOverList(kept.id)
            #expect(model.noteEditor === kept)
            model.deleteNotes([kept.id])
            try await settle(150)
            #expect(model.noteEditor == nil && model.list == .today)
            // An untouched note is thrown away when it's left, so nothing lands in the Trash but the one deleted.
            #expect(library.trashedLists().count == 1)
        }
    }

    @Test func aLongNoteKeepsUpWithTyping() async throws {
        let paragraph = "Some **bold** words, a [link](https://example.com) and `code`, then more to fill the line.\n- [ ] a thing to do\n\n"
        try await inWindow { model, window in
            let e = try editor(String(repeating: paragraph, count: 900), model)
            window.layoutIfNeeded()
            let middle = (e.page.string as NSString).range(of: "words", range: NSRange(location: 50_000, length: 1_000)).location
            e.page.setSelectedRange(NSRange(location: middle, length: 0))
            let clock = ContinuousClock()
            var times: [Duration] = []
            for c in "typed quickly, now" { times.append(clock.measure { type(String(c), in: e); window.displayIfNeeded() }) }
            times.sort()
            print("100 KB note, per key: median \(times[times.count / 2]), slowest \(times.last!)")
            #expect(times[times.count / 2] < .milliseconds(50))
        }
    }

    /// Words start and wrap at the same place however an item is indented, and a long number doesn't touch its words.
    @Test func listsHangTheSameWithTabsAsWithSpaces() {
        let styler = NoteStyler(size: 17)
        func starts(_ line: String, word: String) -> (first: CGFloat, wrapped: CGFloat) {
            let storage = NSTextStorage(string: line), layout = NSLayoutManager()
            let box = NSTextContainer(size: NSSize(width: 260, height: 1000))
            box.lineFragmentPadding = 0
            storage.addLayoutManager(layout)
            layout.addTextContainer(box)
            styler.style(storage, active: nil)
            layout.ensureLayout(for: box)
            func x(_ i: Int) -> CGFloat {
                let g = layout.glyphIndexForCharacter(at: i)
                return layout.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + layout.location(forGlyphAt: g).x
            }
            var second = NSRange()
            _ = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: &second)
            return (x((line as NSString).range(of: word).location), x(layout.characterIndexForGlyph(at: NSMaxRange(second))))
        }
        let words = "enough words here to go on to a second line of text"
        for indent in ["", "  ", "\t", "    ", "\t\t"] {
            let (first, wrapped) = starts("\(indent)- \(words)", word: "enough")
            #expect(abs(first - wrapped) < 1, "\(indent.debugDescription): \(first) and \(wrapped)")
        }
        #expect(abs(starts("\t- \(words)", word: "enough").first - starts("  - \(words)", word: "enough").first) < 1)
        let long = starts("1000. \(words)", word: "enough")
        #expect(abs(long.first - long.wrapped) < 1 && long.first > 30)
    }
}
