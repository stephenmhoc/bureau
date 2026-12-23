import Foundation

/// A GFM table in a note's text, and what can be done to it. The text stays Markdown; every change is one `TextEdit` that
/// leaves the lines it doesn't concern exactly as they were written, since sync merges by line.
///
/// Rows are counted without the row of dashes: 0 is the header. Rows can be ragged, or lack their last pipe.
public struct MarkdownTable: Hashable, Sendable {
    public enum Alignment: Hashable, Sendable, CaseIterable { case automatic, left, center, right }

    public struct Place: Hashable, Sendable {
        public var row: Int, column: Int
        public init(_ row: Int, _ column: Int) { (self.row, self.column) = (row, column) }
    }

    /// One line as it was written, in pieces: what's between the pipes, spaces and all.
    struct Line: Hashable, Sendable {
        var indent = "", spans: [String], isClosed = true, tail = "", ending = "\n"
        /// From the table's start.
        var location = 0

        var text: String { indent + "|" + spans.joined(separator: "|") + (isClosed ? "|" : "") + tail }
        var length: Int { text.utf16.count }

        /// - Returns: nil for a line that isn't in a table, which starts with a pipe.
        init?(_ line: String, ending: String) {
            let u = Array(line.utf16)
            var i = 0
            while i < u.count, u[i] == 32 || u[i] == 9 { i += 1 }
            guard i < u.count, u[i] == 124 else { return nil }
            func string(_ r: Range<Int>) -> String { String(decoding: u[r], as: UTF16.self) }
            indent = string(0..<i)
            spans = []
            i += 1
            var start = i
            while i < u.count {
                // A backslash takes the next character with it.
                if u[i] == 92 { i += 2; continue }
                if u[i] == 124 { spans.append(string(start..<i)); start = i + 1 }
                i += 1
            }
            let rest = string(min(start, u.count)..<u.count)
            // The last pipe closes the row, unless there are words after it.
            if !spans.isEmpty, rest.allSatisfy(\.isWhitespace) { tail = rest } else { spans.append(rest); isClosed = false }
            self.ending = ending
        }

        init(indent: String, spans: [String], ending: String) { (self.indent, self.spans, self.ending) = (indent, spans, ending) }

        /// Has at least so many cells.
        mutating func pad(to count: Int, with span: String = "  ") {
            guard spans.count < count else { return }
            isClosed = true
            while spans.count < count { spans.append(span) }
        }
    }

    /// Where it is in the text. The rest is counted from there, so a table that has only moved needs nothing but this.
    public var start: Int
    private(set) var rows: [Line]
    private(set) var divider: Line
    /// With its last line's ending, if it has one.
    public let length: Int
    public let columns: Int

    public var range: NSRange { NSRange(location: start, length: length) }
    /// Without the last line's ending.
    public var contents: NSRange { NSRange(location: start, length: length - lastEnding.utf16.count) }
    public var rowCount: Int { rows.count }
    private var lastEnding: String { rows.count > 1 ? rows[rows.count - 1].ending : divider.ending }

    // MARK: Finding

