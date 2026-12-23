import BureauKit
import SwiftUI

nonisolated extension NSAttributedString.Key {
    /// A `NoteTableRow`, on each line of a table. Its Markdown is there but takes no room of its own: the grid is drawn over it.
    static let noteTable = NSAttributedString.Key("bureau.noteTable")
}

/// What a line of a table stands for: which grid, and which of its rows. nil for the line of dashes.
nonisolated final class NoteTableRow: NSObject, @unchecked Sendable {
    let grid: NoteGrid
    let index: Int?
    let height: CGFloat

    init(_ grid: NoteGrid, _ index: Int?, height: CGFloat) { (self.grid, self.index, self.height) = (grid, index, height) }
}

/// Makes a grid of each table in a note, over `NoteStyler`'s type. As everywhere, only attributes change.
@MainActor
enum NoteTables {
    /// - Parameters:
    ///   - range: where the text was just styled; every table it touches is looked at again.
    ///   - room: how wide the page is.
    ///   - fits: on paper, where a table can't be scrolled.
    ///   - isGrid: that it's one already, so there's no need to read the note to see that it isn't in a code block.
    ///   - writing: where the cursor is in the text itself. A table's dashes being typed by hand aren't taken away from under it.
    static func style(_ storage: NSTextStorage, around range: NSRange, styler: NoteStyler, room: CGFloat, isNight: Bool = false, fits: Bool = false, isGrid: Bool = false, writing: Int? = nil) {
        let s = storage.string as NSString
        guard s.length > 0, room > 0 else { return }
        var at = s.lineRange(for: NSRange(location: min(range.location, s.length), length: 0)).location
        let end = min(s.length, NSMaxRange(range) + 1)
        // Finding the code blocks reads the whole note, so only if there's a table to ask about.
        var code: [NSRange]? = isGrid ? [] : nil, used = Set<ObjectIdentifier>(), rows: [ObjectIdentifier: [Int]]?, began = false
        defer { if began { storage.endEditing() } }
        while at < end {
            var line = s.lineRange(for: NSRange(location: at, length: 0))
            guard line.length > 0 else { return }
            guard isRow(s, line) else { at = NSMaxRange(line); continue }
            if code == nil { code = MarkdownTable.codeBlocks(s) }
            if !began { storage.beginEditing(); began = true }
            guard let table = MarkdownTable(s, at: at, code: code), !(writing.map { isWriting($0, table, storage) } ?? false) else {
                // No longer a table: back to plain type, all of it.
                while line.location > 0, case let l = s.lineRange(for: NSRange(location: line.location - 1, length: 0)), isRow(s, l) { line = NSUnionRange(line, l) }
                while NSMaxRange(line) < s.length, case let l = s.lineRange(for: NSRange(location: NSMaxRange(line), length: 0)), isRow(s, l) { line = NSUnionRange(line, l) }
                var was = false
                storage.enumerateAttribute(.noteTable, in: line) { value, _, stop in if value != nil { was = true; stop.pointee = true } }
                if was { storage.removeAttribute(.noteTable, range: line); styler.style(storage, around: NSRange(location: line.location, length: line.length - 1), active: writing.map { NSRange(location: $0, length: 0) }) }
                at = NSMaxRange(line)
                continue
            }
            if rows == nil { rows = isGrid ? [:] : Self.rows(storage) }
            var grid: NoteGrid?
            storage.enumerateAttribute(.noteTable, in: table.range) { value, _, stop in
                // Text put in beside a table, or a part cut off from it, still has its grid, which is the other's.
                if let g = (value as? NoteTableRow)?.grid, !used.contains(ObjectIdentifier(g)), rows?[ObjectIdentifier(g)]?.contains(where: { !NSLocationInRange($0, table.range) }) != true { grid = g; stop.pointee = true }
            }
            let shown = grid ?? NoteGrid()
            used.insert(ObjectIdentifier(shown))
            shown.set(table, size: styler.size, room: room, isNight: isNight, fits: fits)
            for row in [nil] + Array(0..<table.rowCount) { set(storage, s, table, shown, row) }
            at = NSMaxRange(table.range)
        }
    }

    /// Where each grid's lines are.
    private static func rows(_ storage: NSTextStorage) -> [ObjectIdentifier: [Int]] {
        var out: [ObjectIdentifier: [Int]] = [:]
        storage.enumerateAttribute(.noteTable, in: NSRange(location: 0, length: storage.length)) { value, r, _ in
            if let grid = (value as? NoteTableRow)?.grid { out[ObjectIdentifier(grid), default: []].append(r.location) }
        }
        return out
    }

