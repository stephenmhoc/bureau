import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
import UIKit
@testable import Bureau

/// Writing in a table as a grid, on a real text view, while its text stays Markdown.
@Suite(.serialized) @MainActor
struct NoteTableTests {
    typealias Place = MarkdownTable.Place
    static let simple = "above\n| a | b |\n|---|---|\n| c | d |\nbelow\n"
    let library: Library
    let model: ScreenModel
    let window: UIWindow

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = ScreenModel(library: library)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
    }

    private func open(_ body: String, kind: String = "note") throws -> NoteEditor {
        let id = try #require(library.addNote("Trip", body: body))
        try library.store.acknowledge(Dictionary(uniqueKeysWithValues: library.store.pending().map { ($0.id, .applied(seq: 1)) }))
        try arrive(id, body, kind: kind)
        model.openNote(id)
        let editor = try #require(model.note), controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        editor.page.frame = controller.view.bounds
        controller.view.addSubview(editor.page)
        controller.view.layoutIfNeeded()
        return editor
    }

    private func arrive(_ id: UUID, _ body: String, kind: String = "note") throws {
        try library.store.acknowledge(Dictionary(uniqueKeysWithValues: library.store.pending().map { ($0.id, .applied(seq: 1)) }))
        var s = try #require(try library.store.record(RecordRef(.note, id)))
        (s.fields["body"], s.fields["kind"]) = (.string(body), .string(kind))
        s.seq += 1
        try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
        library.reload()
    }

    private func settle(_ ms: Int = 80) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    private func enter(_ e: NoteEditor, _ row: Int, _ column: Int, _ caret: NoteTableEditor.Caret = .end) {
        e.tables.open(Place(row, column), at: (e.view.text as NSString).range(of: "|").location, caret)
    }
    private func type(_ s: String, _ e: NoteEditor) { for c in s { e.view.cell.insertText(String(c)) } }
    private func press(_ input: String, _ flags: UIKeyModifierFlags = [], in e: NoteEditor) throws {
        let c = try #require(e.view.cell.keyCommands?.first { $0.input == input && $0.modifierFlags == flags }, "no command for \(input)")
        _ = e.view.cell.perform(c.action, with: c)
    }

    @Test func typingInACellIsAnEditOfTheNoteAndOneStepToUndo() async throws {
        let e = try open(Self.simple)
        enter(e, 1, 0)
        #expect(e.view.cell.isFirstResponder && e.view.cell.text == "c")
        type("at | x", e)
        #expect(e.view.text == Self.simple.replacingOccurrences(of: "| c ", with: "| cat \\| x ") && e.session.text == e.view.text)
        e.view.undo.undo()
        #expect(e.view.text == Self.simple && e.view.cell.text == "c" && e.tables.place == Place(1, 0))
        e.view.undo.redo()
        #expect(e.view.cell.text == "cat | x" && e.view.cell.isFirstResponder)
        try await settle()
        #expect(e.isInCell && e.isInText && e.page.barShows)
        e.finishComposing()
        e.session.save()
        #expect(library.snapshot.note(e.id)?.body == e.view.text)
    }

    @Test func keysGoThroughTheCellsAndAddRows() async throws {
        let e = try open(Self.simple)
        enter(e, 0, 1)
        try press("\t", in: e)
        #expect(e.tables.place == Place(1, 0))
        try press("\t", .shift, in: e)
        #expect(e.tables.place == Place(0, 1))
        type("\n", e)
        #expect(e.tables.place == Place(1, 1))
        try press("\t", in: e)
        #expect(e.view.text.contains("| c | d |\n|  |  |\nbelow") && e.tables.place == Place(2, 0))
        try press("\r", .alternate, in: e)
        type("x", e)
        #expect(e.view.text.contains("| <br>x |  |"))
        type("\n", e)
        #expect(e.tables.place == Place(3, 0))
        while e.steps.canUndo { e.view.undo.undo() }
        #expect(e.view.text == Self.simple)
    }

    @Test func onlyOneCellIsOpenAndOpeningItMovesNothing() async throws {
        let e = try open("| **a** | b |\n|---|---|\n| c | d |\n\n| x | y |\n|---|---|\n| 3 | 4 |\n")
        enter(e, 0, 0)
        let grid = try #require(e.tables.grid), edges = grid.edges
        // The marks that show in the open cell don't push the columns about.
        #expect(e.view.cell.text == "**a**" && grid.open?.words.string == "**a**")
        e.tables.close()
        #expect(grid.edges == edges)
        enter(e, 0, 0)
        e.tables.open(Place(1, 1), at: (e.view.text! as NSString).range(of: "| x").location, .end)
        #expect(grid.open == nil && e.tables.grid !== grid && e.view.cell.text == "4")
    }

    @Test func arrowsGoInThroughAndOut() async throws {
        let e = try open(Self.simple)
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 5, length: 0)
        e.view.selectedRange = NSRange(location: 6, length: 0)
        #expect(e.tables.place == Place(0, 0) && e.view.cell.isFirstResponder)
        try press(UIKeyCommand.inputDownArrow, in: e)
        #expect(e.tables.place == Place(1, 0))
        try press(UIKeyCommand.inputDownArrow, in: e)
        let below = (e.view.text as NSString).range(of: "below").location
        #expect(!e.tables.isOpen && e.view.isFirstResponder && e.view.selectedRange.location >= below)
        try await settle()
        #expect(e.view.cell.superview == nil && !e.isInCell && e.isInText)
        e.view.selectedRange = NSRange(location: below, length: 0)
        e.view.selectedRange = NSRange(location: below - 1, length: 0)
        #expect(e.tables.place == Place(1, 1))
        try press(UIKeyCommand.inputEscape, in: e)
        #expect(!e.tables.isOpen && e.view.selectedRange.location == below && e.view.text == Self.simple)
    }

    /// The pipes and dashes can't be got at: a table goes whole or not at all.
    @Test func selectingAndDeletingTakesATableWhole() async throws {
        let e = try open(Self.simple), table = NSRange(location: 6, length: 29)
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 3, length: 12)
        #expect(e.view.selectedRange == NSRange(location: 3, length: 32))
        e.view.selectedRange = NSRange(location: 36, length: 0)
        #expect(!e.tables.isOpen)
        e.view.deleteBackward()
        #expect(e.view.selectedRange == table && e.view.text == Self.simple)
        e.view.deleteBackward()
        #expect(e.view.text == "above\n\nbelow\n")
        e.view.undo.undo()
        #expect(e.view.text == Self.simple)
    }

    @Test func aChangeFromElsewhereMovesTheCellBeingWrittenIn() async throws {
        let e = try open(Self.simple)
        enter(e, 1, 1)
        type("!", e)
        e.session.save()
        try arrive(e.id, "top\nabove\n| a | b |\n|---|---|\n| new | row |\n| c | d! |\nbelow\n")
        try await settle()
        #expect(e.tables.place == Place(2, 1) && e.view.cell.isFirstResponder)
        type("?", e)
        #expect(e.view.text == "top\nabove\n| a | b |\n|---|---|\n| new | row |\n| c | d!? |\nbelow\n")
        e.session.save()
        try arrive(e.id, "top\nabove\nbelow\n")
        try await settle()
        #expect(!e.tables.isOpen && e.view.text == "top\nabove\nbelow\n" && e.view.isFirstResponder)
    }

    @Test func aLineThatBecomesATableElsewherePutsTheCursorInItsCell() async throws {
        let e = try open("one\n| a | b |\ntwo\n")
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 7, length: 0)
        #expect(!e.tables.isOpen)
        try arrive(e.id, "one\n| a | b |\n|---|---|\n| c | d |\ntwo\n")
        try await settle()
        #expect(e.tables.place == Place(0, 0) && e.view.cell.isFirstResponder)
    }

    @Test func aWordBeingComposedInACellIsLeftAloneAndKept() async throws {
        let e = try open(Self.simple)
        enter(e, 1, 0)
        e.view.cell.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        #expect(e.view.text == Self.simple)
        try arrive(e.id, "zero\n" + Self.simple)
        try await settle()
        #expect(e.view.cell.markedTextRange != nil && e.view.text == Self.simple)
        e.view.cell.unmarkText()
        try await settle()
        #expect(e.view.text == "zero\n" + Self.simple.replacingOccurrences(of: "| c ", with: "| cに ") && e.tables.place == Place(1, 0))
        e.view.cell.setMarkedText("日", selectedRange: NSRange(location: 1, length: 0))
        library.saveNotes()
        #expect(library.snapshot.note(e.id)?.body.contains("| cに日 |") == true)
    }

    @Test func insertingATableStartsInItsFirstCell() async throws {
        let e = try open("words\nmore")
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 2, length: 0)
        e.format(.table)
        #expect(e.view.text == "words\n\n|  |  |\n| --- | --- |\n|  |  |\n\nmore")
        #expect(e.tables.place == Place(0, 0) && e.view.cell.isFirstResponder)
        type("Day", e)
        e.format(.wrap("**"))
        #expect(e.view.text.contains("| **Day** |"))
        for _ in 0..<3 { e.view.undo.undo() }
        #expect(e.view.text == "words\nmore" && e.view.isFirstResponder)
    }

    @Test func pastingRowsFillsCells() async throws {
        let e = try open(Self.simple)
        enter(e, 1, 1)
        e.view.cell.put("1\t2\n3\t4")
        #expect(e.view.text.contains("| a | b |  |\n|---|---|---|\n| c | 1 | 2 |\n|  | 3 | 4 |\nbelow") && e.tables.place == Place(2, 2))
        e.view.undo.undo()
        #expect(e.view.text == Self.simple)
        enter(e, 1, 1)
        e.view.cell.put("one line\n")
        #expect(e.view.text.contains("| done line |"))
    }

    @Test func formattedTextIsPastedInCells() async throws {
        let e = try open(Self.simple), board = UIPasteboard.general
        defer { board.items = [] }
        enter(e, 1, 0)
        board.setItems([["public.html": Data("<table><tr><td>1</td><td>2</td></tr><tr><td>3</td><td><i>4 | 5</i></td></tr></table>".utf8), "public.utf8-plain-text": "x"]])
        e.view.cell.paste(nil)
        #expect(e.view.text.contains("| 1 | 2 |\n| 3 | *4 \\| 5* |\nbelow") && e.steps.undos.last?.name == "Paste")
        type("!", e)
        e.view.undo.undo()
        e.view.undo.undo()
        #expect(e.view.text == Self.simple)
        enter(e, 1, 0)
        board.setItems([["public.html": Data("<b>bold</b>".utf8), "public.utf8-plain-text": "bold"]])
        e.view.cell.paste(nil)
        #expect(e.view.text.contains("| c**bold** |"))
        e.view.cell.selectedRange = NSRange(location: 0, length: 9)
        e.view.cell.cut(nil)
        #expect(e.view.text.contains("|  | d |") && board.string == "c**bold**")
    }

    @Test func movingUpAndDownMovesTheRow() async throws {
        let e = try open(Self.simple)
        enter(e, 1, 1)
        e.format(.move(up: true))
        #expect(e.view.text.hasPrefix("above\n| c | d |\n|---|---|\n| a | b |") && e.tables.place == Place(0, 1))
        e.format(.tick)
        e.view.undo.undo()
        #expect(e.view.text == Self.simple)
    }

    @Test func changesAllAroundATableLeaveItsCellTheKeyboard() async throws {
        let e = try open(Self.simple)
        enter(e, 1, 1)
        e.view.layoutIfNeeded()
        type(" ", e)
        e.session.save()
        try arrive(e.id, "ABOVE\n| a | n | b |\n|---|---|---|\n| c | m | d |\nBELOW\n")
        try await settle(200)
        #expect(e.tables.place == Place(1, 2) && e.view.cell.isFirstResponder)
        type("x", e)
        #expect(e.view.text.contains("| c | m | d x |"))
    }

    /// What's being composed in one cell goes in before another opens, and deleting it lets in what was waiting.
    @Test func composingInOneTableThenTappingAnother() async throws {
        let more = "\n| x | y |\n|---|---|\n| z | w |\n", e = try open(Self.simple + more)
        enter(e, 0, 0)
        e.view.cell.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0))
        e.tables.open(Place(1, 1), at: (e.view.text! as NSString).range(of: "| x").location, .end)
        type("!", e)
        let now = Self.simple.replacingOccurrences(of: "| a ", with: "| aにほんご ") + more.replacingOccurrences(of: "w", with: "w!")
        #expect(e.view.text == now)
        e.session.save()
        e.view.cell.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        try arrive(e.id, "top\n" + now)
        try await settle()
        #expect(e.view.text == now)
        e.view.cell.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        try await settle()
        #expect(e.view.text == "top\n" + now && e.tables.place == Place(1, 1))
    }

    @Test func leavingDashesTypedByHandGoesIntoTheGrid() async throws {
        let e = try open("")
        e.view.becomeFirstResponder()
        for c in "| a | b |\n|---|---|" { e.view.insertText(String(c)) }
        e.view.selectedRange = NSRange(location: 3, length: 0)
        #expect(e.tables.isOpen && e.tables.place?.row == 0)
    }

    @Test func aSelectedTableIsLeftOnEitherSide() async throws {
        let e = try open(Self.simple), table = NSRange(location: 6, length: 29)
        e.view.becomeFirstResponder()
        e.view.selectedRange = table
        e.view.selectedRange = NSRange(location: 35, length: 0)
        #expect(!e.tables.isOpen && e.view.selectedRange.location == 36)
        e.view.selectedRange = table
        e.view.selectedRange = NSRange(location: 6, length: 0)
        #expect(!e.tables.isOpen && e.view.selectedRange.location == 5)
    }

    @Test func aTableTypedAsMarkdownBecomesAGrid() async throws {
        let e = try open("")
        e.view.becomeFirstResponder()
        for c in "| a | b |\n|---|---|" { e.view.insertText(String(c)) }
        #expect(e.view.text == "| a | b |\n|---|---|" && !e.tables.isOpen)
        e.view.insertText("\n")
        #expect(e.view.text == "| a | b |\n|---|---|\n|  |  |" && e.tables.place == Place(1, 0))
    }

    /// The grid is where the text leaves room for it, whatever the page's width, and a wide one scrolls to its cell.
    @Test func aWideTableScrollsAndTapsFindTheirCells() async throws {
        let cells = (1...8).map { "column number \($0)" }.joined(separator: " | ")
        let e = try open("one\n\n| \(cells) |\n|" + String(repeating: "---|", count: 8) + "\n| \(cells) |\n\nafter")
        e.view.layoutIfNeeded()
        let table = try #require(e.view.subviews.compactMap { $0 as? NoteTableView }.first), grid = table.grid
        #expect(grid.overflow > 0 && table.scroller.isScrollEnabled && table.frame.width <= e.view.room)
        let after = try #require(e.view.position(from: e.view.beginningOfDocument, offset: e.view.text.utf16.count - 2))
        #expect(e.view.caretRect(for: after).minY > table.frame.maxY && e.view.caretRect(for: after).minY < table.frame.maxY + 60)
        table.tap(at: CGPoint(x: 30, y: grid.tops[1] + 12))
        #expect(e.tables.place == Place(1, 0))
        enter(e, 1, 7)
        #expect(abs(table.scroller.contentOffset.x - grid.overflow) < 1 && abs(grid.scroll - grid.overflow) < 1)
        #expect(e.view.cell.superview === table.scroller && e.view.cell.frame == grid.frame(Place(1, 7)))
        #expect(e.view.tableHandles.allSatisfy { $0.superview === e.view && $0.frame.size == CGSize(width: 44, height: 44) })
        e.page.frame.size.width = 2000
        e.page.layoutIfNeeded()
        e.view.layoutIfNeeded()
        #expect(grid.room > 600 && e.view.cell.frame == grid.frame(Place(1, 7)))
    }

    @Test func aJournalsTableIsOnlyRead() async throws {
        let e = try open("| a | [b](https://example.com) |\n|---|---|\n| c | d |\n", kind: "journal")
        #expect(e.isReadOnly)
        e.view.layoutIfNeeded()
        let table = try #require(e.view.subviews.compactMap { $0 as? NoteTableView }.first)
        var opened: String?
        e.openLink = { opened = $0 }
        table.tap(at: CGPoint(x: 20, y: table.grid.tops[1] + 10))
        #expect(!e.tables.isOpen && opened == nil)
        table.tap(at: CGPoint(x: table.grid.edges[1] + table.grid.padding.width + 3, y: table.grid.tops[0] + 12))
        #expect(opened == "https://example.com")
    }

    @Test func voiceOverReadsAndOpensCells() async throws {
        let e = try open(Self.simple)
        e.view.layoutIfNeeded()
        #expect(e.view.accessibilityValue == "above\nTable, 2 rows, 2 columns\nbelow\n")
        let cells = e.view.tableElements.compactMap { $0 as? UIAccessibilityElement }
        #expect(cells.map(\.accessibilityLabel) == ["Heading, Column 1", "Heading, Column 2", "a, Row 2, Column 1", "b, Row 2, Column 2"])
        #expect(cells.map(\.accessibilityValue) == ["a", "b", "c", "d"] && cells[0].accessibilityTraits == .header)
        #expect(cells[3].accessibilityActivate() && e.tables.place == Place(1, 1))
        #expect(e.view.cell.accessibilityLabel == "b, Row 2, Column 2")
    }

    /// A key takes about as long in a cell as in the text. The limit only catches it becoming slow to type in.
    @Test(arguments: ["300 rows", "100 KB"]) func aCellTakesKeysQuickly(_ size: String) async throws {
        let row = "| some words here | and more of them, which wrap when it's narrow | 12 | the end |\n", table = "| a | b | c | d |\n|---|---|---|---|\n"
        let e = try open(size == "300 rows" ? table + String(repeating: row, count: 300) : String(repeating: "Some ordinary writing on a line of its own, as notes have.\n", count: 1700) + "```\nlet code\n```\n" + table + String(repeating: row, count: 10))
        enter(e, 5, 1)
        try await settle(300)
        let clock = ContinuousClock()
        var keys: [Duration] = []
        for _ in 0..<30 { keys.append(clock.measure { e.view.cell.insertText("a"); e.view.layoutIfNeeded() }) }
        keys.sort()
        print("CELL SPEED \(size) median \(keys[15]) worst \(keys[29])")
        #expect(keys[15] < .milliseconds(60) && e.view.text.contains(String(repeating: "a", count: 30)))
    }
}