    /// The table a place in a text is in, or nil. Anywhere from its first character to the end of its last line counts.
    /// - Parameter code: the fenced code blocks, if they're known already.
    public init?(_ s: NSString, at location: Int, code: [NSRange]? = nil) {
        guard location >= 0, location <= s.length, s.length > 0 else { return nil }
        func line(_ at: Int) -> (start: Int, end: Int, line: Line)? {
            var start = 0, end = 0, contents = 0
            s.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: at, length: 0))
            // Most lines aren't in a table.
            var i = start
            while i < contents, s.character(at: i) == 32 || s.character(at: i) == 9 { i += 1 }
            guard i < contents, s.character(at: i) == 124,
                  let l = Line(s.substring(with: NSRange(location: start, length: contents - start)), ending: s.substring(with: NSRange(location: contents, length: end - contents))) else { return nil }
            return (start, end, l)
        }
        guard let here = line(location) else { return nil }
        var above: [Line] = [], from = here.start, below = [here.line], to = here.end
        while from > 0, let l = line(from - 1) { above.append(l.line); from = l.start }
        while to < s.length, !below[below.count - 1].ending.isEmpty, let l = line(to) { below.append(l.line); to = l.end }
        self.init(lines: above.reversed() + below, start: from)
        guard !(code ?? Self.codeBlocks(s)).contains(where: { NSLocationInRange(from, $0) }) else { return nil }
    }

    public init?(_ text: String, at location: Int) { self.init(text as NSString, at: location) }

    /// - Parameter lines: all of them, the dashes second.
    private init?(lines: [Line], start: Int) {
        guard lines.count >= 2, Self.isDivider(lines[1]) else { return nil }
        var all = lines, at = 0
        for i in all.indices {
            all[i].location = at
            at += all[i].length + all[i].ending.utf16.count
        }
        (self.start, length, columns) = (start, at, all.map(\.spans.count).max() ?? 1)
        divider = all.remove(at: 1)
        rows = all
    }

    private static func isDivider(_ line: Line) -> Bool {
        line.spans.allSatisfy { span in
            var s = trimmed(span)[...]
            if s.hasPrefix(":") { s = s.dropFirst() }
            if s.hasSuffix(":") { s = s.dropLast() }
            return !s.isEmpty && s.allSatisfy { $0 == "-" }
        }
    }

    /// The fenced code blocks, where pipes are only text. Any fence closes the one before it, as in `NoteStyler`.
    public static func codeBlocks(_ s: NSString) -> [NSRange] {
        guard ["```", "~~~"].contains(where: { s.range(of: $0, options: .literal).location != NSNotFound }) else { return [] }
        var text = [unichar](repeating: 0, count: s.length)
        s.getCharacters(&text, range: NSRange(location: 0, length: s.length))
        var out: [NSRange] = [], open: Int?, i = 0
        while i < text.count {
            let start = i
            while i < text.count, text[i] == 32 || text[i] == 9 { i += 1 }
            let isFence = i + 2 < text.count && (text[i] == 96 || text[i] == 126) && text[i + 1] == text[i] && text[i + 2] == text[i]
            // `\r\n` is two of these, and the empty line between them does no harm.
            while i < text.count, ![10, 13, 0x85, 0x2028, 0x2029].contains(text[i]) { i += 1 }
            i = min(i + 1, text.count)
            guard isFence else { continue }
            if let from = open { out.append(NSRange(location: from, length: i - from)); open = nil } else { open = start }
        }
        if let from = open { out.append(NSRange(location: from, length: text.count - from)) }
        return out
    }

    // MARK: Cells

    /// How a cell's words are written in Markdown: a pipe is `\|`, and a line break `<br>`. Backslashes right before a pipe are
    /// doubled, so that they're still there when it's read again.
    public static func encoded(_ text: String) -> String {
        var out = "", backslashes = 0, last: Unicode.Scalar?
        // By scalar, as a pipe with an accent on it ends a cell too.
        for c in trimmed(text).unicodeScalars {
            if CharacterSet.newlines.contains(c) { if c != "\n" || last != "\r" { out += "<br>" } } else {
                if c == "|" { out += String(repeating: "\\", count: backslashes + 1) }
                out.unicodeScalars.append(c)
            }
            backslashes = c == "\\" ? backslashes + 1 : 0
            last = c
        }
        return out
    }

    public static func decoded(_ raw: String) -> String {
        guard raw.utf8.contains(where: { $0 == 124 || $0 == 60 }) else { return raw }
        var out = String.UnicodeScalarView(), backslashes = 0
        for c in raw.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive]).unicodeScalars {
            if c == "|" { out.removeLast(backslashes - backslashes / 2) }
            out.append(c)
            backslashes = c == "\\" ? backslashes + 1 : 0
        }
        return String(out)
    }

    /// Whether the backslashes a place in some text is after, or among, are a pipe's.
    private static func isBeforePipe(_ s: NSString, _ at: Int) -> Bool {
        var i = at
        while i < s.length, s.character(at: i) == 92 { i += 1 }
        return i < s.length && s.character(at: i) == 124
    }

    private static func isBlank(_ c: Character) -> Bool { c == " " || c == "\t" }

    private static func trimmed(_ s: String) -> String {
        // Only what lays the Markdown out: a wide space, or one that doesn't break, is one of the cell's characters.
        guard s.first.map(isBlank) == true || s.last.map(isBlank) == true else { return s }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    }

    /// A cell's words, or nothing where a short row has none.
    public func text(_ row: Int, _ column: Int) -> String { Self.decoded(raw(row, column)) }
    public func text(_ p: Place) -> String { text(p.row, p.column) }

    func raw(_ row: Int, _ column: Int) -> String {
        guard rows.indices.contains(row), rows[row].spans.indices.contains(column) else { return "" }
        return Self.trimmed(rows[row].spans[column])
    }

    /// Where a cell's Markdown is in the text: an empty place in an empty cell, and the row's end for one that isn't there.
    public func range(_ row: Int, _ column: Int) -> NSRange {
        let line = rows[row]
        var at = start + line.location + line.indent.utf16.count + 1
        guard line.spans.indices.contains(column) else { return NSRange(location: start + line.location + line.length - (line.isClosed ? line.tail.utf16.count + 1 : 0), length: 0) }
        for span in line.spans[..<column] { at += span.utf16.count + 1 }
        let span = line.spans[column], lead = span.prefix(while: Self.isBlank).utf16.count
        let isEmpty = lead == span.utf16.count
        return NSRange(location: at + (isEmpty ? min(1, lead) : lead), length: isEmpty ? 0 : raw(row, column).utf16.count)
    }

    /// A row's whole line without its ending, or the dashes' for nil.
    public func line(_ row: Int?) -> NSRange {
        let l = row.map { rows[$0] } ?? divider
        return NSRange(location: start + l.location, length: l.length)
    }

    /// The cell a place in the text is in or next to, and how far into its words that is.
    public func cell(at location: Int) -> (place: Place, offset: Int) {
        let row = rows.lastIndex { start + $0.location <= location } ?? 0
        let count = max(1, rows[row].spans.count)
        let column = (0..<count).first { location <= NSMaxRange(range(row, $0)) } ?? count - 1
        let r = range(row, column), into = min(max(0, location - r.location), r.length)
        // Read with the pipe that's coming, or its backslashes would count twice.
        let raw = raw(row, column) as NSString, isPipe = Self.isBeforePipe(raw, into)
        return (Place(row, column), Self.decoded(raw.substring(to: into) + (isPipe ? "|" : "")).utf16.count - (isPipe ? 1 : 0))
    }

    /// Where a place among a cell's words is in the text.
    public func location(_ p: Place, offset: Int) -> Int {
        let r = range(p.row, p.column), words = text(p) as NSString
        let offset = min(max(0, offset), words.length), isPipe = Self.isBeforePipe(words, offset)
        let raw = Self.encoded("." + words.substring(to: offset) + (isPipe ? "|" : ".")).utf16.count - (isPipe ? 3 : 2)
        return r.location + min(raw, r.length)
    }

    public func alignment(_ column: Int) -> Alignment {
        guard divider.spans.indices.contains(column) else { return .automatic }
        let s = Self.trimmed(divider.spans[column])
        return switch (s.hasPrefix(":"), s.hasSuffix(":")) { case (true, true): .center; case (true, false): .left; case (false, true): .right; default: .automatic }
    }

    // MARK: Changes

    /// The next cell, going along the rows, or nil past the last.
    public func after(_ p: Place) -> Place? { p.column + 1 < columns ? Place(p.row, p.column + 1) : p.row + 1 < rowCount ? Place(p.row + 1, 0) : nil }
    public func before(_ p: Place) -> Place? { p.column > 0 ? Place(p.row, p.column - 1) : p.row > 0 ? Place(p.row - 1, columns - 1) : nil }

    public func has(_ p: Place) -> Bool { p.row < rowCount && p.column < columns }

    /// Puts words in a cell.
    public func setting(_ p: Place, to text: String) -> TextEdit? {
        guard let edit = filling([[text]], at: p) else { return nil }
        // Exactly what was typed, after what was there: not a letter or a space along that reads the same, which would make a
        // step in Undo of its own.
        let old = Array(raw(p.row, p.column).utf16), new = Array(Self.encoded(text).utf16), r = range(p.row, p.column)
        if new.count > old.count, new.starts(with: old), edit.text.utf16.count == new.count - old.count, edit.range.length == 0 {
            return TextEdit(NSRange(location: NSMaxRange(r), length: 0), String(decoding: new[old.count...], as: UTF16.self))
        }
        return edit
    }

    /// This table once an edit of its own is made to it, or nil when it takes it away.
    public func applying(_ edit: TextEdit, to s: NSString) -> MarkdownTable? {
        let r = NSRange(location: edit.range.location - start, length: edit.range.length)
        guard r.location >= 0, NSMaxRange(r) <= length, var new = MarkdownTable(s.substring(with: range).replacingCharacters(r, with: edit.text) as NSString, at: 0, code: []) else { return nil }
        new.start = start
        return new
    }

    /// Puts words in a block of cells, with rows and columns added for those that don't fit.
    public func filling(_ block: [[String]], at p: Place) -> TextEdit? {
        var new = rows, dashes = divider
        let width = p.column + (block.map(\.count).max() ?? 0)
        if width > columns {
            new[0].pad(to: width)
            dashes.pad(to: width, with: dash(.automatic))
        }
        for (i, cells) in block.enumerated() {
            let row = p.row + i
            if row == new.count { new.append(blank(max(width, columns))) }
            for (j, text) in cells.enumerated() { Self.set(&new[row], p.column + j, Self.encoded(text)) }
        }
        return edit(new, dashes)
    }

    private static func set(_ line: inout Line, _ column: Int, _ raw: String) {
        guard column < line.spans.count || !raw.isEmpty else { return }
        line.pad(to: column + 1)
        let old = line.spans[column], words = trimmed(old)
        guard raw != words else { return }
        if words.isEmpty {
            line.spans[column] = " " + raw + (line.isClosed || column < line.spans.count - 1 ? " " : "")
        } else if raw.isEmpty {
            line.spans[column] = "  "
        } else {
            let lead = old.prefix(while: isBlank)
            var end = String(old.dropFirst(lead.count).dropFirst(words.count))
            // The pipe after it mustn't be taken for one of its characters.
            if end.isEmpty, !raw.reversed().prefix(while: { $0 == "\\" }).count.isMultiple(of: 2) { end = " " }
            line.spans[column] = lead + raw + end
        }
    }

    private func blank(_ count: Int) -> Line { Line(indent: rows[rows.count - 1].indent, spans: Array(repeating: "  ", count: count), ending: ending) }
    public var ending: String { rows[0].ending.isEmpty ? "\n" : rows[0].ending }

    /// Adds an empty row that will be the `at`th. Before the header, it's the new header.
    public func insertingRow(at: Int) -> TextEdit? {
        var new = rows
        new.insert(blank(columns), at: min(max(0, at), new.count))
        return edit(new, divider)
    }

    /// Deleting the only row deletes the table.
    public func deletingRow(_ row: Int) -> TextEdit? {
        guard rows.indices.contains(row) else { return nil }
        guard rows.count > 1 else { return deleting() }
        var new = rows
        new.remove(at: row)
        return edit(new, divider)
    }

    /// - Parameter to: the row's place once it's there.
    public func movingRow(_ row: Int, to: Int) -> TextEdit? {
        guard rows.indices.contains(row), rows.indices.contains(to), row != to else { return nil }
        var new = rows
        new.insert(new.remove(at: row), at: to)
        return edit(new, divider)
    }

    public func insertingColumn(at: Int) -> TextEdit? {
        eachLine { line, span in
            // A row that stops short of it stays as it is.
            guard line.spans.count >= at else { return }
            line.isClosed = line.isClosed || at == line.spans.count
            line.spans.insert(span, at: at)
        }
    }

    public func deletingColumn(_ column: Int) -> TextEdit? {
        guard columns > 1 else { return deleting() }
        return eachLine { line, _ in
            guard line.spans.indices.contains(column) else { return }
            line.spans.remove(at: column)
            if line.spans.isEmpty { line.spans = ["  "]; line.isClosed = true }
        }
    }

    public func movingColumn(_ column: Int, to: Int) -> TextEdit? {
        guard (0..<columns).contains(column), (0..<columns).contains(to), column != to else { return nil }
        return eachLine { line, span in
            guard line.spans.count > min(column, to) else { return }
            line.pad(to: max(column, to) + 1, with: span)
            line.isClosed = true
            line.spans.insert(line.spans.remove(at: column), at: to)
        }
    }

    /// The header and the dashes have a cell for every column first, or it isn't a table everywhere.
    private func eachLine(_ change: (inout Line, _ blank: String) -> Void) -> TextEdit? {
        var new = rows, dashes = divider
        let dash = dash(.automatic)
        new[0].pad(to: columns)
        dashes.pad(to: columns, with: dash)
        for i in new.indices { change(&new[i], "  ") }
        change(&dashes, dash)
        return edit(new, dashes)
    }

    public func aligning(_ column: Int, _ alignment: Alignment) -> TextEdit? {
        var dashes = divider
        dashes.pad(to: max(columns, column + 1), with: dash(.automatic))
        dashes.spans[column] = dash(alignment, like: dashes.spans[column])
        return edit(rows, dashes)
    }

    private func dash(_ alignment: Alignment, like old: String = "") -> String {
        let count = max(3, old.count { $0 == "-" || $0 == ":" }), pad = divider.spans[0].first == " " ? " " : ""
        let line = switch alignment {
        case .automatic: String(repeating: "-", count: count)
        case .left: ":" + String(repeating: "-", count: count - 1)
        case .center: ":" + String(repeating: "-", count: max(1, count - 2)) + ":"
        case .right: String(repeating: "-", count: count - 1) + ":"
        }
        return pad + line + pad
    }

    /// Takes the whole table away, leaving an empty line to write on.
    public func deleting() -> TextEdit { TextEdit(contents, "", selection: NSRange(location: start, length: 0)) }

    /// Its words, a line for each row, with tabs between the cells.
    public var plain: String {
        rows.indices.map { r in (0..<columns).map { text(r, $0).replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t") }.joined(separator: ending)
    }

    public func convertingToText() -> TextEdit {
        let new = plain
        return TextEdit(contents, new, selection: NSRange(location: start + new.utf16.count, length: 0))
    }

    /// The one replacement that turns the lines into these: only those that differ, and in them only what does.
    private func edit(_ new: [Line], _ dashes: Line) -> TextEdit? {
        var old = rows, new = new
        old.insert(divider, at: 1)
        new.insert(dashes, at: 1)
        // Whichever line is last now ends as the last one did.
        for i in new.indices.dropLast() where new[i].ending.isEmpty { new[i].ending = ending }
        new[new.count - 1].ending = lastEnding
        func same(_ a: Line, _ b: Line) -> Bool { a.ending == b.ending && a.text.utf16.elementsEqual(b.text.utf16) }
        var from = 0, to = 0
        while from < min(old.count, new.count), same(old[from], new[from]) { from += 1 }
        while to < min(old.count, new.count) - from, same(old[old.count - 1 - to], new[new.count - 1 - to]) { to += 1 }
        func text(_ lines: ArraySlice<Line>) -> [UInt16] { lines.flatMap { ($0.text + $0.ending).utf16 } }
        let a = text(old[from..<(old.count - to)]), b = text(new[from..<(new.count - to)])
        guard a != b else { return nil }
        // Not between the halves of one character.
        func splits(_ u: [UInt16], _ i: Int) -> Bool { i > 0 && i < u.count && (0xDC00...0xDFFF).contains(u[i]) }
        var lead = 0, tail = 0
        while lead < min(a.count, b.count), a[lead] == b[lead] { lead += 1 }
        while splits(a, lead) || splits(b, lead) { lead -= 1 }
        while tail < min(a.count, b.count) - lead, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        while splits(a, a.count - tail) || splits(b, b.count - tail) { tail -= 1 }
        let at = start + (from < old.count ? old[from].location : length)
        return TextEdit(NSRange(location: at + lead, length: a.count - lead - tail), String(decoding: b[lead..<(b.count - tail)], as: UTF16.self))
    }

    // MARK: New ones

    /// An empty table below the line the selection ends on, or in its place if there's nothing on it, and where it starts.
    /// nil in a code block.
    public static func inserting(columns: Int = 2, rows: Int = 2, in text: String, at selection: NSRange) -> (edit: TextEdit, start: Int)? {
        let s = text as NSString
        var start = 0, contents = 0, end = 0
        // Not inside another table.
        let at = min(NSMaxRange(selection), s.length), place = MarkdownTable(s, at: at).map { NSMaxRange($0.contents) } ?? at
        s.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: place, length: 0))
        guard !codeBlocks(s).contains(where: { NSLocationInRange(start, $0) }) else { return nil }
        let first = s.rangeOfCharacter(from: .newlines), eol = first.location != NSNotFound && s.substring(from: first.location).hasPrefix("\r\n") ? "\r\n" : "\n"
        func row(_ cell: String) -> String { "|" + String(repeating: cell + "|", count: columns) + eol }
        let isBlank = s.substring(with: NSRange(location: start, length: contents - start)).allSatisfy(\.isWhitespace)
        // A table right under another would be more of the same one.
        let lead = !isBlank ? eol + eol : start > 0 && MarkdownTable(s, at: start - 1) != nil ? eol : ""
        let from = isBlank ? start : contents, new = lead + row("  ") + row(" --- ") + String(repeating: row("  "), count: rows - 1)
        let table = from + lead.utf16.count
        return (TextEdit(NSRange(location: from, length: contents - from), new, selection: NSRange(location: table + 2, length: 0)), table)
    }

    /// What pasted text puts in cells: a spreadsheet's rows and columns, a Markdown table's, or a row for each line.
    /// nil for a single line, which is only words.
    public static func block(from pasted: String) -> [[String]]? {
        let text = pasted.trimmingCharacters(in: .newlines)
        if let t = MarkdownTable(text, at: 0), t.length == text.utf16.count { return (0..<t.rowCount).map { r in (0..<t.columns).map { t.text(r, $0) } } }
        guard text.contains(where: { $0.isNewline || $0 == "\t" }) else { return nil }
        guard text.contains("\t") else {
            let lines = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.map { [String($0)] }
            return lines.isEmpty ? nil : lines
        }
        var rows: [[String]] = [[]], cell = "", i = text.startIndex
        while i < text.endIndex {
            // A spreadsheet puts quotes round a cell that has line breaks or tabs in it.
            if cell.isEmpty, text[i] == "\"", let (quoted, end) = quoted(text[i...]) {
                cell = quoted
                i = end
                continue
            }
            if text[i] == "\t" { rows[rows.count - 1].append(cell); cell = "" }
            else if text[i].isNewline { rows[rows.count - 1].append(cell); cell = ""; rows.append([]) }
            else { cell.append(text[i]) }
            i = text.index(after: i)
        }
        rows[rows.count - 1].append(cell)
        return rows
    }

    private static func quoted(_ s: Substring) -> (String, String.Index)? {
        var out = "", i = s.index(after: s.startIndex)
        while i < s.endIndex {
            let next = s.index(after: i)
            if s[i] == "\"" {
                if next < s.endIndex, s[next] == "\"" { out.append("\""); i = s.index(after: next); continue }
                guard next == s.endIndex || s[next] == "\t" || s[next].isNewline else { return nil }
                return out.contains(where: { $0.isNewline || $0 == "\t" || $0 == "\"" }) ? (out, next) : nil
            }
            out.append(s[i])
            i = next
        }
        return nil
    }

    // MARK: Following changes

    /// Where a cell of an earlier version of this table is now, or nil when it's gone. Its row is the one that still reads the
    /// same, or else the one at `near`, where the change moved the cell to; its column, the one with the same heading.
    public func place(of old: Place, in was: MarkdownTable, near: Int) -> Place? {
        guard was.rows.indices.contains(old.row) else { return nil }
        // Each old column's place now.
        let now: [Int?] = (0..<was.columns).map { column in
            let heading = was.raw(0, column)
            if columns == was.columns, raw(0, column) == heading { return column }
            let same = heading.isEmpty ? [] : (0..<columns).filter { raw(0, $0) == heading }
            return same.min { abs($0 - column) < abs($1 - column) } ?? (columns < was.columns ? nil : column)
        }
        guard let column = now[old.column] else { return nil }
        let kept = now.indices.filter { now[$0] != nil }
        func before(_ row: Int) -> [String] { kept.map { was.raw(row, $0) } }
        func after(_ row: Int) -> [String] { kept.map { raw(row, now[$0]!) } }
        let mine = before(old.row), hint = old.row == 0 ? 0 : cell(at: near).place.row, all = rows.indices.map(after)
        func nearest(_ found: [Int]) -> Int? { found.min { abs($0 - hint) < abs($1 - hint) } }
        // Rewritten, it's the nearest that's new. With none, it's gone.
        let others = Set(was.rows.indices.filter { $0 != old.row }.map(before))
        guard let row = nearest(all.indices.filter { all[$0] == mine }) ?? nearest(all.indices.filter { !others.contains(all[$0]) }) else { return nil }
        return column < columns ? Place(row, column) : nil
    }
}