    /// Only a line that's new or a different height, since the text view lays every one out again.
    private static func set(_ storage: NSTextStorage, _ s: NSString, _ table: MarkdownTable, _ grid: NoteGrid, _ row: Int?) {
        let line = s.lineRange(for: NSRange(location: table.line(row).location, length: 0)), height = grid.lineHeight(row)
        var range = NSRange()
        if let was = storage.attribute(.noteTable, at: line.location, longestEffectiveRange: &range, in: line) as? NoteTableRow,
           was.grid === grid, was.index == row, was.height == height, range == line { return }
        let p = NSMutableParagraphStyle()
        (p.minimumLineHeight, p.maximumLineHeight, p.lineBreakMode) = (height, height, .byClipping)
        storage.setAttributes([.font: PlatformFont.systemFont(ofSize: 0.01), .foregroundColor: PlatformColor.clear, .paragraphStyle: p, .noteTable: NoteTableRow(grid, row, height: height)], range: line)
    }

    private static func isWriting(_ caret: Int, _ table: MarkdownTable, _ storage: NSTextStorage) -> Bool {
        let dashes = table.line(nil)
        guard caret > dashes.location, caret <= NSMaxRange(dashes) else { return false }
        return storage.attribute(.noteTable, at: table.start, effectiveRange: nil) == nil
    }

    private static func isRow(_ s: NSString, _ line: NSRange) -> Bool {
        var i = line.location
        while i < NSMaxRange(line), s.character(at: i) == 32 || s.character(at: i) == 9 { i += 1 }
        return i < NSMaxRange(line) && s.character(at: i) == 124
    }

    /// The table drawn at a place in the text, from its first character to the end of its last line, and its grid.
    static func table(at location: Int, in storage: NSTextStorage) -> (range: NSRange, grid: NoteGrid)? {
        guard storage.length > 0, location >= 0, location <= storage.length else { return nil }
        let s = storage.mutableString
        // The end of the note is on its last line only if that isn't finished.
        if location == storage.length, [10, 13].contains(s.character(at: location - 1)) { return nil }
        let at = min(location, storage.length - 1)
        guard let row = storage.attribute(.noteTable, at: at, effectiveRange: nil) as? NoteTableRow else { return nil }
        let table = row.grid.table, line = s.lineRange(for: NSRange(location: at, length: 0)).location
        guard row.index.map({ $0 < table.rowCount }) ?? true else { return nil }
        let start = line - (table.line(row.index).location - table.start)
        guard start >= 0, start + table.length <= storage.length else { return nil }
        return (NSRange(location: start, length: table.length), row.grid)
    }

    /// The cell a place in the text is in.
    static func cell(at location: Int, in storage: NSTextStorage) -> (grid: NoteGrid, place: MarkdownTable.Place)? {
        guard let (range, grid) = table(at: location, in: storage) else { return nil }
        var t = grid.table
        t.start = range.location
        return (grid, t.cell(at: location).place)
    }

    /// The same place, or if it's in a table's Markdown, the end of the line above the table, or else the line below.
    /// Read from the text, as a note just opened has no grids until its page has a width.
    static func outside(_ location: Int, in text: String) -> Int {
        guard let t = MarkdownTable(text, at: location)?.range else { return location }
        if t.location > 0 { return MarkdownEditing.endOfLine(before: t.location, in: text) }
        return MarkdownTable(text, at: NSMaxRange(t)) == nil ? NSMaxRange(t) : 0
    }

    /// A selection that has none of a table or all of it, its last line's ending aside, so that lines after it aren't joined on.
    static func whole(_ new: NSRange, from old: NSRange, in storage: NSTextStorage) -> NSRange {
        guard new.length > 0 else { return new }
        // Making it smaller lets go of a table rather than being stuck to it.
        let shrinks = old.length > new.length && old.location <= new.location && NSMaxRange(old) >= NSMaxRange(new)
        var from = new.location, to = NSMaxRange(new)
        if let t = table(at: from, in: storage)?.range, from > t.location { from = shrinks && from != old.location ? NSMaxRange(t) : t.location }
        if let (t, grid) = table(at: to, in: storage), to > t.location, to < t.location + grid.table.contents.length || to == storage.length {
            to = shrinks && to != NSMaxRange(old) ? t.location : t.location + grid.table.contents.length
        }
        return NSRange(location: from, length: max(0, to - from))
    }
}
