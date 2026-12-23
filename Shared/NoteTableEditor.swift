import BureauKit
import SwiftUI

/// The text view over the cell being written in, as a Mac table's field editor is: a real one, so spelling, dictation, input
/// methods and selecting work in it as anywhere.
@MainActor
protocol NoteCellField: AnyObject {
    var words: String { get }
    var wordsSelection: NSRange { get set }
    var isComposing: Bool { get }
    var styledWords: NSAttributedString { get }
    /// Keeps a word being composed as it stands.
    func finishComposing()
    /// Shows a cell's words, in place of what it had.
    func show(_ words: NSAttributedString, label: String)
    /// Sets the words' type again, which changes none of them.
    func restyle(_ style: (NSMutableAttributedString) -> Void)
}

/// The note's editor, which owns the text.
@MainActor
protocol NoteTableHost: AnyObject {
    var tableText: NSTextStorage { get }
    var cellField: any NoteCellField { get }
    var canEditTables: Bool { get }
    /// Makes an edit as a step in Undo, or as part of a run of typing, after which the cursor counts as being at a place in the text.
    /// The editor calls `moved` and `follow` for any other change, but not for this one.
    func applyFromTable(_ edit: TextEdit, name: String, selecting: Int)
    /// Where in the text the cursor is, while it's really in a cell. Moving it ends a run of typing.
    func tableCursorMoved(to location: Int, byTyping: Bool)
    /// Sets the table a place is in again, whose text hasn't changed.
    func restyleTable(at location: Int)
    /// Puts the field over its cell, and in sight if asked.
    func placeCell(revealing: Bool)
    /// Gives the field the keyboard, or takes it off the page.
    func focusCell()
    func removeCell()
    /// Gives the text the keyboard, with a selection outside any table.
    func leaveTable(selecting: NSRange)
    /// The selection in the text, moved along with whatever has been merged since it was set.
    var textSelection: NSRange { get }
    /// The place on the line above or below a table that's nearest a cell's cursor, `x` across the page.
    func location(besideTable range: NSRange, above: Bool, x: CGFloat) -> Int
    /// Up from a table that nothing comes before.
    func leaveTableAtTop()
}

/// What can be done to the table the cursor is in.
enum NoteTableCommand: Hashable, CaseIterable {
    case addRowAbove, addRowBelow, moveRowUp, moveRowDown, deleteRow
    case addColumnBefore, addColumnAfter, moveColumnLeft, moveColumnRight, deleteColumn
    case alignAutomatic, alignLeft, alignCenter, alignRight
    case convertToText, deleteTable

    var title: String {
        switch self {
        case .addRowAbove: "Add Row Above"
        case .addRowBelow: "Add Row Below"
        case .moveRowUp: "Move Row Up"
        case .moveRowDown: "Move Row Down"
        case .deleteRow: "Delete Row"
        case .addColumnBefore: "Add Column Before"
        case .addColumnAfter: "Add Column After"
        case .moveColumnLeft: "Move Column Left"
        case .moveColumnRight: "Move Column Right"
        case .deleteColumn: "Delete Column"
        case .alignAutomatic: "Default"
        case .alignLeft: "Left"
        case .alignCenter: "Center"
        case .alignRight: "Right"
        case .convertToText: "Convert to Text"
        case .deleteTable: "Delete Table"
        }
    }

    /// Its step's name in Undo.
    var name: String { alignment == nil ? title : "Align Column" }

    var symbol: String {
        switch self {
        case .addRowAbove: "arrow.up.to.line"
        case .addRowBelow: "arrow.down.to.line"
        case .moveRowUp: "arrow.up"
        case .moveRowDown: "arrow.down"
        case .addColumnBefore: "arrow.left.to.line"
        case .addColumnAfter: "arrow.right.to.line"
        case .moveColumnLeft: "arrow.left"
        case .moveColumnRight: "arrow.right"
        case .deleteRow, .deleteColumn, .deleteTable: "trash"
        case .alignAutomatic: "text.justify.leading"
        case .alignLeft: "text.alignleft"
        case .alignCenter: "text.aligncenter"
        case .alignRight: "text.alignright"
        case .convertToText: "text.justify"
        }
    }

