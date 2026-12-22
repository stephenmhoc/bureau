import BureauKit
import SwiftUI

nonisolated extension NSAttributedString.Key {
    /// On a table row with a line under it: true for the headings' stronger one.
    static let noteTableLine = NSAttributedString.Key("bureau.noteTableLine")
    /// On the rows of a table set in columns.
    static let noteTable = NSAttributedString.Key("bureau.noteTable")
    /// On a row the text view draws itself, wrapped, since the table is too wide to be set with spacing alone.
    static let noteTableRow = NSAttributedString.Key("bureau.noteTableRow")
}

/// Sets Markdown tables in columns, over `NoteStyler`'s plain type. As everywhere, only attributes change. The pipes and
/// the row of dashes show, quietly, while the cursor is in the table, and the columns stay lined up as cells are typed in.
@MainActor
enum NoteTables {
    /// A table's lines, the second being its dashes, and what each of the others is made of: a pipe, then a cell up to the next.
    struct Table {
        var rows: [NSRange]
        var pieces: [[NSRange]]
    }

    /// - Parameters:
    ///   - range: where the text was just styled; every table it touches is set again, all of it.
    ///   - room: how wide the page is.
    ///   - tooWide: sets a table with more in it than fits across, or returns false to leave it as it was written.
    static func style(_ storage: NSTextStorage, around range: NSRange, active: NSRange?, styler: NoteStyler, room: CGFloat,
                      tooWide: (NSTextStorage, Table) -> Bool = { _, _ in false }) {
        let s = storage.string as NSString
        guard s.length > 0 else { return }
        // Asking whether a table is inside a code block reads the note up to there, so only if there are any.
        let hasCode = ["```", "~~~"].contains { s.range(of: $0, options: .literal).location != NSNotFound }
        storage.beginEditing()
        defer { storage.endEditing() }
        var at = s.lineRange(for: NSRange(location: min(range.location, s.length), length: 0)).location
        let end = min(s.length, NSMaxRange(range) + 1)
        while at < end {
            var line = s.lineRange(for: NSRange(location: at, length: 0))
            guard line.length > 0 else { return }
            guard isRow(s, line) else { at = NSMaxRange(line); continue }
            while line.location > 0 {
                let previous = s.lineRange(for: NSRange(location: line.location - 1, length: 0))
                guard isRow(s, previous) else { break }
                line = previous
            }
            var rows = [line]
            while NSMaxRange(rows[rows.count - 1]) < s.length {
                let next = s.lineRange(for: NSRange(location: NSMaxRange(rows[rows.count - 1]), length: 0))
                guard isRow(s, next) else { break }
                rows.append(next)
            }
            let whole = NSRange(location: rows[0].location, length: NSMaxRange(rows[rows.count - 1]) - rows[0].location)
            if !(hasCode && MarkdownEditing.isInCode(storage.string, at: rows[0].location)), set(storage, s, rows, active: active, size: styler.size, room: room, tooWide: tooWide) {
                storage.addAttribute(.noteTable, value: true, range: whole)
            } else {
                // No longer a table, or too wide now: back to plain type, all of it.
                var was = false
                storage.enumerateAttribute(.noteTable, in: whole) { value, _, _ in if value != nil { was = true } }
                if was { styler.style(storage, around: NSRange(location: whole.location, length: max(0, whole.length - 1)), active: active) }
            }
            at = NSMaxRange(whole)
        }
    }

    private static func isRow(_ s: NSString, _ line: NSRange) -> Bool {
        var i = line.location
        while i < NSMaxRange(line), s.character(at: i) == 32 || s.character(at: i) == 9 { i += 1 }
        return i < NSMaxRange(line) && s.character(at: i) == 124
    }

    /// Only pipes, dashes, colons and spaces, with a dash.
    private static func isDivider(_ s: NSString, _ line: NSRange) -> Bool {
        let text = s.substring(with: line)
        return text.contains("-") && text.allSatisfy { "|-:".contains($0) || $0.isWhitespace }
    }

