import BureauKit
import SwiftUI
import UIKit

/// A row of a table that's too wide for the page, as it's drawn: its cells wrapped in columns or, when even their words don't
/// fit side by side, one under another, each after its column's heading. Its Markdown is still there, taking no room, and the
/// row being edited shows that instead.
nonisolated final class NoteTableRow: NSObject, @unchecked Sendable {
    struct Cell {
        var text: NSAttributedString
        var frame: CGRect
        /// Where its words are in the row, and how many letters come before them in `text`.
        var range: NSRange
        var lead = 0
    }

    private let cells: [Cell]

    private init(_ cells: [Cell]) { self.cells = cells }

    private static let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    func draw(at point: CGPoint) {
        for c in cells { c.text.draw(with: c.frame.offsetBy(dx: point.x, dy: point.y), options: Self.options, context: nil) }
    }

    /// The letter nearest a point, counted from the row's start.
    @MainActor func character(at point: CGPoint) -> Int {
        func distance(_ c: Cell) -> CGFloat {
            let dx = max(c.frame.minX - point.x, 0, point.x - c.frame.maxX), dy = max(c.frame.minY - point.y, 0, point.y - c.frame.maxY)
            return dx * dx + dy * dy
        }
        guard let c = cells.min(by: { distance($0) < distance($1) }) else { return 0 }
        guard c.text.length > 0 else { return c.range.location }
        let storage = NSTextStorage(attributedString: c.text), manager = NSLayoutManager(), container = NSTextContainer(size: CGSize(width: c.frame.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        var part: CGFloat = 0
        let i = manager.characterIndex(for: CGPoint(x: point.x - c.frame.minX, y: point.y - c.frame.minY), in: container, fractionOfDistanceBetweenInsertionPoints: &part)
        return c.range.location + min(max(0, i + (part > 0.5 ? 1 : 0) - c.lead), c.range.length)
    }

    /// Sets a table to the page: every row drawn, but for those the selection is in.
    @MainActor static func set(_ storage: NSTextStorage, _ table: NoteTables.Table, active: NSRange?, size: CGFloat, room: CGFloat) -> Bool {
        let s = storage.string as NSString, none = UIFont.systemFont(ofSize: 0.01)
        let cell = UIFont.systemFont(ofSize: size * 0.8), heading = UIFont.systemFont(ofSize: size * 0.8, weight: .semibold)
        let ink = UIColor(Palette.ink), muted = UIColor(Palette.muted), quiet = UIColor(Palette.checkBorder)
        let wrapping = NSMutableParagraphStyle()
        wrapping.lineSpacing = size * 0.1
        func words(_ piece: NSRange) -> NSRange {
            var from = piece.location + 1, to = NSMaxRange(piece)
            while from < to, s.character(at: from) == 32 { from += 1 }
            while to > from, s.character(at: to - 1) == 32 { to -= 1 }
            return NSRange(location: from, length: to - from)
        }
        func type(_ text: String, _ font: UIFont, _ color: UIColor) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: wrapping])
        }
        let lines = table.pieces.map { $0.map(words) }
        let texts = lines.enumerated().map { n, row in row.map { type(s.substring(with: $0), n == 0 ? heading : cell, n == 0 ? muted : ink) } }

        // As wide as the words need if that fits, and at least as wide as the longest word.
        let count = texts.map(\.count).max() ?? 0, gap = size * 0.9, space = room - gap * CGFloat(count - 1)
        var natural = [CGFloat](repeating: 0, count: count), least = natural
        for row in texts {
            for (i, t) in row.enumerated() {
                natural[i] = max(natural[i], ceil(t.size().width) + 1)
                for word in t.string.split(separator: " ") { least[i] = max(least[i], ceil((String(word) as NSString).size(withAttributes: t.attributes(at: 0, effectiveRange: nil)).width) + 1) }
            }
        }
        let total = least.reduce(0, +), wanted = natural.reduce(0, +) - total
        let isStacked = total > space
        let widths = zip(least, natural).map { $0 + (wanted > 0 ? min(1, (space - total) / wanted) * ($1 - $0) : 0) }

        let pad = size * 0.4
        var n = 0
        for (index, row) in table.rows.enumerated() {
            let isActive = active.map { $0.location < NSMaxRange(row) && NSMaxRange($0) >= row.location || (NSMaxRange(row) == s.length && $0.location == s.length && ![10, 13].contains(s.character(at: s.length - 1))) } ?? false
            defer { if index != 1 { n += 1 } }
            if isActive {
                let p = NSMutableParagraphStyle()
                (p.lineSpacing, p.paragraphSpacingBefore, p.paragraphSpacing) = (size * 0.2, pad, pad)
                storage.setAttributes([.font: index == 0 ? heading : cell, .foregroundColor: index == 1 ? quiet : ink, .paragraphStyle: p], range: row)
                if index != 1 {
                    for i in row.location..<NSMaxRange(row) where s.character(at: i) == 124 { storage.addAttribute(.foregroundColor, value: quiet, range: NSRange(location: i, length: 1)) }
                }
            } else {
                var cells: [Cell] = [], height: CGFloat = 1
                if index != 1, !(isStacked && index == 0) {
                    var x: CGFloat = 0, y = pad
                    for (i, text) in texts[n].enumerated() {
                        var c = Cell(text: text, frame: .zero, range: NSRange(location: lines[n][i].location - row.location, length: lines[n][i].length))
                        if isStacked {
                            // The first says what the row is about.
                            let whole = NSMutableAttributedString(attributedString: i == 0 ? type(text.string, heading, ink) : text)
                            if i > 0, i < texts[0].count, texts[0][i].length > 0 {
                                whole.insert(type("\u{2002}", cell, muted), at: 0)
                                whole.insert(texts[0][i], at: 0)
                                c.lead = texts[0][i].length + 1
                            }
                            c.text = whole
                        }
                        let width = isStacked ? room : widths[i]
                        let tall = ceil(c.text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: options, context: nil).height)
                        c.frame = CGRect(x: x, y: y, width: width, height: tall)
                        cells.append(c)
                        if isStacked { y += tall + size * 0.15 } else { x += width + gap }
                        height = max(height, c.frame.maxY + pad)
                    }
                }
                let p = NSMutableParagraphStyle()
                (p.minimumLineHeight, p.maximumLineHeight, p.lineBreakMode) = (height, height, .byClipping)
                storage.setAttributes([.font: none, .foregroundColor: UIColor.clear, .paragraphStyle: p, .noteTableRow: NoteTableRow(cells)], range: row)
            }
            // Under every row but the last, and more strongly under the headings.
            if index != 1, index < table.rows.count - 1, isActive || !(isStacked && index == 0) { storage.addAttribute(.noteTableLine, value: index == 0, range: row) }
        }
        return true
    }
}