    var isDestructive: Bool { [.deleteRow, .deleteColumn, .deleteTable].contains(self) }

    var alignment: MarkdownTable.Alignment? {
        switch self { case .alignAutomatic: .automatic; case .alignLeft: .left; case .alignCenter: .center; case .alignRight: .right; default: nil }
    }

    /// In the order the menus have them, a line between each.
    static let row: [[Self]] = [[.addRowAbove, .addRowBelow], [.moveRowUp, .moveRowDown], [.deleteRow]]
    static let column: [[Self]] = [[.addColumnBefore, .addColumnAfter], [.moveColumnLeft, .moveColumnRight], [.deleteColumn]]
    static let align: [Self] = [.alignAutomatic, .alignLeft, .alignCenter, .alignRight]
    static let table: [[Self]] = [[.convertToText], [.deleteTable]]
}

/// Writing in a note's tables, the same on every device. The note's text is always what's true: each keystroke in a cell goes
/// into it at once, as an edit like any other, and whatever changes it otherwise is taken back into the cell.
@MainActor
final class NoteTableEditor {
    typealias Place = MarkdownTable.Place

    enum Caret {
        case start, end, all, at(NSRange)
        /// On the first or last line, `x` points into the cell's words.
        case across(CGFloat, onLastLine: Bool)
        case point(CGPoint)
    }

    private unowned let host: any NoteTableHost
    /// The cell being written in.
    private(set) var place: Place?
    /// The table as it was last seen here, to find the cell again after a change.
    private var seen: MarkdownTable?
    /// Where the cell is in the text, moved along with every change.
    private var mark = 0
    /// The field's words as they were last heard of.
    private var heard = ""
    private var isBusy = false
    /// The place in the text that's about to be opened, moved along while the last cell's words go in.
    private var target: Int?

    init(_ host: any NoteTableHost) { self.host = host }

    var isOpen: Bool { place != nil }
    var isComposing: Bool { isOpen && host.cellField.isComposing }
    /// The grid the open cell was last in.
    private var shown: NoteGrid? { isOpen ? NoteTables.table(at: mark, in: host.tableText)?.grid : nil }
    /// The same, but nil in the middle of a change that took the cell away, until `follow`.
    var grid: NoteGrid? {
        guard let place, let grid = shown, grid.has(place) else { return nil }
        return grid
    }
    /// The table being written in, where it is now.
    var range: NSRange? { isOpen ? NoteTables.table(at: mark, in: host.tableText)?.range : nil }

    private func table(at location: Int) -> MarkdownTable? {
        guard let (range, grid) = NoteTables.table(at: location, in: host.tableText) else { return nil }
        var t = grid.table
        t.start = range.location
        return t
    }

    /// Where the open cell's words are in the text.
    var location: Int { mark }

    /// The field's selection, as a range of the text.
    var selection: NSRange? {
        guard let place, let t = table(at: mark), t.has(place) else { return nil }
        return textRange(host.cellField.wordsSelection, in: t, place)
    }

    /// Some of the field's words, as a range of the text.
    func textRange(_ words: NSRange) -> NSRange? { place.flatMap { p in table(at: mark).map { textRange(words, in: $0, p) } } }

    private func textRange(_ words: NSRange, in t: MarkdownTable, _ p: Place) -> NSRange {
        let from = t.location(p, offset: words.location)
        return NSRange(location: from, length: words.length == 0 ? 0 : t.location(p, offset: NSMaxRange(words)) - from)
    }

    /// How far into the field's words a place in the text is, when it's in that cell.
    func offset(of location: Int) -> Int? {
        guard let place, let t = table(at: mark), t.has(place), NSLocationInRange(location, t.range), t.cell(at: location).place == place else { return nil }
        return t.cell(at: location).offset
    }

    // MARK: Opening and closing

