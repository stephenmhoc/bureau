import AppKit
import BureauCore
import BureauEngine
import BureauKit
import SwiftUI
import Testing
@testable import BureauMac

/// Links between notes, in the real window: `>>`, ⌘K, following them, and links from other apps.
@MainActor
@Suite(.serialized)
struct NoteLinkTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))

    private func open(_ text: String, _ body: (NoteEditor, WindowModel, AppModel) async throws -> Void) async throws {
        let app = AppModel(library: library)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainWindow().environment(library).environment(app))
        window.orderBack(nil)
        defer { window.close() }
        try await quiet()
        let model = try #require(app.windows.allObjects.first), id = try #require(library.addNote("Trip", body: text))
        model.revealNote(id)
        try await quiet()
        let editor = try #require(model.noteEditor)
        editor.linking.pasteboard = NSPasteboard.withUniqueName()
        window.makeFirstResponder(editor.page)
        editor.page.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        try await body(editor, model, app)
        editor.linking.popover?.close()
    }

    /// `ms` where something is timed or animated.
    private func settle(_ ms: Int? = nil) async throws { if let ms { try await Task.sleep(for: .milliseconds(ms)) } else { try await quiet() } }

    private func type(_ s: String, in e: NoteEditor) {
        for c in s { e.page.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }

    @Test func choosingANoteAfterTwoArrows() async throws {
        let plan = try #require(library.addNote("Plan [B]", body: "x"))
        // Edited later, which is counted in milliseconds.
        try await Task.sleep(for: .milliseconds(5))
        library.addNote("Plants", body: "x")
        try await open("See") { e, _, _ in
            type(" >>", in: e)
            #expect(e.linking.completion?.choices.count == 2, "recent ones, and not this one")
            type("plan", in: e)
            #expect(e.linking.completion?.choices.map(\.title) == ["Plants", "Plan [B]", "New note called “plan”"])
            e.page.moveDown(nil)
            e.page.insertNewline(nil)
            #expect(e.page.string == "See " + RecordLink.markdown("Plan [B]", plan) && e.linking.completion == nil)
            #expect(e.page.selectedRange().location == e.page.string.utf16.count && e.session.text == e.page.string)
            e.page.undo(nil)
            #expect(e.page.string == "See >>plan", "one step")
            e.page.redo(nil)
            #expect(e.page.string == "See " + RecordLink.markdown("Plan [B]", plan))
        }
    }

    @Test func aNewNoteGoesInTheSamePlace() async throws {
        let area = try #require(library.addArea("Garden"))
        try await open("") { e, _, _ in
            library.moveNotes([e.id], to: NotePlace(area: area))
            type("See >>Seeds to buy", in: e)
            #expect(e.linking.completion?.choice?.target == .new("Seeds to buy"))
            e.page.insertTab(nil)
            let made = try #require(library.snapshot.notes.first { $0.title == "Seeds to buy" })
            #expect(made.area == area && e.page.string == "See " + RecordLink.markdown("Seeds to buy", made.id))
        }
    }

    @Test func itStaysOutOfTheWay() async throws {
        library.addNote("Plan", body: "x")
        try await open("a") { e, _, _ in
            // Esc leaves what was typed, and going on doesn't open it again.
            type(" >>pl", in: e)
            e.page.cancelOperation(nil)
            #expect(e.linking.completion == nil && e.page.string == "a >>pl")
            type("a", in: e)
            #expect(e.linking.completion == nil)
            // A quote in a quote, and code.
            type("\n>>", in: e)
            #expect(e.linking.completion != nil)
            type(" said", in: e)
            #expect(e.linking.completion == nil)
            type("\n`cat >>", in: e)
            #expect(e.linking.completion == nil)
            // Return at the start of a line where nothing matches is a new line.
            type("` \n\n>>zzz", in: e)
            #expect(e.linking.completion?.choices.count == 1)
            e.page.insertNewline(nil)
            #expect(e.page.string.hasSuffix(">>zzz\n") || e.page.string.hasSuffix(">>zzz\n>"), "\(e.page.string)")
            #expect(library.snapshot.notes.count == 2)
            // Pasted, it's only text; and so is an input method's.
            e.page.setSelectedRange(NSRange(location: 1, length: 0))
            e.insert(text: " >>", at: e.page.selectedRange())
            #expect(e.linking.completion == nil)
            e.page.setMarkedText(">>", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(e.linking.completion == nil)
        }
    }

    @Test func itFollowsTextFromElsewhereAndLeavesWithTheCursor() async throws {
        library.addNote("Plan", body: "x")
        try await open("one") { e, _, _ in
            type(" >>pl", in: e)
            var s = try #require(try library.store.record(RecordRef(.note, e.id)))
            e.flush()
            s = try #require(try library.store.record(RecordRef(.note, e.id)))
            try library.store.acknowledge(Dictionary(uniqueKeysWithValues: library.store.pending().map { ($0.id, .applied(seq: 1)) }))
            s.fields["body"] = .string("above\none >>pl")
            s.seq += 10
            try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
            library.reload()
            try await settle()
            #expect(e.page.string == "above\none >>pl" && e.linking.completion != nil)
            type("a", in: e)
            #expect(e.linking.completion?.choices.first?.title == "Plan")
            e.page.setSelectedRange(NSRange(location: 2, length: 0))
            #expect(e.linking.completion == nil)
        }
    }

    @Test func commandKMakesALink() async throws {
        let plan = try #require(library.addNote("Plan", body: "x"))
        try await open("the **big** plan") { e, _, _ in
            e.page.setSelectedRange(NSRange(location: 4, length: 12))
            // An address that's been copied is there to take.
            e.linking.pasteboard.setString("https://a.com/x", forType: .string)
            e.perform(.link)
            var draft = try #require(e.linking.draft?.0)
            #expect(draft.address == "https://a.com/x" && draft.name == "big plan" && draft.choices.isEmpty)
            draft.address = "pla"
            #expect(draft.choices.map(\.title) == ["Plan"] && draft.highlighted == 0 && draft.url == nil)
            draft.choose(draft.choices[0])
            #expect(draft.target == plan)
            e.linking.finish()
            #expect(e.page.string == "the [**big** plan](\(RecordLink.url(plan)))" && e.linking.popover == nil, "with its own marks")

            // With the cursor in it, the same one is changed.
            e.page.setSelectedRange(NSRange(location: 8, length: 0))
            e.perform(.link)
            draft = try #require(e.linking.draft?.0)
            #expect(draft.address == "Plan" && draft.name == "big plan" && draft.link != nil, "\(draft.address)")
            draft.address = "example.com"
            draft.name = "it"
            e.linking.finish()
            #expect(e.page.string == "the [it](https://example.com)")
            e.perform(.link)
            e.linking.finish(removing: true)
            #expect(e.page.string == "the it")
            for _ in 0..<3 { e.page.undo(nil) }
            #expect(e.page.string == "the **big** plan")
        }
    }

    @Test func aLinkWaitingInThePopoverFollowsItsPlace() async throws {
        try await open("see this") { e, _, _ in
            e.flush()
            try library.store.acknowledge(Dictionary(uniqueKeysWithValues: library.store.pending().map { ($0.id, .applied(seq: 1)) }))
            e.page.setSelectedRange(NSRange(location: 4, length: 4))
            e.perform(.link)
            try #require(e.linking.draft?.0).address = "a.com"
            var s = try #require(try library.store.record(RecordRef(.note, e.id)))
            s.fields["body"] = .string("Now see this")
            s.seq += 10
            try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
            library.reload()
            try await settle()
            e.linking.finish()
            #expect(e.page.string == "Now see [this](https://a.com)")
        }
    }

    /// What arrives just before the words isn't part of what they were.
    @Test func whatArrivesBeforeTheWordsStaysBeforeTheLink() async throws {
        try await open("this") { e, _, _ in
            e.flush()
            try library.store.acknowledge(Dictionary(uniqueKeysWithValues: library.store.pending().map { ($0.id, .applied(seq: 1)) }))
            e.page.setSelectedRange(NSRange(location: 0, length: 4))
            e.perform(.link)
            try #require(e.linking.draft?.0).address = "a.com"
            var s = try #require(try library.store.record(RecordRef(.note, e.id)))
            s.fields["body"] = .string("See this")
            s.seq += 10
            try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
            library.reload()
            try await settle()
            e.linking.finish()
            #expect(e.page.string == "See [this](https://a.com)")
        }
    }

    /// A click on a row while a word is being composed takes all of the word.
    @Test func choosingWhileComposing() async throws {
        try await open("See") { e, _, _ in
            let plan = try #require(library.addNote("Plan", body: "x"))
            type(" >>", in: e)
            let choice = try #require(e.linking.completion?.choices.first)
            e.page.setMarkedText("pl", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            e.linking.take(choice)
            #expect(e.page.string == "See " + RecordLink.markdown("Plan", plan) && !e.page.hasMarkedText())
        }
    }

    /// In a table's cell too, where a pipe in the title is kept from ending it.
    @Test func inACell() async throws {
        let plan = try #require(library.addNote("Plan | B", body: "x"))
        try await open("| A | B |\n|---|---|\n| x |  |\n") { e, model, _ in
            let cell = e.page.cell, link = "[Plan \\| B](\(RecordLink.url(plan)))"
            @MainActor func type(_ s: String) { for c in s { cell.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) } }
            e.tables.open(.init(1, 1), at: 0, .end)
            type("See >>")
            #expect(e.linking.completion?.choices.map(\.title) == ["Plan | B"])
            type("pl")
            cell.moveDown(nil)
            cell.moveUp(nil)
            #expect(e.linking.completion?.highlighted == 0 && e.tables.place == .init(1, 1), "the arrows are the list's")
            cell.insertNewline(nil)
            #expect(e.text == "| A | B |\n|---|---|\n| x | See \(link) |\n" && e.linking.completion == nil)
            #expect(e.tables.place == .init(1, 1) && cell.selectedRange().location == cell.string.utf16.count)
            e.undo()
            #expect(e.text.hasSuffix("| x | See >>pl |\n"), "one step")
            e.redo()
            // The link the cursor's in, from the cell.
            cell.setSelectedRange(NSRange(location: 6, length: 0))
            e.perform(.link)
            #expect(e.linking.draft?.0.address == "Plan | B" && e.linking.draft?.0.link != nil)
            e.linking.finish(removing: true)
            #expect(e.text.hasSuffix("| x | See Plan \\| B |\n") && e.tables.place == .init(1, 1))
            e.tables.open(.init(1, 0), at: 0, .all)
            e.perform(.link)
            let draft = try #require(e.linking.draft?.0)
            #expect(draft.name == "x")
            draft.address = "example.com/a|b"
            e.linking.finish()
            #expect(e.text.contains("| [x](https://example.com/a%7Cb) | See") && e.tables.place == .init(1, 0))
            // Esc closes the list and stays in the cell.
            type(" >>")
            #expect(e.linking.completion != nil && e.text.contains("%7Cb) >> |"), "typed after the link")
            cell.cancelOperation(nil)
            #expect(e.linking.completion == nil && e.tables.place == .init(1, 0))
            e.page.openTableLink(RecordLink.url(plan))
            #expect(model.noteEditor?.id == plan)
        }
    }

    /// A cell its row doesn't have yet, and words on either side of a line break.
    @Test func inACellThatIsntWrittenYet() async throws {
        try await open("| A | B | C |\n|---|---|---|\n| x |\n| one<br>two |\n") { e, _, _ in
            e.tables.open(.init(1, 2), at: 0, .end)
            e.perform(.link)
            try #require(e.linking.draft?.0).address = "example.com"
            e.linking.finish()
            #expect(e.tables.grid?.table.text(1, 2) == "https://example.com" && e.tables.grid?.table.text(1, 0) == "x")
            e.tables.open(.init(2, 0), at: 0, .all)
            e.perform(.link)
            #expect(e.linking.draft == nil)
            e.tables.open(.init(2, 0), at: 0, .at(NSRange(location: 4, length: 3)))
            e.perform(.link)
            try #require(e.linking.draft?.0).address = "example.com"
            e.linking.finish()
            #expect(e.text.hasSuffix("| one<br>[two](https://example.com) |\n"))
            // Words put before them on another device meanwhile don't have it split them.
            e.tables.open(.init(1, 0), at: 0, .all)
            e.perform(.link)
            try #require(e.linking.draft?.0).address = "example.com"
            e.session.edit(text: e.session.text.replacing("| x |", with: "| say x |"))
            e.pull()
            e.linking.finish()
            #expect(e.tables.grid?.table.text(1, 0) == "say [x](https://example.com)")
        }
    }

    @Test func anAddressAmongALinksWordsGoesWhereTheLinkDoes() async throws {
        try await open("[See https://a.com](https://b.com) x\n") { e, _, _ in
            let at = (e.page.string as NSString).range(of: "a.com").location
            #expect(e.page.textStorage?.attribute(.noteLink, at: at, effectiveRange: nil) as? String == "https://b.com")
            let printed = try #require(library.addNote("Printed", body: "See [Plan](\(RecordLink.url(UUID())))"))
            #expect(NotePrint.view(for: try #require(library.snapshot.note(printed)), width: 468).string.hasSuffix("See Plan"), "a PDF keeps what's hidden too")
        }
    }

    @Test func linksGoWhereTheySay() async throws {
        let plan = try #require(library.addNote("Plan", body: "x")), gone = UUID()
        try await open("a") { e, model, _ in
            let opened = OpenedLinks.openNote
            defer { OpenedLinks.openNote = opened }
            var window: UUID?
            OpenedLinks.openNote = { window = $0 }
            let url = try #require(NoteLinks.url(RecordLink.url(plan)))
            e.linking.follow(url, inNewWindow: true)
            #expect(window == plan && model.noteEditor?.id == e.id)
            e.linking.follow(.record(gone))
            #expect(e.problem != nil && model.noteEditor?.id == e.id)
            e.problem = nil
            for list in [ListID.project(gone), .area(plan)] {
                e.linking.follow(.list(list))
                #expect(e.problem != nil && model.noteEditor?.id == e.id)
                e.problem = nil
            }
            e.linking.follow(url)
            #expect(model.noteEditor?.id == plan)
            #expect(e.textView(e.page, willDisplayToolTip: RecordLink.url(plan), forCharacterAt: 0) == "Plan")
        }
        for no in ["bureau://add?title=x", "bureau://connect?u=x", "bureau://new-note", "file:///etc/hosts", "bureau-dev://show?id=today"] { #expect(NoteLinks.url(no) == nil, "\(no)") }
    }

    /// Any web page can open one of these.
    @Test func linksFromOtherAppsOnlyShowThings() async throws {
        let scheme = try #require(OpenedLinks.scheme)
        #expect(scheme == "bureau-dev", "a build from here leaves the installed app its own")
        let plan = try #require(library.addNote("Plan", body: "x"))
        var told: [String] = []
        let tell = OpenedLinks.tell, settings = OpenedLinks.openSettings
        defer { (OpenedLinks.tell, OpenedLinks.openSettings) = (tell, settings) }
        OpenedLinks.tell = { title, _ in told.append(title) }
        var showedSettings = false
        OpenedLinks.openSettings = { showedSettings = true }
        try await open("a") { e, model, app in
            @MainActor func go(_ s: String) { OpenedLinks.open(URL(string: s)!, app) }
            let before = library.snapshot.notes.map(\.body)
            go("bureau://show?id=\(plan)")
            #expect(model.noteEditor?.id == e.id, "not this build's")
            go("\(scheme)://show?id=\(plan)")
            #expect(model.noteEditor?.id == plan)
            go("\(scheme)://show?id=\(UUID())")
            #expect(told.count == 1 && model.noteEditor?.id == plan)
            go("\(scheme)://add?title=Buy")
            go("\(scheme)://delete?id=\(plan)")
            #expect(library.snapshot.todos.isEmpty && model.draft == nil && library.snapshot.notes.map(\.body) == before)
            go("\(scheme)://connect?u=https://evil.example.com&k=a&t=b&d=mac")
            #expect(app.connection == nil && app.pendingSetupLink?.hasPrefix("bureau://connect") == true && showedSettings)
            app.pendingSetupLink = nil
            go("\(scheme)://new-note")
            #expect(library.snapshot.notes.map(\.body) == before && model.noteEditor?.id == plan, "a page can't make notes")
        }
    }

    @Test func copyingALinkAndPastingItInANote() async throws {
        let plan = try #require(library.addNote("Plan", body: "x")), board = NSPasteboard.withUniqueName()
        NoteLinks.copy(URL(string: RecordLink.url(plan))!, titled: "Plan", to: board)
        #expect(board.string(forType: .string) == RecordLink.url(plan))
        try await open("See ") { e, _, _ in
            #expect(e.pasteRich(from: board))
            #expect(e.page.string == "See " + RecordLink.markdown("Plan", plan))
        }
    }

    /// Every shortcut in the Format menu works in the Quick Note panel, where the menus can't be relied on.
    @Test func quickNoteHasEveryFormatShortcut() throws {
        #expect(NoteStyleItems.shortcuts[.tick] != nil && NoteStyleItems.shortcuts[.move(up: true)] != nil)
        let codes: [Character: UInt16] = ["t": 17, "h": 4, "j": 38, "b": 11, "i": 34, "x": 7, "k": 40, "l": 37, "7": 26, "9": 25, "'": 39, "u": 32, "]": 30, "[": 33, "\u{F700}": 126, "\u{F701}": 125]
        for (command, s) in NoteStyleItems.shortcuts {
            var flags: NSEvent.ModifierFlags = []
            if s.modifiers.contains(.command) { flags.insert(.command) }
            if s.modifiers.contains(.shift) { flags.insert(.shift) }
            if s.modifiers.contains(.control) { flags.insert(.control) }
            if s.modifiers.contains(.option) { flags.insert(.option) }
            if "\u{F700}\u{F701}".contains(s.key.character) { flags.formUnion([.function, .numericPad]) }
            let code = try #require(codes[s.key.character])
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                                      characters: String(s.key.character), charactersIgnoringModifiers: String(s.key.character), isARepeat: false, keyCode: code))
            #expect(NoteStyleItems.command(for: event) == command, "\(command)")
        }
    }
}
