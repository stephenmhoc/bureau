import AppKit
import BureauCore
import BureauEngine
import BureauKit
import SwiftUI
import Testing
@testable import BureauMac

/// The Quick Note panel, in the real window.
@MainActor
@Suite(.serialized)
struct QuickNoteTests {
    let library: Library
    let app: AppModel
    let quick: QuickNoteController

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac"))
        app = AppModel(library: library)
        quick = QuickNoteController(app: app)
    }

    private func settle(_ ms: Int = 150) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    private var editor: NoteEditor { get throws { try #require(quick.model?.noteEditor) } }

    @Test func whatIsWrittenIsKeptAndABlankOneIsNot() async throws {
        quick.show()
        defer { quick.close() }
        try await settle()
        #expect(quick.panel?.isVisible == true && library.snapshot.notes.count == 1)
        quick.close()
        #expect(quick.panel?.isVisible == false && library.snapshot.notes.isEmpty)

        quick.show()
        try editor.insert(text: "Ask about the tent", at: NSRange())
        quick.close()
        #expect(library.snapshot.notes.map(\.body) == ["Ask about the tent"])
    }

    @Test func itGoesOnWithTheLastOneForAWhile() async throws {
        let now = Date.now
        quick.show(now: now)
        defer { quick.close() }
        try editor.insert(text: "One", at: NSRange())
        let id = try editor.id
        quick.close(now: now)
        quick.show(now: now + 60)
        #expect(try editor.id == id)
        quick.newNote()
        #expect(try editor.id != id && library.snapshot.note(id)?.body == "One")
        quick.close(now: now + 120)
        quick.show(now: now + 600)
        #expect(try editor.id != id)
        quick.close(now: now + 600)
        #expect(library.snapshot.notes.map(\.id) == [id])
    }

    @Test func aBlankOneSurvivesTheWayToAWindow() async throws {
        quick.show()
        let id = try editor.id
        var opened: UUID?
        quick.openWindow = { opened = $0 }
        quick.openInWindow()
        #expect(opened == id && quick.model == nil && quick.panel?.isVisible == false)
        #expect(library.snapshot.note(id) != nil, "still there for the window to show")
        // The window has it now, and then doesn't.
        let session = try #require(library.noteSession(id))
        session.opened()
        try await settle(2300)
        #expect(library.snapshot.note(id) != nil)
        session.close()
        #expect(library.snapshot.note(id) == nil)
    }

    @Test func oneDeletedElsewhereCloses() async throws {
        quick.show()
        try editor.insert(text: "Gone soon", at: NSRange())
        try editor.flush()
        try await settle(300)
        library.deleteNotes([try editor.id])
        try await settle(300)
        #expect(quick.model == nil && quick.panel?.isVisible == false)
    }

    /// The panel closes with its note, so the main window's Undo has it.
    @Test func deletingItCanBeUndone() async throws {
        let model = WindowModel(library: library), undo = UndoManager(), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        model.window = window
        model.undo = undo
        app.windows.add(model)
        window.orderFront(nil)
        defer { window.close() }
        quick.show()
        try editor.insert(text: "Keep me", at: NSRange())
        let id = try editor.id
        try editor.flush()
        try await settle(300)
        #expect(app.frontWindow === model)
        quick.model?.deleteNotes([id])
        #expect(library.snapshot.note(id) == nil && undo.canUndo)
        try await settle(300)
        #expect(quick.model == nil)
        undo.undo()
        #expect(library.snapshot.note(id)?.body == "Keep me")
    }

    @Test func theMenusAreForThePanelWhileItHasTheKeyboard() async throws {
        quick.show()
        defer { quick.close() }
        try await settle()
        let panel = try #require(quick.panel)
        panel.becomeKey()
        #expect(quick.host?.host === quick.model)
        panel.resignKey()
        #expect(quick.host == nil)
    }

    /// The menus follow the window behind, so none of these may reach them.
    @Test func shortcutsAreTheNotes() async throws {
        quick.show()
        defer { quick.close() }
        try await settle()
        let panel = try #require(quick.panel)
        func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command, code: UInt16) throws -> Bool {
            panel.performKeyEquivalent(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                                                           windowNumber: panel.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)))
        }
        try editor.insert(text: "Tent", at: NSRange())
        try editor.focusText()
        try await settle()
        try editor.page.setSelectedRange(NSRange(location: 0, length: 4))
        #expect(try press("b", code: 11) && editor.text == "**Tent**")
        #expect(try press("L", [.command, .shift], code: 37) && editor.text.hasPrefix("- [ ] "))
        for (key, code) in [("t", 17), ("s", 1), ("d", 2), ("e", 14)] as [(String, UInt16)] { #expect(try press(key, code: code), "\(key) stops here") }
        let first = try editor.id
        #expect(try press("n", code: 45) && editor.id != first)
        #expect(try press("w", code: 13) && !panel.isVisible)
        #expect(library.snapshot.notes.map(\.id) == [first])
    }

    /// Tables work in the narrow panel, with the keys the menus would have.
    @Test func aTableIsMadeAndFilledInThePanel() async throws {
        quick.show()
        defer { quick.close() }
        try await settle()
        let panel = try #require(quick.panel), editor = try editor
        panel.setContentSize(NSSize(width: 320, height: 300))
        func press(_ key: String, _ modifiers: NSEvent.ModifierFlags, code: UInt16) throws {
            #expect(panel.performKeyEquivalent(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                                                                    windowNumber: panel.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))))
        }
        editor.focusText()
        try await settle()
        try press("t", [.command, .option], code: 17)
        #expect(editor.tables.place == .init(0, 0) && panel.firstResponder === editor.page.cell)
        try await settle()
        #expect(editor.isFocused)
        editor.page.cell.insertText("Day", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.page.cell.setSelectedRange(NSRange(location: 0, length: 3))
        try press("b", .command, code: 11)
        #expect(editor.text.contains("| **Day** |"))
        try press("L", [.command, .shift], code: 37)
        #expect(!editor.text.contains("[ ]"))
        try press("\u{F701}", [.command, .control, .function, .numericPad], code: 125)
        #expect(editor.tables.place == .init(1, 0) && editor.text.contains("|---|\n| **Day** |") || editor.text.contains("| --- |\n| **Day** |"))
        let grid = try #require(editor.tables.grid)
        #expect(grid.room < 320 && editor.page.tableHandles.allSatisfy { !$0.isHidden && $0.frame.minX >= 0 && $0.frame.maxX <= editor.page.bounds.maxX })
        // Esc leaves the cell first, and only then puts the panel away.
        editor.page.cell.cancelOperation(nil)
        #expect(panel.isVisible && !editor.tables.isOpen && panel.firstResponder === editor.page)
        editor.page.cancelOperation(nil)
        #expect(!panel.isVisible)
    }

    @Test func aSelectionBecomesANote() async throws {
        let pasteboard = NSPasteboard(name: .init("QuickNoteTests"))
        defer { pasteboard.releaseGlobally(); quick.close() }
        let before = MacAppDelegate.quickNote
        MacAppDelegate.quickNote = quick
        defer { MacAppDelegate.quickNote = before }
        let service = MacAppDelegate()
        var error: NSString = ""
        pasteboard.clearContents()
        pasteboard.setString("Venues\nThe Old Lifeboat House", forType: .string)
        service.newNoteWithSelection(pasteboard, userData: "", error: &error)
        #expect(library.snapshot.notes.map(\.title) == ["Venues"] && library.snapshot.notes.map(\.body) == ["The Old Lifeboat House"])
        #expect(try editor.session.title == "Venues" && quick.panel?.isVisible == true && error.length == 0)
        pasteboard.clearContents()
        service.newNoteWithSelection(pasteboard, userData: "", error: &error)
        #expect(library.snapshot.notes.count == 1 && error.length > 0)
    }
}