    /// Starts writing in a cell of the table at a place in the text.
    func open(_ p: Place, at location: Int, _ caret: Caret) {
        guard host.canEditTables, let old = table(at: location) else { return }
        // What was being composed goes in first, and can move this table.
        target = old.start
        if isOpen, p != place || old.start != seen?.start { settle() }
        let location = target ?? old.start
        target = nil
        guard let t = table(at: location), let grid = NoteTables.table(at: location, in: host.tableText)?.grid else { return }
        let p = Place(min(max(0, p.row), t.rowCount - 1), min(max(0, p.column), t.columns - 1))
        if let old = shown, old !== grid {
            old.open = nil
            host.restyleTable(at: mark)
        }
        let isNew = p != place || t.start != seen?.start || grid.open == nil
        (place, seen, mark) = (p, t, t.location(p, offset: 0))
        let field = host.cellField, text = t.text(p), length = text.utf16.count
        let selection: NSRange = switch caret {
        case .start: NSRange(location: 0, length: 0)
        case .end: NSRange(location: length, length: 0)
        case .all: NSRange(location: 0, length: length)
        case .at(let r): NSRange(location: min(r.location, length), length: max(0, min(NSMaxRange(r), length) - min(r.location, length)))
        case .across(let x, let onLastLine): NSRange(location: grid.offset(x: x, in: p, onLastLine: onLastLine), length: 0)
        case .point(let point): NSRange(location: grid.offset(at: point, in: p), length: 0)
        }
        if isNew || field.words != text { load(text, selection) } else { field.wordsSelection = selection }
        host.placeCell(revealing: true)
        host.focusCell()
        host.tableCursorMoved(to: t.location(p, offset: selection.location), byTyping: false)
    }

    /// Opens the cell a place in the text is in. False when it isn't in a table.
    @discardableResult
    func open(at selection: NSRange) -> Bool {
        guard let t = table(at: selection.location) else { return false }
        let from = t.cell(at: selection.location), to = t.cell(at: NSMaxRange(selection))
        open(from.place, at: t.start, .at(NSRange(location: from.offset, length: to.place == from.place ? max(0, to.offset - from.offset) : 0)))
        return isOpen
    }

    /// The cursor in the text came to a table: it goes into the cell it came to. False when it isn't in one.
    /// - Parameter x: where it was across the page, when it came from the line above or below.
    func enter(_ location: Int, from old: Int, x: CGFloat? = nil) -> Bool {
        guard host.canEditTables, let t = table(at: location), let grid = NoteTables.table(at: location, in: host.tableText)?.grid else { return false }
        let fromAbove = old < t.start, isOutside = fromAbove || old >= NSMaxRange(t.range)
        guard isOutside else { return open(at: NSRange(location: location, length: 0)) }
        let row = fromAbove ? 0 : t.rowCount - 1
        if let x {
            let p = Place(row, grid.place(at: CGPoint(x: x, y: grid.tops[row] + 1)).column)
            open(p, at: t.start, .across(x + grid.scroll - grid.edges[p.column] - grid.padding.width, onLastLine: !fromAbove))
        } else {
            open(Place(row, fromAbove ? 0 : t.columns - 1), at: t.start, fromAbove ? .start : .end)
        }
        return isOpen
    }

    /// Goes back to a cell after something else has had the keyboard, at where its words start now. False if it isn't there.
    func reopen(column: Int, at location: Int) -> Bool {
        guard let t = table(at: location), column < t.columns else { return false }
        let p = Place(t.cell(at: location).place.row, column)
        if p != place || t.start != range?.location { open(p, at: location, .end) }
        return place == p
    }

    /// Puts a link in the open cell, or changes or removes one. It's about the cell's words: a cell that isn't written in its row
    /// has no place in the text, and a line break in one is written another way.
    func finish(_ link: LinkDraft, removing: Bool) {
        settle()
        guard let p = place, let t = table(at: mark), t.has(p) else { return }
        let words = host.cellField.words
        var at = link.range
        // Written over from elsewhere since: where those words are now, or after what's there.
        if !link.isThere(in: words, at: at) {
            let found = (words as NSString).range(of: link.original)
            at = found.length > 0 ? found : NSRange(location: words.utf16.count, length: 0)
        }
        let edit: TextEdit
        if removing {
            guard let old = link.link, link.isThere(in: words, at: at) else { return }
            edit = link.edit(old.words, in: words, at: at)
        } else {
            guard let new = link.markdown, new != link.original else { return }
            // Its pipes are escaped for a table already, which the cell does itself.
            edit = link.edit(MarkdownTable.decoded(new), in: words, at: at)
        }
        change(t.setting(p, to: (words as NSString).replacingCharacters(in: edit.range, with: edit.text)), removing ? "Remove Link" : link.link == nil ? "Add Link" : "Edit Link", to: p, edit.selection.map { .at($0) } ?? .end)
    }