/// Keeps a table whole while the text around it is edited as text.
public extension MarkdownTable {
    /// The edit to make instead of one that would run words into a table, or nil when there's no harm in it.
    /// - Parameter table: the table a place in the text is in, if it's in one.
    static func protecting(_ s: NSString, _ range: NSRange, _ new: String, table: (Int) -> NSRange?) -> TextEdit? {
        let end = NSMaxRange(range), eol = MarkdownEditing.lineEnding(s, at: range.location)
        // Its end or its start is in a table, as when a whole word before the cursor is deleted: the table's part stays.
        func lastLineEnd(_ t: NSRange) -> Int { t.location + s.substring(with: t).trimmingCharacters(in: .newlines).utf16.count }
        if range.length > 0 {
            var from = range.location, to = end
            // An empty line after it just goes.
            if let t = table(from), from > t.location, case let last = lastLineEnd(t), end > last, from < last || end < s.length && ![10, 13].contains(s.character(at: end)) { from = NSMaxRange(t) }
            if let t = table(to), range.location < t.location, to > t.location, to < lastLineEnd(t) { to = t.location }
            if from != range.location || to != end {
                let rest = NSRange(location: from, length: max(0, to - from))
                return protecting(s, rest, new, table: table) ?? TextEdit(rest, new, selection: NSRange(location: rest.location + new.utf16.count, length: 0))
            }
        }
        func isLineStart(_ at: Int) -> Bool { at == 0 || at <= s.length && [10, 13].contains(s.character(at: at - 1)) }
        // In a table, but not all of it: this belongs after it.
        if range.length == 0, let t = table(range.location) {
            // Pasted in front of the first line of the note.
            if new.last?.isNewline == true, range.location == t.location { return nil }
            let after = lastLineEnd(t)
            return TextEdit(NSRange(location: after, length: 0), eol + eol + new, selection: NSRange(location: after + 2 * eol.utf16.count + new.utf16.count, length: 0))
        }
        // Joining the line above to it would break its first row.
        if range.length > 0, end < s.length, let t = table(end), t.location == end, new.last?.isNewline != true, !(new.isEmpty && isLineStart(range.location)) {
            return TextEdit(range, new + eol, selection: NSRange(location: range.location + new.utf16.count, length: 0))
        }
        // Words on the line right under it would be another row to anything else that reads Markdown, and so would another table.
        if range.length == 0, !new.isEmpty, !new.hasPrefix("|") || MarkdownTable(new, at: 0) != nil, !new.allSatisfy(\.isNewline), range.location > 0, isLineStart(range.location),
           range.location == s.length || [10, 13].contains(s.character(at: range.location)), table(range.location - 1) != nil {
            return TextEdit(range, eol + new, selection: NSRange(location: range.location + eol.utf16.count + new.utf16.count, length: 0))
        }
        return nil
    }
}

private extension String {
    func replacingCharacters(_ range: NSRange, with new: String) -> String { (self as NSString).replacingCharacters(in: range, with: new) }
}
