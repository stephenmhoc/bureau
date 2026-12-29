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

    /// `ms` where something is timed or animated.
    private func settle(_ ms: Int? = nil) async throws { if let ms { try await Task.sleep(for: .milliseconds(ms)) } else { try await quiet() } }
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

    @Test func aTableMadeElsewhereIsntMineToUndo() async throws {
        let e = try open("one\n| a | b |\ntwo\n"), remote = "one\n| a | b |\n|---|---|\n| c | d |\ntwo\n"
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 7, length: 0)
        try arrive(e.id, remote)
        try await settle()
        #expect(e.tables.isOpen && !e.steps.canUndo)
        e.undo()
        try await settle()
        #expect(e.view.text == remote && e.session.text == remote)
    }

    @Test func aWordBeingComposedStaysInItsCellWhateverArrivesAbove() async throws {
        let e = try open(Self.simple), above = String(repeating: "a line from elsewhere\n", count: 5)
        enter(e, 1, 0)
        e.view.cell.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        try arrive(e.id, above + Self.simple)
        try await settle()
        e.view.cell.unmarkText()
        try await settle()
        #expect(e.tables.place == Place(1, 0) && e.view.cell.isFirstResponder)
        type("!", e)
        #expect(e.view.text == above + Self.simple.replacingOccurrences(of: "| c ", with: "| cに! ") && e.session.text == e.view.text)
    }

    @Test func tickingABoxWhileComposingInACellTicksThatBox() async throws {
        let text = Self.simple + "- [ ] milk\n", e = try open(text)
        enter(e, 1, 0)
        e.view.cell.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))
        e.toggleCheck(at: (text as NSString).range(of: "- [ ]").location)
        #expect(e.view.text == Self.simple.replacingOccurrences(of: "| c ", with: "| cにほん ") + "- [x] milk\n")
    }

    /// The first line that's drawn as a table's and isn't one, or the other way round.
    private func drawnWrong(_ e: NoteEditor) -> String? {
        let s = e.view.text as NSString
        var at = 0
        while at < s.length {
            let line = s.lineRange(for: NSRange(location: at, length: 0))
            var isDrawn = false
            e.view.textStorage.enumerateAttribute(.noteTable, in: line) { value, _, _ in if value != nil { isDrawn = true } }
            let table = MarkdownTable(s, at: at)
            // One isn't made while the cursor is in its dashes, as when they're being typed.
            if let table, !isDrawn, !e.tables.isOpen, NSLocationInRange(e.view.selectedRange.location, s.lineRange(for: table.line(nil))) { at = NSMaxRange(table.range); continue }
            if (table != nil) != isDrawn { return "\(at): \(s.substring(with: line))" }
            at = NSMaxRange(line)
        }
        return nil
    }

    @Test func onlyTheLinesOfATableAreDrawnAsOne() async throws {
        let e = try open(Self.simple + "and more words after it\n")
        enter(e, 1, 0)
        e.format(.table)
        #expect(drawnWrong(e) == nil && e.tables.place == Place(0, 0))
        // The empty line between the two is for writing on.
        let blank = (e.view.text as NSString).range(of: "\n\n").location + 1
        #expect(e.tableRange(at: blank) == nil)
        e.tables.close()
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: blank, length: 0)
        e.view.insertText("here")
        #expect(e.view.text.contains("| c | d |\nhere\n") && e.session.text == e.view.text)
        // Its rows are only text once a line from elsewhere has cut them off, wherever I'm writing.
        let split = "above\n| a | b |\n|---|---|\nwords\n| c | d |\n| e | f |\nbelow\n"
        for place in [Place(0, 0), Place(2, 0)] {
            let e = try open(split.replacingOccurrences(of: "words\n", with: ""))
            enter(e, place.row, place.column)
            type("x", e)
            e.finishComposing()
            e.session.save()
            try arrive(e.id, e.session.text.replacingOccurrences(of: "|---|---|\n", with: "|---|---|\nwords\n"))
            try await settle(200)
            #expect(drawnWrong(e) == nil)
        }
    }

    private nonisolated static let seeds = ProcessInfo.processInfo.environment["SEEDS"].flatMap(Int.init).map { Array(1...$0) } ?? [3, 11, 24]

    /// Whatever is done in whatever order while others change the note, the page, the note and the open cell agree.
    @Test(arguments: seeds) func anythingAtAllKeepsThePageTheNoteAndTheCellTheSame(_ seed: Int) async throws {
        let e = try open("top\n1. one\n2. two\n- [ ] milk\n- [x] eggs\n" + Self.simple + "[site](https://example.com) and words\n| x |\n|---|\n| y |\nend"), cell = e.view.cell
        e.linker = NoteLinker(e, library) { nil }
        e.view.becomeFirstResponder()
        var random = Seeded(state: UInt64(seed)), did: [Int] = []
        func arriveAnywhere(_ new: [String]) throws {
            var lines = e.session.text.components(separatedBy: "\n")
            let i = Int.random(in: 0..<lines.count, using: &random)
            if Bool.random(using: &random) { lines.insert(new.randomElement(using: &random)!, at: i) } else { lines.remove(at: i) }
            try arrive(e.id, lines.joined(separator: "\n"))
            e.pull()
        }
        for step in 0..<300 {
            let s = e.view.text as NSString, what = Int.random(in: 0..<25, using: &random), before = e.view.text!
            // Only when it's asked for: it goes through the whole page.
            lazy var tables = (0..<s.length).compactMap { e.tableRange(at: $0)?.location }
            did.append(what)
            switch what {
            case 0, 1: if let t = tables.randomElement(using: &random) { e.tables.open(Place(.random(in: 0..<4, using: &random), .random(in: 0..<4, using: &random)), at: t, .end) }
            case 2, 3, 4: if e.tables.isOpen { cell.insertText(["a", "|", "\\", "**b", " ", ">", "\n"].randomElement(using: &random)!) }
            case 5: if e.tables.isOpen { cell.breakLine() }
            case 6: if e.tables.isOpen { e.tables.tab(back: Bool.random(using: &random)) }
            case 7: if e.tables.isOpen { cell.deleteBackward() } else if e.view.isFirstResponder { e.view.deleteBackward() }
            case 8, 9: if let c = NoteTableCommand.allCases.filter({ $0 != .deleteTable && $0 != .convertToText || step % 9 == 0 }).randomElement(using: &random) { e.tables.perform(c) }
            case 10: e.undo()
            case 11: e.redo()
            case 12, 13:
                e.finishComposing()
                e.session.save()
                try arriveAnywhere(["| n | m |", "words", "", "3. three", "```", "- [ ] tea"])
            case 14: if e.tables.isOpen { e.tables.move([.up, .down, .left, .right].randomElement(using: &random)!) } else { e.view.becomeFirstResponder(); e.view.selectedRange = NSRange(location: .random(in: 0...s.length, using: &random), length: 0) }
            case 15: if e.tables.isOpen { _ = e.tables.paste("1\t2\n3") }
            case 16, 17, 18:
                // Composing, with something arriving or being done meanwhile.
                guard e.tables.isOpen || e.view.isFirstResponder else { break }
                let view: UITextView = e.tables.isOpen ? cell : e.view
                view.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))
                switch Int.random(in: 0..<4, using: &random) {
                case 0: try arriveAnywhere(["came", "| p | q |", "- [ ] more"])
                case 1: if let box = boxes(before).randomElement(using: &random) { e.toggleCheck(at: box) }
                case 2: e.undo()
                default: break
                }
                if view.markedTextRange != nil { if Bool.random(using: &random) { view.unmarkText() } else { e.finishComposing() } }
                try await settle(20)
            case 19: if !e.tables.isOpen, e.view.isFirstResponder { e.view.insertText(["x", "\n", "1. ", ">", "|", "`"].randomElement(using: &random)!) }
            case 20: e.format([NoteFormat.wrap("**"), .wrap("*"), .block(.number), .block(.check), .table, .move(up: true), .move(up: false), .indent(1), .tick].randomElement(using: &random)!)
            case 21: if let box = boxes(before).randomElement(using: &random) { e.toggleCheck(at: box) }
            case 22, 23:
                // A link, over the words that are selected or beside the cursor.
                if e.tables.isOpen { cell.selectedRange = NSRange(location: 0, length: Int.random(in: 0...cell.text.utf16.count, using: &random)) }
                e.linker?.edit()
                guard let draft = e.linker?.draft else { break }
                draft.address = "https://example.com/a"
                if Bool.random(using: &random) { try arriveAnywhere(["came"]) }
                e.linker?.finish(removing: draft.link != nil && Bool.random(using: &random))
            default: if !e.tables.isOpen, e.view.isFirstResponder, s.length > 0 { let a = Int.random(in: 0..<s.length, using: &random); e.view.selectedRange = NSRange(location: a, length: .random(in: 0...min(6, s.length - a), using: &random)) }
            }
            let now = "seed \(seed) step \(step) after \(did.suffix(5))\n\(before.debugDescription)\n\(e.view.text.debugDescription)"
            #expect(e.view.markedTextRange == nil && cell.markedTextRange == nil)
            #expect(e.view.text == e.session.text, "\(now)")
            if let wrong = drawnWrong(e) { Issue.record("drawn wrong at \(wrong)\n\(now)"); return }
            if let p = e.tables.place {
                #expect(e.tables.grid?.table.text(p) == MarkdownTable.decoded(MarkdownTable.encoded(cell.text)), "\(now)")
            } else if e.view.isFirstResponder, e.view.selectedRange.length == 0 {
                #expect(e.tableRange(at: e.view.selectedRange.location) == nil, "the cursor is in the Markdown\n\(now)")
            }
            if e.view.text != e.session.text { return }
            if step % 40 == 0 { try await settle(20) }
        }
        e.finishComposing()
        e.session.save()
        #expect(library.snapshot.note(e.id)?.body == e.view.text)
    }

    private func boxes(_ text: String) -> [Int] {
        let s = text as NSString
        return (0..<s.length).filter { $0 == s.lineRange(for: NSRange(location: $0, length: 0)).location && MarkdownEditing.toggleCheck(text, at: $0) != nil }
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
    @Test(arguments: ["1,000 rows of 9", "100 KB"]) func aCellTakesKeysQuickly(_ size: String) async throws {
        let row = "| some words here | and more of them, which wrap when it's narrow | 12 | the end |\n", table = "| a | b | c | d |\n|---|---|---|---|\n"
        // Every cell its own words.
        let many = "|" + String(repeating: " h |", count: 9) + "\n|" + String(repeating: "---|", count: 9) + "\n" + (0..<1000).map { r in "|" + (0..<9).map { " cell \(r) \($0) |" }.joined() + "\n" }.joined()
        let e = try open(size == "300 rows" ? table + String(repeating: row, count: 300) : size.hasPrefix("1,000") ? many : String(repeating: "Some ordinary writing on a line of its own, as notes have.\n", count: 1700) + "```\nlet code\n```\n" + table + String(repeating: row, count: 10))
        enter(e, 5, 1)
        try await settle()
        let clock = ContinuousClock()
        var keys: [Duration] = []
        for _ in 0..<30 { keys.append(clock.measure { e.view.cell.insertText("a"); e.view.layoutIfNeeded() }) }
        keys.sort()
        print("CELL SPEED \(size) median \(keys[15]) worst \(keys[29])")
        #expect(keys[15] < .milliseconds(size.hasPrefix("1,000") ? 150 : 60) && e.view.text.contains(String(repeating: "a", count: 30)))
    }
}