    private func load(_ text: String, _ selection: NSRange) {
        guard let place, let grid else { return }
        isBusy = true
        defer { isBusy = false }
        let field = host.cellField
        field.show(grid.styled(text, place, active: selection), label: grid.label(place))
        // An empty cell has no words to have the type that's to be written in.
        field.restyle { grid.style($0, place, active: selection) }
        field.wordsSelection = selection
        heard = text
        grid.open = (place, field.styledWords)
        host.restyleTable(at: mark)
    }

    /// Takes in the last of what was typed, such as a word being composed.
    func settle() {
        guard isOpen else { return }
        if host.cellField.isComposing { host.cellField.finishComposing() }
        write()
    }

    /// The field lost the keyboard, or its cell is gone.
    func close() {
        guard isOpen else { return }
        settle()
        end()
    }

    private func end() {
        let grid = shown
        place = nil
        seen = nil
        grid?.open = nil
        host.removeCell()
        if grid != nil { host.restyleTable(at: mark) }
    }

    /// The type or the page's width changed.
    func look() {
        guard let place, let grid else { return }
        let field = host.cellField
        isBusy = true
        if !field.isComposing { field.restyle { grid.style($0, place, active: field.wordsSelection) } }
        isBusy = false
        grid.open = (place, field.styledWords)
        host.restyleTable(at: mark)
        host.placeCell(revealing: false)
    }

    // MARK: Writing

    /// Whether these are the field's words as last heard of, rather than some it's just been given.
    func isUpToDate(_ words: String) -> Bool { words == heard }

    /// Something was typed in the field, or its selection moved.
    /// - Parameter name: the step's in Undo, for a command. Typing goes on in the last one.
    func fieldChanged(_ name: String = NoteHistory.typing) {
        guard isOpen, !isBusy, let place, let grid else { return }
        let field = host.cellField, isTyping = field.words != heard
        if !field.isComposing {
            isBusy = true
            field.restyle { grid.style($0, place, active: field.wordsSelection) }
            isBusy = false
        }
        grid.open = (place, field.styledWords)
        guard !field.isComposing else {
            host.restyleTable(at: mark)
            return host.placeCell(revealing: true)
        }
        // What was typed may only have been a space at the end, which the text goes without.
        if !isTyping || !write(name) { host.restyleTable(at: mark) }
        if let seen, let place = self.place { host.tableCursorMoved(to: seen.location(place, offset: field.wordsSelection.location), byTyping: isTyping) }
        host.placeCell(revealing: isTyping)
    }

    /// Whether there was anything new.
    @discardableResult
    private func write(_ name: String = NoteHistory.typing) -> Bool {
        guard let place, let t = table(at: mark), t.has(place), !host.cellField.isComposing else { return false }
        let words = host.cellField.words
        heard = words
        guard MarkdownTable.encoded(words) != MarkdownTable.encoded(t.text(place)), let edit = t.setting(place, to: words),
              let new = t.applying(edit, to: host.tableText.mutableString) else { return false }
        (seen, mark) = (new, new.location(place, offset: 0))
        if let at = target { target = NoteHistory.Change(location: edit.range.location, removed: host.tableText.mutableString.substring(with: edit.range), inserted: edit.text).moved(at) }
        // Something may have arrived meanwhile and be merged with it, and then `follow` has been called by the time this is done.
        host.applyFromTable(edit, name: name, selecting: new.location(place, offset: host.cellField.wordsSelection.location))
        return true
    }

    // MARK: Changes from elsewhere

    /// The text changed other than from the cell. Call for each change, in order, then `follow`.
    func moved(over change: NoteHistory.Change) {
        if isOpen { mark = change.moved(mark) }
        target = target.map(change.moved)
    }