    private static func set(_ storage: NSTextStorage, _ s: NSString, _ rows: [NSRange], active: NSRange?, size: CGFloat, room: CGFloat,
                            tooWide: (NSTextStorage, Table) -> Bool) -> Bool {
        guard rows.count >= 2, isDivider(s, rows[1]) else { return false }
        let whole = NSRange(location: rows[0].location, length: NSMaxRange(rows[rows.count - 1]) - rows[0].location)
        let isActive = active.map { $0.location < NSMaxRange(whole) && NSMaxRange($0) >= whole.location || (NSMaxRange(whole) == s.length && $0.location == s.length && !endsLine(s)) } ?? false
        let cell = PlatformFont.systemFont(ofSize: size * 0.8), heading = PlatformFont.systemFont(ofSize: size * 0.8, weight: .semibold), none = PlatformFont.systemFont(ofSize: 0.01)
        // Each row as the pieces its columns are made of: a pipe, then a cell up to the next.
        var pieces: [[NSRange]] = [], widths: [[CGFloat]] = [], columns: [CGFloat] = []
        for (n, row) in rows.enumerated() where n != 1 {
            var out: [NSRange] = [], start: Int?
            var i = row.location, contents = NSMaxRange(row)
            while contents > row.location, [10, 13].contains(s.character(at: contents - 1)) { contents -= 1 }
            while i < contents {
                let c = s.character(at: i)
                if c == 92 { i += 2; continue }
                if c == 124 {
                    if let start { out.append(NSRange(location: start, length: i - start)) }
                    start = i
                }
                i += 1
            }
            // The last pipe closes the row, unless there are words after it.
            if let start, contents - start > 1 { out.append(NSRange(location: start, length: contents - start)) }
            var w: [CGFloat] = []
            for (column, piece) in out.enumerated() {
                let text = s.substring(with: piece), font = n == 0 ? heading : cell
                let width = isActive ? (text as NSString).size(withAttributes: [.font: font]).width
                    : (text.dropFirst().trimmingCharacters(in: .whitespaces) as NSString).size(withAttributes: [.font: font]).width
                w.append(width)
                if column < columns.count { columns[column] = max(columns[column], width) } else { columns.append(width) }
            }
            pieces.append(out)
            widths.append(w)
        }
        let gap = size * 1.6, natural = columns.reduce(0, +) + gap * CGFloat(columns.count - 1)
        guard !columns.isEmpty else { return false }
        storage.removeAttribute(.noteTableRow, range: whole)
        guard natural <= room else { return tooWide(storage, Table(rows: rows, pieces: pieces)) }
        // Room to spare goes between the columns, as far as is still easy to read across.
        let extra = columns.count > 1 ? min(size * 3, (room - natural) / CGFloat(columns.count)) : 0
        let quiet = PlatformColor(Palette.checkBorder), ink = PlatformColor(Palette.ink), muted = PlatformColor(Palette.muted)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = size * 0.62
        paragraph.lineBreakMode = .byClipping
        var n = 0
        for (index, row) in rows.enumerated() {
            if index == 1 {
                let p = NSMutableParagraphStyle()
                if isActive { p.lineSpacing = size * 0.3 } else { p.maximumLineHeight = 1; p.lineBreakMode = .byClipping }
                storage.addAttributes([.font: isActive ? cell : none, .foregroundColor: isActive ? quiet : PlatformColor.clear, .paragraphStyle: p], range: row)
                continue
            }
            storage.addAttributes([.font: index == 0 ? heading : cell, .foregroundColor: index == 0 ? muted : ink, .paragraphStyle: paragraph], range: row)
            if index < rows.count - 1 { storage.addAttribute(.noteTableLine, value: index == 0, range: row) } else { storage.removeAttribute(.noteTableLine, range: row) }
            for (column, piece) in pieces[n].enumerated() {
                let end = NSMaxRange(piece)
                if isActive {
                    storage.addAttribute(.foregroundColor, value: quiet, range: NSRange(location: piece.location, length: 1))
                } else {
                    // The pipe and the spaces around the words take no room, but the last character carries the column's.
                    var from = piece.location + 1, to = end
                    while from < end, s.character(at: from) == 32 { from += 1 }
                    while to > from, s.character(at: to - 1) == 32 { to -= 1 }
                    for r in [NSRange(location: piece.location, length: from - piece.location), NSRange(location: to, length: end - to)] where r.length > 0 {
                        storage.addAttributes([.font: none, .foregroundColor: PlatformColor.clear], range: r)
                    }
                }
                storage.addAttribute(.kern, value: columns[column] - widths[n][column] + gap + extra, range: NSRange(location: end - 1, length: 1))
            }
            if let last = pieces[n].last, NSMaxRange(last) < NSMaxRange(row), s.character(at: NSMaxRange(last)) == 124 {
                storage.addAttributes(isActive ? [.foregroundColor: quiet] : [.font: none, .foregroundColor: PlatformColor.clear], range: NSRange(location: NSMaxRange(last), length: 1))
            }
            n += 1
        }
        return true
    }

    private static func endsLine(_ s: NSString) -> Bool { s.length > 0 && [10, 13].contains(s.character(at: s.length - 1)) }
}
