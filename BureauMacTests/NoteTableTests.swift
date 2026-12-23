import AppKit
import BureauCore
import BureauEngine
import BureauKit
import SwiftUI
import Testing
@testable import BureauMac

/// Writing in a table as a grid, in the real window, while its text stays Markdown.
@Suite(.serialized) @MainActor
struct NoteTableTests {
    typealias Place = MarkdownTable.Place
    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))
    static let simple = "above\n| a | b |\n|---|---|\n| c | d |\nbelow\n"

    private func withNote(_ body: String, _ test: (NoteEditor, NSWindow) async throws -> Void) async throws {
        let app = AppModel(library: library)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainWindow().environment(library).environment(app))
        window.orderBack(nil)
        defer { window.close() }
        try await settle(300)
        let model = try #require(app.windows.allObjects.first), id = try #require(library.addNote("Trip", body: body))
        model.revealNote(id)
        let editor = try #require(model.noteEditor)
        try await settle(200)
        window.makeFirstResponder(editor.page)
        try await test(editor, window)
    }

    private func settle(_ ms: Int = 60) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    private func arrive(_ id: UUID, _ body: String, kind: String = "note") throws {
        let ops = try library.store.pending()
        try library.store.acknowledge(Dictionary(uniqueKeysWithValues: ops.map { ($0.id, .applied(seq: 1)) }))
        var s = try #require(try library.store.record(RecordRef(.note, id)))
        (s.fields["body"], s.fields["kind"]) = (.string(body), .string(kind))
        s.seq += 1
        try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
        library.reload()
    }

    private func type(_ s: String, _ e: NoteEditor) {
        for c in s { e.page.cell.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }
    private func open(_ e: NoteEditor, _ row: Int, _ column: Int, _ caret: NoteTableEditor.Caret = .end) {
        e.tables.open(Place(row, column), at: (e.page.string as NSString).range(of: "|").location, caret)
    }
    private func paste(_ s: String, html: String? = nil, _ e: NoteEditor) {
        let board = NSPasteboard.general, was = board.string(forType: .string)
        board.clearContents()
        board.setString(s, forType: .string)
        if let html { board.setString(html, forType: .html) }
        if e.tables.isOpen { e.page.cell.paste(nil) } else { e.page.paste(nil) }
        board.clearContents()
        if let was { board.setString(was, forType: .string) }
    }

    @Test func typingInACellIsAnEditOfTheNoteAndOneStepToUndo() async throws {
        try await withNote(Self.simple) { e, window in
            open(e, 1, 0)
            #expect(window.firstResponder === e.page.cell && e.page.cell.string == "c")
            type("at | x", e)
            #expect(e.page.string == Self.simple.replacingOccurrences(of: "| c ", with: "| cat \\| x "))
            #expect(e.session.text == e.page.string)
            e.page.cell.undo(nil)
            #expect(e.page.string == Self.simple && e.page.cell.string == "c" && e.tables.place == Place(1, 0))
            e.page.cell.redo(nil)
            #expect(e.page.cell.string == "cat | x" && window.firstResponder === e.page.cell)
            e.flush()
            #expect(library.snapshot.note(e.id)?.body == e.page.string)
        }
    }

    @Test func tabAndReturnGoThroughTheCellsAndAddRows() async throws {
        try await withNote(Self.simple) { e, _ in
            open(e, 0, 1)
            e.page.cell.insertTab(nil)
            #expect(e.tables.place == Place(1, 0) && e.page.cell.selectedRange().length == 1)
            e.page.cell.insertBacktab(nil)
            #expect(e.tables.place == Place(0, 1))
            open(e, 1, 1)
            e.page.cell.insertTab(nil)
            #expect(e.page.string.contains("| c | d |\n|  |  |\nbelow") && e.tables.place == Place(2, 0))
            type("new", e)
            e.page.cell.insertNewline(nil)
            #expect(e.tables.place == Place(3, 0))
            e.page.cell.insertNewlineIgnoringFieldEditor(nil)
            type("x", e)
            e.page.undo(nil)
            #expect(e.page.string.contains("| new |  |\n|  |  |\nbelow") && e.tables.place == Place(3, 0))
            e.page.undo(nil)
            #expect(e.page.string.contains("| new |  |\nbelow"))
            e.page.undo(nil)
            e.page.undo(nil)
            #expect(e.page.string == Self.simple && !e.history.canUndo)
        }
    }

    @Test func onlyOneCellIsOpenAndOpeningItMovesNothing() async throws {
        try await withNote("| **a** | b |\n|---|---|\n| c | d |\n\n| x | y |\n|---|---|\n| 3 | 4 |\n") { e, _ in
            open(e, 0, 0)
            let grid = try #require(e.tables.grid), edges = grid.edges
            // The marks that show in the open cell don't push the columns about.
            #expect(e.page.cell.string == "**a**" && grid.open?.words.string == "**a**")
            e.tables.close()
            #expect(grid.edges == edges)
            open(e, 0, 0)
            e.tables.open(Place(1, 1), at: (e.page.string as NSString).range(of: "| x").location, .end)
            #expect(grid.open == nil && e.tables.grid !== grid && e.page.cell.string == "4")
        }
    }

    @Test func aLineBreakIsABrAndTheRowGrows() async throws {
        try await withNote(Self.simple) { e, _ in
            open(e, 1, 0)
            let grid = try #require(e.tables.grid), was = grid.frame(Place(1, 0)).height
            e.page.cell.insertNewlineIgnoringFieldEditor(nil)
            type("two", e)
            #expect(e.page.string.contains("| c<br>two | d |") && grid.frame(Place(1, 0)).height > was + 10)
            #expect(e.tables.grid === grid)
        }
    }

    @Test func arrowsGoInThroughAndOut() async throws {
        try await withNote(Self.simple) { e, window in
            let page = e.page
            page.setSelectedRange(NSRange(location: 5, length: 0))
            page.moveRight(nil)
            #expect(e.tables.place == Place(0, 0) && page.cell.selectedRange().location == 0)
            page.cell.moveRight(nil)
            page.cell.moveRight(nil)
            #expect(e.tables.place == Place(0, 1))
            page.cell.moveDown(nil)
            #expect(e.tables.place == Place(1, 1))
            page.cell.moveDown(nil)
            #expect(!e.tables.isOpen && window.firstResponder === page)
            let below = (page.string as NSString).range(of: "below")
            #expect(NSLocationInRange(page.selectedRange().location, NSRange(location: below.location, length: 6)))
            page.moveUp(nil)
            #expect(e.tables.place?.row == 1)
            page.cell.moveUp(nil)
            page.cell.moveUp(nil)
            #expect(!e.tables.isOpen && page.selectedRange().location <= 5)
            page.setSelectedRange(NSRange(location: below.location, length: 0))
            page.moveLeft(nil)
            #expect(e.tables.place == Place(1, 1) && page.cell.selectedRange().location == 1)
            page.cell.cancelOperation(nil)
            #expect(!e.tables.isOpen && page.selectedRange().location == below.location && page.string == Self.simple)
        }
    }

    @Test func leavingATableThatEndsTheNoteMakesALineToWriteOn() async throws {
        try await withNote("| a | b |\n|---|---|\n| c | d |") { e, _ in
            open(e, 1, 1)
            e.page.cell.moveDown(nil)
            #expect(e.page.string == "| a | b |\n|---|---|\n| c | d |\n" && e.page.selectedRange().location == e.page.string.utf16.count)
            // Not a row of the table to anything else that reads it.
            e.page.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(e.page.string.hasSuffix("| d |\n\nx"))
            open(e, 0, 0)
            e.page.cell.moveUp(nil)
            #expect(e.page.window?.firstResponder === e.page.title)
            e.page.title.insertNewline(nil)
            #expect(e.page.string.hasPrefix("\n| a") && !e.tables.isOpen)
        }
    }

    /// The pipes and dashes can't be got at: a table goes whole or not at all.
    @Test func selectingAndDeletingTakesATableWhole() async throws {
        try await withNote(Self.simple) { e, _ in
            let page = e.page, s = page.string as NSString, table = NSRange(location: 6, length: 29)
            page.setSelectedRange(NSRange(location: 3, length: 12))
            #expect(page.selectedRange() == NSRange(location: 3, length: 32))
            page.deleteBackward(nil)
            #expect(page.string == "abo\nbelow\n")
            page.undo(nil)
            #expect(page.string == Self.simple)
            page.setSelectedRange(NSRange(location: s.range(of: "below").location, length: 0))
            page.deleteBackward(nil)
            #expect(page.selectedRange() == table && page.string == Self.simple)
            page.deleteBackward(nil)
            #expect(page.string == "above\n\nbelow\n")
            page.undo(nil)
            page.setSelectedRange(NSRange(location: 5, length: 0))
            page.deleteForward(nil)
            #expect(page.selectedRange() == table)
            // Up to the table and no further.
            page.setSelectedRange(NSRange(location: 2, length: 4))
            page.insertText("", replacementRange: page.selectedRange())
            #expect(page.string == "ab\n" + (Self.simple.dropFirst(6)))
            page.selectAll(nil)
            page.deleteBackward(nil)
            #expect(page.string == "")
        }
    }

    @Test func aChangeFromElsewhereMovesTheCellBeingWrittenIn() async throws {
        try await withNote(Self.simple) { e, window in
            open(e, 1, 1)
            type("!", e)
            e.flush()
            try arrive(e.id, "top\nabove\n| a | b |\n|---|---|\n| new | row |\n| c | d! |\nbelow\n")
            try await settle()
            #expect(e.tables.place == Place(2, 1) && window.firstResponder === e.page.cell)
            type("?", e)
            #expect(e.page.string == "top\nabove\n| a | b |\n|---|---|\n| new | row |\n| c | d!? |\nbelow\n")
            e.page.undo(nil)
            e.page.undo(nil)
            #expect(e.page.string == "top\nabove\n| a | b |\n|---|---|\n| new | row |\n| c | d |\nbelow\n")
            e.flush()
            try arrive(e.id, "top\nabove\n| a | b |\n|---|---|\n| new | row |\nbelow\n")
            try await settle()
            #expect(!e.tables.isOpen && e.page.string.hasSuffix("| row |\nbelow\n") && !e.tables.isOpen)
        }
    }

    @Test func aWordBeingComposedInACellIsLeftAloneAndKept() async throws {
        try await withNote(Self.simple) { e, _ in
            open(e, 1, 0)
            e.page.cell.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(e.page.string == Self.simple)
            try arrive(e.id, "zero\n" + Self.simple)
            try await settle()
            #expect(e.page.cell.hasMarkedText() && e.page.string == Self.simple)
            e.page.cell.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            #expect(e.page.string == "zero\n" + Self.simple.replacingOccurrences(of: "| c ", with: "| c日 ") && e.tables.place == Place(1, 0))
            e.page.cell.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            NoteEditor.saveAll()
            #expect(library.snapshot.note(e.id)?.body.contains("| c日に |") == true)
        }
    }

    @Test func theMenusCommandsKeepTheCell() async throws {
        try await withNote(Self.simple) { e, _ in
            open(e, 1, 0)
            #expect(!e.tables.can(.moveRowDown) && e.tables.can(.moveRowUp))
            e.tables.perform(.addColumnAfter)
            #expect(e.page.string.contains("| a |  | b |") && e.tables.place == Place(1, 1))
            type("x", e)
            e.tables.perform(.moveColumnRight)
            #expect(e.page.string.contains("| c | d | x |") && e.tables.place == Place(1, 2) && e.page.cell.string == "x")
            e.tables.perform(.alignRight)
            #expect(e.page.string.contains("--:") && e.tables.isOn(.alignRight) && e.cell?.alignment == .right)
            e.tables.perform(.moveRowUp)
            #expect(e.page.string.contains("| c | d | x |\n") && e.tables.place == Place(0, 2))
            for _ in 0..<5 { e.page.undo(nil) }
            #expect(e.page.string == Self.simple)
            open(e, 1, 0)
            e.tables.perform(.convertToText)
            #expect(e.page.string == "above\na\tb\nc\td\nbelow\n" && !e.tables.isOpen)
            e.page.undo(nil)
            open(e, 0, 0)
            e.tables.perform(.deleteTable)
            #expect(e.page.string == "above\n\nbelow\n" && e.page.window?.firstResponder === e.page)
        }
    }

    @Test func insertingATableStartsInItsFirstCell() async throws {
        try await withNote("words\nmore") { e, window in
            e.page.setSelectedRange(NSRange(location: 2, length: 0))
            e.perform(.table)
            #expect(e.page.string == "words\n\n|  |  |\n| --- | --- |\n|  |  |\n\nmore")
            #expect(e.tables.place == Place(0, 0) && window.firstResponder === e.page.cell)
            type("Day", e)
            e.perform(.bold)
            #expect(e.page.string.contains("| **Day** |"))
            for _ in 0..<3 { e.page.undo(nil) }
            #expect(e.page.string == "words\nmore" && window.firstResponder === e.page)
        }
    }

    @Test func pastingRowsFillsCells() async throws {
        try await withNote(Self.simple) { e, _ in
            open(e, 1, 1)
            paste("1\t2\n3\t4", e)
            #expect(e.page.string.contains("| a | b |  |\n|---|---|---|\n| c | 1 | 2 |\n|  | 3 | 4 |\nbelow"))
            #expect(e.tables.place == Place(2, 2))
            e.page.undo(nil)
            #expect(e.page.string == Self.simple)
            open(e, 1, 1)
            paste("one line\n", e)
            #expect(e.page.string.contains("| done line |"))
            paste("x\ny", e)
            #expect(e.page.string.contains("| done linex<br>y |"))
        }
    }

    @Test func formattedTextIsPastedInCellsAndCopiedFromThem() async throws {
        try await withNote(Self.simple) { e, window in
            let table = "<table><tr><td><b>1</b></td><td>2 | 2</td></tr><tr><td>3</td><td><i>4</i></td></tr></table>"
            open(e, 1, 0)
            paste("1\t2", html: table, e)
            #expect(e.page.string.contains("| 1 | 2 \\| 2 |\n| 3 | *4* |\nbelow") || e.page.string.contains("| **1** | 2 \\| 2 |\n| 3 | *4* |\nbelow"), "\(e.page.string)")
            #expect(e.history.undos.last?.name == "Paste")
            e.page.undo(nil)
            #expect(e.page.string == Self.simple)
            open(e, 1, 1)
            type("x ", e)
            paste("bold", html: "<b>bold</b>", e)
            type("!", e)
            #expect(e.page.string.contains("| dx **bold**! |"))
            // Each is a step of its own.
            e.page.undo(nil)
            #expect(e.page.cell.string == "dx **bold**")
            e.page.undo(nil)
            #expect(e.page.string.contains("| dx |"))
            type("**b**", e)
            e.page.cell.setSelectedRange(NSRange(location: 0, length: e.page.cell.string.utf16.count))
            let board = NSPasteboard(name: .init("NoteTableTests"))
            defer { board.releaseGlobally() }
            #expect(e.page.cell.writeSelection(to: board, types: [.string, .html]))
            #expect(board.string(forType: .html)?.contains("<b>b</b>") == true || board.string(forType: .html)?.contains("<strong>b</strong>") == true)
            // On the page a table is a grid at once, and under another it stays another.
            e.tables.leave(above: false)
            e.page.setSelectedRange(NSRange(location: 0, length: e.page.string.utf16.count))
            paste("x", html: table, e)
            let first = e.page.string
            #expect(e.tableRange(at: 3) != nil && first.contains("| 3 | *4* |"))
            #expect(e.tables.isOpen || window.firstResponder === e.page)
        }
    }

    @Test func movingUpAndDownMovesTheRowAndPassesTablesWhole() async throws {
        try await withNote(Self.simple) { e, _ in
            open(e, 1, 1)
            e.perform(.move(up: true))
            #expect(e.page.string.hasPrefix("above\n| c | d |\n|---|---|\n| a | b |") && e.tables.place == Place(0, 1))
            e.perform(.move(up: true))
            e.perform(.block(.check))
            e.perform(.tick)
            e.page.undo(nil)
            #expect(e.page.string == Self.simple && !e.history.canUndo)
            e.tables.leave(above: true)
            e.perform(.move(up: false))
            #expect(e.page.string == "| a | b |\n|---|---|\n| c | d |\nabove\nbelow\n" && !e.tables.isOpen)
            #expect(e.tableRange(at: 3) == NSRange(location: 0, length: 30))
            e.page.undo(nil)
            #expect(e.page.string == Self.simple && e.tableRange(at: 10) != nil)
        }
    }

    /// What's being composed in one cell goes in before another opens, wherever that moves it to.
    @Test func composingInOneTableThenClickingAnother() async throws {
        try await withNote(Self.simple + "\n| x | y |\n|---|---|\n| z | w |\n") { e, _ in
            open(e, 0, 0)
            e.page.cell.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            e.tables.open(Place(1, 1), at: (e.page.string as NSString).range(of: "| x").location, .end)
            #expect(e.page.cell.string == "w" && e.tables.place == Place(1, 1))
            type("!", e)
            #expect(e.page.string == Self.simple.replacingOccurrences(of: "| a ", with: "| aにほんご ") + "\n| x | y |\n|---|---|\n| z | w! |\n")
        }
    }

    @Test func changesAllAroundATableLeaveItsCellAndGridAlone() async throws {
        let cells = (1...12).map { "column number \($0)" }.joined(separator: " | "), dashes = "|" + String(repeating: "---|", count: 12)
        try await withNote("one\n| \(cells) |\n\(dashes)\n| \(cells) |\ntwo\n") { e, window in
            open(e, 1, 11)
            type(" ", e)
            let grid = try #require(e.tables.grid), scroll = grid.scroll
            #expect(scroll > 0)
            e.flush()
            try arrive(e.id, "ONE\n| \(cells) |\n\(dashes)\n| new |\n| \(cells) |\nTWO\n")
            try await settle()
            #expect(e.tables.grid === grid && grid.scroll == scroll && e.tables.place == Place(2, 11) && window.firstResponder === e.page.cell)
            // The space that only the cell has stays for the next word.
            type("x", e)
            #expect(e.page.string.contains("column number 12 x |\nTWO"))
        }
    }

    @Test func aCellThatGoesFromTheNotesEndLeavesTheCursorOutside() async throws {
        try await withNote("top\n| a | b |\n|---|---|\n| c | d |") { e, window in
            open(e, 1, 1)
            try arrive(e.id, "top\n| a |\n|---|\n| c |")
            try await settle()
            #expect(!e.tables.isOpen && e.page.selectedRange() == NSRange(location: 3, length: 0) && window.firstResponder === e.page)
        }
    }

    @Test func undoFromTheTextGoesToTheCellItWasIn() async throws {
        try await withNote(Self.simple) { e, _ in
            open(e, 0, 0)
            type("x", e)
            e.tables.leave(above: false)
            e.page.setSelectedRange(NSRange(location: e.page.string.utf16.count - 2, length: 0))
            e.page.undo(nil)
            #expect(e.page.string == Self.simple && e.tables.place == Place(0, 0))
        }
    }

    @Test func deletingAWordStopsAtATable() async throws {
        try await withNote(Self.simple) { e, _ in
            e.page.setSelectedRange((e.page.string as NSString).range(of: "below"))
            e.page.setSelectedRange(NSRange(location: e.page.selectedRange().location, length: 0))
            e.page.deleteWordBackward(nil)
            #expect(e.page.string == Self.simple)
            e.page.setSelectedRange(NSRange(location: 5, length: 0))
            e.page.deleteWordForward(nil)
            #expect(e.page.string == Self.simple)
        }
    }

    /// Dashes typed by hand stay where they are until they're finished.
    @Test func aTableTypedAsMarkdownBecomesAGrid() async throws {
        try await withNote("") { e, _ in
            @MainActor func write(_ s: String) { for c in s { e.page.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) } }
            write("| a | b |")
            e.page.insertNewline(nil)
            write("|---|---|")
            #expect(e.page.string == "| a | b |\n|---|---|" && !e.tables.isOpen)
            e.page.insertNewline(nil)
            #expect(e.page.string == "| a | b |\n|---|---|\n|  |  |" && e.tables.place == Place(1, 0), "\(e.page.string) \(String(describing: e.tables.place)) \(e.page.selectedRange())")
        }
    }

    @Test func aWideTableIsStillAGridAndScrolls() async throws {
        let cells = (1...12).map { "column number \($0)" }.joined(separator: " | ")
        try await withNote("| \(cells) |\n|" + String(repeating: "---|", count: 12) + "\n| \(cells) |\n") { e, _ in
            open(e, 0, 0)
            let grid = try #require(e.tables.grid)
            #expect(grid.overflow > 0 && grid.scroll == 0)
            open(e, 1, 11)
            #expect(grid.scroll == grid.overflow)
            let clip = try #require(e.page.cell.superview)
            #expect(clip.frame.maxX <= e.page.textContainerOrigin.x + grid.room + 1 && e.page.cell.frame.minX >= 0)
        }
    }

    @Test func theHandlesHaveTheMenusAndAWideTableFitsOnPaper() async throws {
        let cells = (1...12).map { "column number \($0)" }.joined(separator: " | ")
        try await withNote("| \(cells) |\n|" + String(repeating: "---|", count: 12) + "\n| \(cells) |\n") { e, _ in
            open(e, 1, 0)
            let menus = e.page.tableHandles.map { $0.menu().items.map(\.title).filter { !$0.isEmpty } }
            #expect(menus[0] == ["Add Row Above", "Add Row Below", "Move Row Up", "Move Row Down", "Delete Row"])
            #expect(menus[1] == ["Add Column Before", "Add Column After", "Move Column Left", "Move Column Right", "Delete Column", "Align Column"])
            #expect(e.page.tableHandles.allSatisfy { $0.superview === e.page && !$0.isHidden && $0.frame.width >= 10 })
            e.flush()
            let paper = NotePrint.view(for: try #require(library.snapshot.note(e.id)), width: 480)
            let row = try #require(paper.textStorage?.attribute(.noteTable, at: 30, effectiveRange: nil) as? NoteTableRow)
            #expect(row.grid.overflow == 0 && row.grid.width <= 480)
        }
    }

    @Test func aJournalsTableIsOnlyRead() async throws {
        try await withNote("") { _, _ in
            let id = try #require(library.addNote("Night", body: Self.simple))
            try arrive(id, Self.simple, kind: "journal")
            let night = NoteEditor(try #require(library.noteSession(id)), in: library)
            #expect(night.isNight)
            night.tables.open(Place(0, 0), at: 6, .end)
            #expect(!night.tables.isOpen && night.tableRange(at: 8) != nil)
        }
    }

    @Test func voiceOverReadsAndOpensCells() async throws {
        try await withNote(Self.simple) { e, _ in
            let group = try #require(e.page.tableElements().first as? NSAccessibilityElement)
            #expect(group.accessibilityLabel() == "Table, 2 rows, 2 columns")
            let cells = try #require(group.accessibilityChildren() as? [NSAccessibilityElement])
            #expect(cells.map { $0.accessibilityLabel() } == ["Heading, Column 1", "Heading, Column 2", "a, Row 2, Column 1", "b, Row 2, Column 2"])
            #expect(cells[3].accessibilityValue() as? String == "d")
            #expect(cells[3].accessibilityPerformPress() && e.tables.place == Place(1, 1))
            #expect(e.page.cell.accessibilityLabel() == "b, Row 2, Column 2")
            // The text is read without the Markdown, and a place in it is where it was.
            let value = try #require(e.page.accessibilityValue())
            #expect(value.utf16.count == e.page.string.utf16.count && value.hasPrefix("above\n") && value.hasSuffix("\nbelow\n") && !value.contains("|"))
            #expect(e.page.accessibilityString(for: NSRange(location: 6, length: 9)) == String(repeating: " ", count: 9))
            #expect(e.page.accessibilityChildren()?.filter { ($0 as AnyObject) === e.page.cell }.isEmpty == true)
        }
    }

    /// Whatever is done in whatever order while others change the table, the page, the note and the open cell agree.
    @Test(arguments: [11, 17, 24, 41]) func anythingAtAllKeepsThePageTheNoteAndTheCellTheSame(_ seed: Int) async throws {
        try await withNote("top\n" + Self.simple + "\n| x |\n|---|\n| y |\nend") { e, window in
            var random = Seeded(state: UInt64(seed))
            let page = e.page
            for step in 0..<400 {
                let s = page.string as NSString, tables = (0..<s.length).compactMap { e.tableRange(at: $0)?.location }
                switch Int.random(in: 0..<17, using: &random) {
                case 0, 1: if let t = tables.randomElement(using: &random) { e.tables.open(Place(.random(in: 0..<4, using: &random), .random(in: 0..<4, using: &random)), at: t, .end) }
                case 2, 3, 4: if e.tables.isOpen { type(["a", "|", "\\", "**b", " "].randomElement(using: &random)!, e) }
                case 5: if e.tables.isOpen { page.cell.insertNewlineIgnoringFieldEditor(nil) }
                case 6: if e.tables.isOpen { page.cell.insertTab(nil) }
                case 7: if e.tables.isOpen { page.cell.insertNewline(nil) }
                case 8: if e.tables.isOpen { page.cell.deleteBackward(nil) }
                case 9, 10: if let c = NoteTableCommand.allCases.filter({ $0 != .deleteTable && $0 != .convertToText || step % 9 == 0 }).randomElement(using: &random) { e.tables.perform(c) }
                case 11: e.undo()
                case 12: e.redo()
                case 13:
                    var lines = e.session.text.components(separatedBy: "\n")
                    let i = Int.random(in: 0..<lines.count, using: &random)
                    if Bool.random(using: &random) { lines.insert(["| n | m |", "words", ""].randomElement(using: &random)!, at: i) } else { lines.remove(at: i) }
                    e.flush()
                    try arrive(e.id, lines.joined(separator: "\n"))
                    e.pull()
                case 14: if !e.tables.isOpen { page.setSelectedRange(NSRange(location: .random(in: 0...s.length, using: &random), length: 0)) } else { page.cell.moveUp(nil) }
                case 15: if e.tables.isOpen || window.firstResponder === page { e.perform(.move(up: Bool.random(using: &random))) }
                default: if e.tables.isOpen { _ = e.tables.paste("1\t2\n3") } else { page.deleteBackward(nil) }
                }
                #expect(page.string == e.session.text, "after step \(step)")
                if let p = e.tables.place {
                    #expect(e.tables.grid?.table.text(p) == MarkdownTable.decoded(MarkdownTable.encoded(page.cell.string)), "after step \(step)")
                    #expect(window.firstResponder === page.cell)
                } else if window.firstResponder === page, page.selectedRange().length == 0 {
                    #expect(e.tableRange(at: page.selectedRange().location) == nil, "the cursor is in the Markdown after step \(step)")
                }
                if step % 40 == 0 { try await settle(20) }
            }
        }
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