    /// Finds the cell again. If it's gone, writing in it is over; everything typed in it was in the text already.
    func follow() {
        guard let old = place, let was = seen else { return }
        guard let t = table(at: mark), let p = t.place(of: old, in: was, near: mark) else {
            let rest = table(at: mark), after = rest.map { NSMaxRange($0.range) } ?? min(mark, host.tableText.length)
            end()
            // With nothing after what's left of the table, on the line before it.
            if let rest, table(at: after) != nil {
                guard rest.start > 0 else { return host.leaveTableAtTop() }
                return host.leaveTable(selecting: NSRange(location: lineEnd(before: rest.start), length: 0))
            }
            return host.leaveTable(selecting: NSRange(location: after, length: 0))
        }
        (place, seen, mark) = (p, t, t.location(p, offset: 0))
        let field = host.cellField, isSame = MarkdownTable.encoded(field.words) == MarkdownTable.encoded(t.text(p)), selection = field.wordsSelection
        // A space typed at the end is in the field alone.
        let text = isSame ? field.words : t.text(p)
        if !isSame || p != old {
            // The cursor stays with the words before it.
            let keep = (field.words as NSString).substring(to: min(selection.location, field.words.utf16.count)), length = text.utf16.count
            let at = text.hasPrefix(keep) ? keep.utf16.count : max(0, length - max(0, field.words.utf16.count - selection.location))
            load(text, NSRange(location: at, length: at + selection.length <= length ? selection.length : 0))
        } else {
            grid?.open = (p, field.styledWords)
            host.restyleTable(at: mark)
        }
        host.tableCursorMoved(to: t.location(p, offset: field.wordsSelection.location), byTyping: true)
        host.placeCell(revealing: false)
    }

    // MARK: Keys

    func tab(back: Bool) {
        settle()
        guard let place, let t = table(at: mark) else { return }
        #if os(macOS)
        let caret = Caret.all
        #else
        let caret = Caret.end
        #endif
        if let next = back ? t.before(place) : t.after(place) { open(next, at: mark, caret) }
        else if !back { change(t.insertingRow(at: t.rowCount), "Add Row", to: Place(t.rowCount, 0)) }
    }

    /// Return: the cell below, in a new row after the last.
    func down() {
        settle()
        guard let place, let t = table(at: mark) else { return }
        if place.row + 1 < t.rowCount { open(Place(place.row + 1, place.column), at: mark, .end) }
        else { change(t.insertingRow(at: t.rowCount), "Add Row", to: Place(t.rowCount, place.column)) }
    }

    enum Direction { case up, down, left, right }

    /// An arrow at the edge of a cell. `x` is how far across the cell's words the cursor is.
    func move(_ direction: Direction, x: CGFloat = 0) {
        settle()
        guard let place, let grid, let range, let t = table(at: mark) else { return }
        let across = x + grid.edges[place.column] + grid.padding.width - grid.scroll
        switch direction {
        case .up where place.row > 0: open(Place(place.row - 1, place.column), at: mark, .across(x, onLastLine: true))
        case .down where place.row + 1 < t.rowCount: open(Place(place.row + 1, place.column), at: mark, .across(x, onLastLine: false))
        case .left: if let p = t.before(place) { open(p, at: mark, .end) } else { leave(above: true) }
        case .right: if let p = t.after(place) { open(p, at: mark, .start) } else { leave(above: false) }
        case .up: leave(above: true, to: range.location > 0 ? host.location(besideTable: range, above: true, x: across) : nil)
        case .down: leave(above: false, to: NSMaxRange(range) < host.tableText.length ? host.location(besideTable: range, above: false, x: across) : nil)
        }
    }

    /// Out of the table, to the line above it or below it, which is made if there's none below.
    func leave(above: Bool, to location: Int? = nil) {
        settle()
        guard let t = table(at: mark) else { return }
        if above, t.start == 0 {
            end()
            return host.leaveTableAtTop()
        }
        let end = NSMaxRange(t.range)
        self.end()
        if !above, t.contents.length == t.length {
            host.applyFromTable(TextEdit(NSRange(location: end, length: 0), t.ending), name: NoteHistory.typing, selecting: end + t.ending.utf16.count)
            return host.leaveTable(selecting: host.textSelection)
        }
        host.leaveTable(selecting: NSRange(location: location ?? (above ? lineEnd(before: t.start) : end), length: 0))
    }

    private func lineEnd(before start: Int) -> Int {
        var line = 0
        host.tableText.mutableString.getLineStart(nil, end: nil, contentsEnd: &line, for: NSRange(location: start - 1, length: 0))
        return line
    }

