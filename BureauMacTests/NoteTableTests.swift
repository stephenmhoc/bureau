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
        try await quiet()
        let model = try #require(app.windows.allObjects.first), id = try #require(library.addNote("Trip", body: body))
        model.revealNote(id)
        let editor = try #require(model.noteEditor)
        try await quiet()
        window.makeFirstResponder(editor.page)
        try await test(editor, window)
    }

    /// `ms` where something is timed or animated.
    private func settle(_ ms: Int? = nil) async throws { if let ms { try await Task.sleep(for: .milliseconds(ms)) } else { try await quiet() } }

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
        // The Mac's is the person's.
        let board = NSPasteboard.withUniqueName(), was = e.linking.pasteboard
        defer { e.linking.pasteboard = was; board.releaseGlobally() }
        e.linking.pasteboard = board
        board.setString(s, forType: .string)
        if let html { board.setString(html, forType: .html) }
        if e.tables.isOpen { e.page.cell.paste(nil) } else { e.page.paste(nil) }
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

    /// Bureau's own addresses, one of which can hold a key, are only for Bureau.
    @Test func whatsCopiedHasNoAddressOfBureausForOtherApps() async throws {
        let plan = UUID.v7(), file = "[Costs.pdf](bureau://attachment/\(UUID.v7().uuidString.lowercased()))"
        let text = "**See [Plan](\(RecordLink.url(plan)))** and bureau://connect?token=abc\n- [ ] \(file) `bureau://connect?token=abc`"
        try await withNote(text) { e, _ in
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            e.linking.pasteboard = board
            /// Everything that's there for any app, whatever it's called.
            @MainActor func copy(_ view: NSTextView) -> [String] {
                board.clearContents()
                #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
                return (board.types ?? []).filter { !$0.rawValue.hasPrefix("com.merimerimeri.") }.compactMap { board.string(forType: $0) }
            }
            e.page.selectAll(nil)
            let all = copy(e.page)
            #expect(!all.isEmpty && !all.contains { $0.lowercased().contains("bureau:") || $0.contains("abc") }, "\(all)")
            #expect(board.string(forType: .string)?.hasPrefix("**See Plan** and") == true && board.string(forType: .string)?.contains("- [ ] Costs.pdf") == true)
            for paste in [e.page.paste, e.page.pasteAsPlainText] {
                e.page.selectAll(nil)
                e.page.deleteBackward(nil)
                paste(nil)
                #expect(e.text == text)
            }
            // A title, too.
            e.page.title.string = "Key bureau://connect?token=abc"
            e.page.title.selectAll(nil)
            #expect(!copy(e.page.title).contains { $0.contains("abc") } && board.string(forType: .string)?.hasPrefix("Key") == true && board.copied?.raw == e.page.title.string)
            // Only an address is nothing at all elsewhere, and is there to drop here.
            board.setMarkdown(RecordLink.url(plan))
            #expect(board.availableType(from: [.string]) == nil && board.availableType(from: e.page.acceptableDragTypes) != nil && board.words == RecordLink.url(plan))
            #expect(board.availableType(from: e.page.readablePasteboardTypes) != nil)
            e.page.selectAll(nil)
            _ = copy(e.page)
            // Dropped in a note, which reads plain text.
            e.page.selectAll(nil)
            #expect(e.page.readSelection(from: board, type: .string) && e.page.string == text)
        }
        // Words with a file among them stay in the cell they're pasted in, and come out of it whole.
        try await withNote("| a | b |\n|---|---|\n|  |  |\n") { e, _ in
            open(e, 1, 0)
            paste("see \(file)", e)
            #expect(e.page.string == "| a | b |\n|---|---|\n| see \(file) |  |\n")
        }
        // Notes copied in the list.
        let model = WindowModel(library: library), id = try #require(library.addNote("Trip", body: text)), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        model.revealNote(id)
        model.copyNotes(to: board)
        #expect(board.string(forType: .string)?.hasPrefix("Trip\n\n**See Plan** and") == true && board.string(forType: .string)?.contains("bureau:") == false && board.string(forType: .html)?.contains("bureau:") == false)
        #expect(board.copied?.raw == "# Trip\n\n" + text)
    }

    @Test func aTableMadeElsewhereIsntMineToUndo() async throws {
        let remote = "one\n| a | b |\n|---|---|\n| c | d |\ntwo\n"
        try await withNote("one\n| a | b |\ntwo\n") { e, _ in
            e.page.setSelectedRange(NSRange(location: 7, length: 0))
            try arrive(e.id, remote)
            try await settle()
            #expect(e.tables.isOpen && !e.history.canUndo)
            e.undo()
            try await settle()
            #expect(e.page.string == remote && e.session.text == remote)
        }
    }

    private func compose(_ s: String, _ view: NSTextView) {
        view.setMarkedText(s, selectedRange: NSRange(location: s.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @Test func aWordBeingComposedStaysInItsCellWhateverArrivesAbove() async throws {
        let above = String(repeating: "a line from elsewhere\n", count: 5)
        try await withNote(Self.simple) { e, window in
            open(e, 1, 0)
            compose("に", e.page.cell)
            try arrive(e.id, above + Self.simple)
            try await settle()
            #expect(e.page.cell.hasMarkedText())
            e.page.cell.unmarkText()
            e.page.cell.didChangeText()
            try await settle()
            #expect(e.tables.place == Place(1, 0) && window.firstResponder === e.page.cell)
            type("!", e)
            #expect(e.page.string == above + Self.simple.replacingOccurrences(of: "| c ", with: "| cに! ") && e.session.text == e.page.string)
        }
    }

    @Test func tickingABoxWhileComposingInACellTicksThatBox() async throws {
        let text = Self.simple + "- [ ] milk\n"
        try await withNote(text) { e, _ in
            open(e, 1, 0)
            compose("にほん", e.page.cell)
            e.tick(at: (text as NSString).range(of: "- [ ]").location)
            #expect(e.page.string == Self.simple.replacingOccurrences(of: "| c ", with: "| cにほん ") + "- [x] milk\n")
        }
    }

    /// The first line that's drawn as a table's and isn't one, or the other way round.
    /// One typed by hand becomes a table when its dashes are left, also by deleting a selection somewhere else.
    @Test func leavingTheDashesByDeletingASelectionMakesTheTable() async throws {
        try await withNote("a line of words\nmore words\nand\nmore\n| a |\n| b |\n\nand a good many more words after it\n") { e, _ in
            let at = (e.page.string as NSString).range(of: "| a |").location
            e.page.setSelectedRange(NSRange(location: at + 5, length: 0))
            for c in "\n|---|" { e.page.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
            #expect(e.page.string.contains("| a |\n|---|\n| b |\n") && e.tableRange(at: at) == nil, "not while they're typed")
            e.page.setSelectedRange(NSRange(location: 0, length: 23))
            e.page.deleteBackward(nil)
            #expect(e.page.string.hasPrefix("rds\nand\n") && drawnWrong(e) == nil && e.tableRange(at: at - 23) != nil)
        }
    }

    private func drawnWrong(_ e: NoteEditor) -> String? {
        let s = e.page.string as NSString
        var at = 0
        while at < s.length {
            let line = s.lineRange(for: NSRange(location: at, length: 0))
            var isDrawn = false
            e.page.textStorage?.enumerateAttribute(.noteTable, in: line) { value, _, _ in if value != nil { isDrawn = true } }
            let table = MarkdownTable(s, at: at)
            // One isn't made while the cursor is in its dashes, as when they're being typed, nor until a selection across lines is over.
            let selection = e.page.selectedRange()
            if let table, !isDrawn, !e.tables.isOpen, NSLocationInRange(selection.location, s.lineRange(for: table.line(nil))) || s.substring(with: selection).contains(where: \.isNewline) { at = NSMaxRange(table.range); continue }
            if (table != nil) != isDrawn { return "\(at): \(s.substring(with: line))" }
            at = NSMaxRange(line)
        }
        return nil
    }

    @Test func onlyTheLinesOfATableAreDrawnAsOne() async throws {
        try await withNote(Self.simple + "and more words after it\n") { e, _ in
            open(e, 1, 0)
            e.perform(.table)
            #expect(drawnWrong(e) == nil && e.tables.place == Place(0, 0))
            // The first has kept its own grid.
            #expect(NoteTables.table(at: 8, in: e.page.textStorage!)?.grid.table.text(1, 1) == "d")
            let blank = (e.page.string as NSString).range(of: "\n\n").location + 1
            #expect(e.tableRange(at: blank) == nil)
        }
        // Between two that are alike, too.
        try await withNote("| a |\n|---|\n| b |\n\n| c |\n|---|\n| d |\n") { e, _ in
            open(e, 1, 0)
            e.perform(.table)
            #expect(drawnWrong(e) == nil && e.tables.place == Place(0, 0))
        }
        let whole = "above\n| a | b |\n|---|---|\n| c | d |\n| e | f |\nbelow\n"
        for place in [Place(0, 0), Place(2, 0)] {
            try await withNote(whole) { e, _ in
                open(e, place.row, place.column)
                type("x", e)
                e.flush()
                try arrive(e.id, e.session.text.replacingOccurrences(of: "|---|---|\n", with: "|---|---|\nwords\n"))
                try await settle(200)
                #expect(drawnWrong(e) == nil)
            }
        }
    }

    /// A key takes about as long in a cell as in the text. The limit only catches it becoming slow to type in.
    @Test(arguments: ["1,000 rows of 9", "100 KB"]) func aCellTakesKeysQuickly(_ size: String) async throws {
        // Every cell its own words.
        let many = "|" + String(repeating: " h |", count: 9) + "\n|" + String(repeating: "---|", count: 9) + "\n" + (0..<1000).map { r in "|" + (0..<9).map { " cell \(r) \($0) |" }.joined() + "\n" }.joined()
        try await withNote(size.hasPrefix("1,000") ? many : String(repeating: "Some ordinary writing on a line of its own, as notes have.\n", count: 1700) + "\n| a |\n|---|\n| b |\n") { e, window in
            open(e, 1, 0)
            try await settle()
            var keys: [Duration] = []
            for _ in 0..<30 { keys.append(ContinuousClock().measure { type("a", e); window.displayIfNeeded() }) }
            keys.sort()
            print("CELL SPEED \(size) median \(keys[15]) worst \(keys[29])")
            #expect(keys[15] < .milliseconds(size.hasPrefix("1,000") ? 150 : 60) && e.page.cell.string.hasSuffix(String(repeating: "a", count: 30)))
        }
    }

    private nonisolated static let seeds = ProcessInfo.processInfo.environment["SEEDS"].flatMap(Int.init).map { Array(1...$0) } ?? [3, 11, 24]

    /// Whatever is done in whatever order while others change the note, the page, the note and the open cell agree.
    @Test(arguments: seeds) func anythingAtAllKeepsThePageTheNoteAndTheCellTheSame(_ seed: Int) async throws {
        try await withNote("top\n1. one\n2. two\n- [ ] milk\n- [x] eggs\n" + Self.simple + "[site](https://example.com) and words\n| x |\n|---|\n| y |\nend") { e, window in
            var random = Seeded(state: UInt64(seed)), did: [Int] = []
            let page = e.page, cell = page.cell
            // The Mac's is the person's.
            e.linking.pasteboard = .withUniqueName()
            defer { e.linking.pasteboard.releaseGlobally() }
            @MainActor func arriveAnywhere(_ new: [String]) throws {
                var lines = e.session.text.components(separatedBy: "\n")
                let i = Int.random(in: 0..<lines.count, using: &random)
                if Bool.random(using: &random) { lines.insert(new.randomElement(using: &random)!, at: i) } else { lines.remove(at: i) }
                try arrive(e.id, lines.joined(separator: "\n"))
                e.pull()
            }
            @MainActor func boxes() -> [Int] {
                let s = page.string as NSString
                return (0..<s.length).filter { $0 == s.lineRange(for: NSRange(location: $0, length: 0)).location && MarkdownEditing.toggleCheck(page.string, at: $0) != nil }
            }
            for step in 0..<350 {
                let before = page.string, s = before as NSString, what = Int.random(in: 0..<25, using: &random)
                // Only when it's asked for: it goes through the whole page.
                lazy var tables = (0..<s.length).compactMap { e.tableRange(at: $0)?.location }
                let isWriting = window.firstResponder === page
                did.append(what)
                switch what {
                case 0, 1: if let t = tables.randomElement(using: &random) { e.tables.open(Place(.random(in: 0..<4, using: &random), .random(in: 0..<4, using: &random)), at: t, .end) }
                case 2, 3, 4: if e.tables.isOpen { type(["a", "|", "\\", "**b", " ", ">"].randomElement(using: &random)!, e) }
                case 5: if e.tables.isOpen { cell.insertNewlineIgnoringFieldEditor(nil) }
                case 6: if e.tables.isOpen { if Bool.random(using: &random) { cell.insertTab(nil) } else { cell.insertNewline(nil) } }
                case 7: if e.tables.isOpen { cell.deleteBackward(nil) } else if isWriting { page.deleteBackward(nil) }
                case 8, 9: if let c = NoteTableCommand.allCases.filter({ $0 != .deleteTable && $0 != .convertToText || step % 9 == 0 }).randomElement(using: &random) { e.tables.perform(c) }
                case 10: e.undo()
                case 11: e.redo()
                case 12, 13:
                    e.flush()
                    try arriveAnywhere(["| n | m |", "words", "", "3. three", "```", "- [ ] tea"])
                case 14: if e.tables.isOpen { cell.moveUp(nil) } else { page.setSelectedRange(NSRange(location: .random(in: 0...s.length, using: &random), length: 0)) }
                case 15: if e.tables.isOpen { _ = e.tables.paste("1\t2\n3") }
                case 16, 17, 18:
                    // Composing, with something arriving or being done meanwhile.
                    guard e.tables.isOpen || isWriting else { break }
                    let view: NSTextView = e.tables.isOpen ? cell : page
                    compose("にほん", view)
                    switch Int.random(in: 0..<4, using: &random) {
                    case 0: try arriveAnywhere(["came", "| p | q |", "- [ ] more"])
                    case 1: if let box = boxes().randomElement(using: &random) { e.tick(at: box) }
                    case 2: e.undo()
                    default: break
                    }
                    if view.hasMarkedText(), Bool.random(using: &random) { view.unmarkText(); view.didChangeText() } else { e.finishComposing() }
                    try await settle(20)
                case 19: if isWriting { page.insertText(["x", "\n", "1. ", ">", "|", "`"].randomElement(using: &random)!, replacementRange: NSRange(location: NSNotFound, length: 0)) }
                case 20: if e.tables.isOpen || isWriting { e.perform([.bold, .italic, .block(.number), .block(.check), .table, .move(up: true), .move(up: false), .indent, .tick].randomElement(using: &random)!) }
                case 21: if let box = boxes().randomElement(using: &random) { e.tick(at: box) }
                case 22, 23:
                    // A link, over the words that are selected or beside the cursor.
                    if e.tables.isOpen { cell.setSelectedRange(NSRange(location: 0, length: Int.random(in: 0...cell.string.utf16.count, using: &random))) } else if !isWriting { break }
                    e.linking.edit()
                    guard let draft = e.linking.draft?.0 else { break }
                    draft.address = "https://example.com/a"
                    if Bool.random(using: &random) { try arriveAnywhere(["came"]) }
                    e.linking.finish(removing: draft.link != nil && Bool.random(using: &random))
                default: if isWriting, s.length > 0 { let a = Int.random(in: 0..<s.length, using: &random); page.setSelectedRange(NSRange(location: a, length: .random(in: 0...min(6, s.length - a), using: &random))) }
                }
                let now = "seed \(seed) step \(step) after \(did.suffix(5))\n\(before.debugDescription)\n\(page.string.debugDescription)"
                #expect(!page.hasMarkedText() && !cell.hasMarkedText())
                #expect(page.string == e.session.text, "\(now)")
                if let wrong = drawnWrong(e) { Issue.record("drawn wrong at \(wrong), selected \(page.selectedRange())\n\(now)"); return }
                if let p = e.tables.place {
                    #expect(e.tables.grid?.table.text(p) == MarkdownTable.decoded(MarkdownTable.encoded(cell.string)), "\(now)")
                } else if window.firstResponder === page, page.selectedRange().length == 0 {
                    #expect(e.tableRange(at: page.selectedRange().location) == nil, "the cursor is in the Markdown\n\(now)")
                }
                if page.string != e.session.text { return }
                if step % 40 == 0 { try await settle(20) }
            }
            e.flush()
            #expect(library.snapshot.note(e.id)?.body == page.string)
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