    // MARK: Commands

    func can(_ command: NoteTableCommand) -> Bool {
        guard host.canEditTables, let place, let t = grid?.table else { return false }
        return switch command {
        case .moveRowUp: place.row > 0
        case .moveRowDown: place.row + 1 < t.rowCount
        case .moveColumnLeft: place.column > 0
        case .moveColumnRight: place.column + 1 < t.columns
        default: true
        }
    }

    func isOn(_ command: NoteTableCommand) -> Bool {
        guard let place, let t = grid?.table, let a = command.alignment else { return false }
        return t.alignment(place.column) == a
    }

    func perform(_ command: NoteTableCommand) {
        guard can(command) else { return }
        settle()
        guard let p = place, let t = table(at: mark) else { return }
        let (edit, to): (TextEdit?, Place) = switch command {
        case .addRowAbove: (t.insertingRow(at: p.row), Place(p.row, 0))
        case .addRowBelow: (t.insertingRow(at: p.row + 1), Place(p.row + 1, 0))
        case .moveRowUp: (t.movingRow(p.row, to: p.row - 1), Place(p.row - 1, p.column))
        case .moveRowDown: (t.movingRow(p.row, to: p.row + 1), Place(p.row + 1, p.column))
        case .deleteRow: (t.deletingRow(p.row), Place(min(p.row, t.rowCount - 2), p.column))
        case .addColumnBefore: (t.insertingColumn(at: p.column), p)
        case .addColumnAfter: (t.insertingColumn(at: p.column + 1), Place(p.row, p.column + 1))
        case .moveColumnLeft: (t.movingColumn(p.column, to: p.column - 1), Place(p.row, p.column - 1))
        case .moveColumnRight: (t.movingColumn(p.column, to: p.column + 1), Place(p.row, p.column + 1))
        case .deleteColumn: (t.deletingColumn(p.column), Place(p.row, min(p.column, t.columns - 2)))
        case .alignAutomatic, .alignLeft, .alignCenter, .alignRight: (t.aligning(p.column, command.alignment!), p)
        case .convertToText: (t.convertingToText(), p)
        case .deleteTable: (t.deleting(), p)
        }
        change(edit, command.name, to: to)
    }

    /// Drags a row or a column to another place.
    func move(row: Int, to: Int) {
        settle()
        guard let p = place, let t = table(at: mark) else { return }
        change(t.movingRow(row, to: to), "Move Row", to: Place(to, p.column))
    }

    func move(column: Int, to: Int) {
        settle()
        guard let p = place, let t = table(at: mark) else { return }
        change(t.movingColumn(column, to: to), "Move Column", to: Place(p.row, to))
    }

    /// Pasted rows and columns, or several lines, go into cells from this one on. False for what's only words for this cell.
    /// - Parameter cells: the table it is, if that's known.
    func paste(_ text: String, cells: [[String]]? = nil) -> Bool {
        settle()
        let field = host.cellField, length = field.words.utf16.count
        guard let p = place, let t = table(at: mark), let block = cells ?? MarkdownTable.block(from: text) else { return false }
        // Lines in the middle of a cell's words stay with them.
        let isLines = cells == nil && block.allSatisfy { $0.count == 1 }
        if isLines, block.count == 1 || field.wordsSelection.length < length { return false }
        change(t.filling(block, at: p), "Paste", to: Place(p.row + block.count - 1, p.column + (block.last?.count ?? 1) - 1), .end)
        return true
    }

    /// Makes a change to the table as one step in Undo and goes on in the cell that's then at a place.
    private func change(_ edit: TextEdit?, _ name: String, to p: Place, _ caret: Caret = .end) {
        guard let edit, let t = table(at: mark) else { return }
        let new = t.applying(edit, to: host.tableText.mutableString)
        guard let new else {
            end()
            host.applyFromTable(edit, name: name, selecting: edit.selection?.location ?? t.start)
            return host.leaveTable(selecting: host.textSelection)
        }
        grid?.open = nil
        (place, seen, mark) = (p, new, new.location(p, offset: 0))
        host.applyFromTable(edit, name: name, selecting: new.location(p, offset: new.text(p).utf16.count))
        if let now = place { open(now, at: mark, caret) }
    }
}
