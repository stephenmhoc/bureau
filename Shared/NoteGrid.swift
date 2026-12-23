import BureauCore
import BureauKit
import SwiftUI

/// A table as it's drawn: columns sized to what's in them and to the page, and rows as tall as their longest cell. It's the same
/// object for as long as the table is there, so that a change to one cell leaves the other rows' layout alone.
///
/// Everything here is in points from the top left of the table's first line.
@MainActor
final class NoteGrid {
    typealias Place = MarkdownTable.Place

    private(set) var table = MarkdownTable("|  |\n|---|", at: 0)!
    private(set) var room: CGFloat = 0
    private(set) var size: CGFloat = 0
    /// Each column's left edge, and the last one's right.
    private(set) var edges: [CGFloat] = [0]
    /// Each row's top, and the last one's bottom.
    private(set) var tops: [CGFloat] = [0]
    private(set) var styler = NoteStyler(size: 15, isCell: true)
    private var isNight = false
    /// On paper there's no scrolling: too many columns are squeezed.
    private var fits = false

    /// The cell being written in, which a text view covers, and its words as they are there.
    var open: (place: Place, words: NSAttributedString)?
    /// The cell something was found in.
    var found: Place?
    /// How far a table that's wider than the page is scrolled.
    var scroll: CGFloat = 0 { didSet { scroll = min(max(0, scroll), overflow) } }

    var width: CGFloat { edges[edges.count - 1] }
    var height: CGFloat { tops[tops.count - 1] + margin }
    var overflow: CGFloat { max(0, width - room) }

    /// Above and below the table, and inside a cell.
    private var margin: CGFloat { (size * 0.5).rounded() }
    var padding: CGSize { CGSize(width: (size * 0.55).rounded(), height: (size * 0.42).rounded()) }

    // MARK: Layout

    func set(_ table: MarkdownTable, size: CGFloat, room: CGFloat, isNight: Bool, fits: Bool = false) {
        if size != self.size || self.size == 0 { styler = NoteStyler(size: (size * 0.88).rounded(), isCell: true) }
        (self.table, self.size, self.room, self.isNight, self.fits) = (table, size, room.rounded(.down), isNight, fits)
        // Its cell went, and whoever has it open will hear.
        if let open, !has(open.place) { self.open = nil }
        if let found, !has(found) { self.found = nil }
        layOut()
    }

    func has(_ p: Place) -> Bool { table.has(p) }

    func layOut() {
        let em = styler.size, count = table.columns, pad = padding
        var natural = [CGFloat](repeating: 0, count: count), least = natural
        measure()
        var cells = measured?.cells ?? []
        // The Markdown that shows while a cell is written in doesn't push its column about.
        let shown = open.map { open in
            cells[open.place.row][open.place.column] = closed(open.place, open.words.string)
            return Cell(open.words)
        }
        for row in cells {
            for (i, c) in row.enumerated() { (natural[i], least[i]) = (max(natural[i], c.natural), max(least[i], c.least)) }
        }
        if let open, let shown { cells[open.place.row][open.place.column] = shown }
        // Wide enough for its longest word, within reason, and not a sliver if there's more than a word in it.
        least = zip(natural, least).map { max(em * 2, min($1, em * 14), min($0, em * 5.5)) }
        natural = zip(natural, least).map(max)
        let space = room - 2 * pad.width * CGFloat(count) - 1
        let widths: [CGFloat]
        if natural.reduce(0, +) <= space {
            // The narrower ones share what's left, so an empty table is even and typing hardly moves anything.
            widths = Self.level(space) { l in natural.map { max($0, l) } }
        } else if least.reduce(0, +) <= space {
            widths = Self.level(space) { l in zip(natural, least).map { max($1, min($0, l)) } }
        } else if fits {
            let sum = least.reduce(0, +)
            widths = least.map { max(1, $0 * space / sum) }
        } else {
            widths = zip(natural, least).map { max($1, min($0, em * 15)) }
        }
        edges = [0]
        for w in widths { edges.append(edges[edges.count - 1] + w.rounded(.down) + 2 * pad.width) }
        // Rounding leaves a point or two.
        if edges[count] < room, room - edges[count] < CGFloat(count) + 2 { edges[count] = room }
        tops = [margin]
        for (r, row) in cells.enumerated() {
            let tall = row.enumerated().map { $1.height(edges[$0 + 1] - edges[$0] - 2 * pad.width) }.max() ?? 0
            tops.append(tops[r] + max(tall, lineHeight) + 2 * pad.height)
        }
        scroll = min(scroll, overflow)
    }

    /// The level at which some widths add up to the space there is.
    private static func level(_ space: CGFloat, _ widths: (CGFloat) -> [CGFloat]) -> [CGFloat] {
        var low: CGFloat = 0, high = max(space, 1)
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if widths(middle).reduce(0, +) > space { high = middle } else { low = middle }
        }
        return widths(low)
    }

    private var lineHeight: CGFloat {
        let font = styler.body
        #if os(macOS)
        return ceil(font.ascender - font.descender + font.leading)
        #else
        return ceil(font.lineHeight)
        #endif
    }

    /// How tall the text's line for a row is. The dashes' is as low as one can be, and the header's gives that up.
    func lineHeight(_ row: Int?) -> CGFloat {
        guard let row else { return 1 }
        return tops[row + 1] - (row == 0 ? 1 : tops[row]) + (row == table.rowCount - 1 ? margin : 0)
    }

    /// Where a row's line starts.
    func lineTop(_ row: Int) -> CGFloat { row == 0 ? 0 : tops[row] }

    /// A cell with its padding, not scrolled.
    func frame(_ p: Place) -> CGRect {
        CGRect(x: edges[p.column], y: tops[p.row], width: edges[p.column + 1] - edges[p.column], height: tops[p.row + 1] - tops[p.row])
    }

    private func words(_ p: Place) -> CGRect { frame(p).insetBy(dx: padding.width, dy: padding.height) }

    // MARK: Cells

    /// Some words as they're set in a cell. Kept, since measuring them is slow and only one cell changes at a time.
    private final class Cell {
        let text: NSAttributedString
        let natural: CGFloat, least: CGFloat
        /// With all the room it wants.
        private let whole: CGFloat
        private var last: (width: CGFloat, height: CGFloat)?

        init(_ text: NSAttributedString) {
            self.text = text
            let size = text.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), options: NoteGrid.options, context: nil).size
            (natural, whole) = (ceil(size.width) + 1, ceil(size.height))
            // The widest word is one of the longest.
            var words: [NSRange] = []
            let s = text.string as NSString
            s.enumerateSubstrings(in: NSRange(location: 0, length: s.length), options: .byComposedCharacterSequences) { c, r, _, _ in
                if c?.first?.isWhitespace != false { return }
                if let w = words.last, NSMaxRange(w) == r.location { words[words.count - 1].length += r.length } else { words.append(r) }
            }
            least = words.sorted { $0.length > $1.length }.prefix(3).map { ceil(text.attributedSubstring(from: $0).size().width) + 1 }.max() ?? 0
        }

        func height(_ width: CGFloat) -> CGFloat {
            if let last, last.width == width { return last.height }
            // Nearly every cell, whose column may be a point wider or narrower at each key.
            var h = width >= natural ? whole : ceil(text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: NoteGrid.options, context: nil).height)
            // A line break at the end starts a line that nothing is on yet.
            if text.string.last?.isNewline == true { h += ceil(NSAttributedString(string: " ", attributes: text.attributes(at: text.length - 1, effectiveRange: nil)).size().height) }
            last = (width, h)
            return h
        }
    }

    private struct Key: Hashable { var text: String, heading: Bool, alignment: NSTextAlignment, size: CGFloat, isNight: Bool }
    /// The last few thousand that were measured, and those before them, which go when there are as many again.
    private static var cells: [Key: Cell] = [:], older: [Key: Cell] = [:]
    /// Nothing of a note's stays here once it's been disconnected.
    static func forget() { (cells, older) = ([:], [:]) }
    static var isEmpty: Bool { cells.isEmpty && older.isEmpty }

    /// Every cell as it is when it isn't written in, and what that was for. A key changes one row, and the others are only taken over.
    private var measured: (cells: [[Cell]], table: MarkdownTable, size: CGFloat, isNight: Bool)?

    private func measure() {
        let was = measured.flatMap { m in m.size == styler.size && m.isNight == isNight && m.table.columns == table.columns && (0..<table.columns).allSatisfy { m.table.alignment($0) == table.alignment($0) } ? m : nil }
        let moved = table.rowCount - (was?.table.rowCount ?? 0)
        measured = ((0..<table.rowCount).map { row in
            if let was {
                // One that comes after rows put in or taken out is that much further on. The header's type is its own.
                for old in moved == 0 ? [row] : [row, row - moved] where was.cells.indices.contains(old) && (old == 0) == (row == 0) && table.isSameRow(row, as: was.table, old) { return was.cells[old] }
            }
            return (0..<table.columns).map { closed(Place(row, $0), table.text(row, $0)) }
        }, table, styler.size, isNight)
    }

    #if os(macOS)
    nonisolated static let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    #else
    nonisolated static let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    #endif

    private func cell(_ p: Place) -> Cell {
        if let open, open.place == p { return Cell(open.words) }
        if let measured, measured.cells.indices.contains(p.row) { return measured.cells[p.row][p.column] }
        return closed(p, table.text(p))
    }

    private func closed(_ p: Place, _ words: String) -> Cell {
        // An image with no words of its own has to say something.
        let text = words.replacingOccurrences(of: "![](" + AttachmentLink.prefix, with: "![Image](" + AttachmentLink.prefix)
        let key = Key(text: text, heading: p.row == 0, alignment: alignment(p.column), size: styler.size, isNight: isNight)
        if let known = Self.cells[key] { return known }
        if Self.cells.count > 8000 { (Self.older, Self.cells) = (Self.cells, [:]) }
        let made = Self.older[key] ?? Cell(styled(text, p))
        Self.cells[key] = made
        return made
    }

    func alignment(_ column: Int) -> NSTextAlignment {
        switch table.alignment(column) { case .automatic: .natural; case .left: .left; case .center: .center; case .right: .right }
    }

    /// - Parameter active: the selection, while the cell is written in.
    func styled(_ text: String, _ p: Place, active: NSRange? = nil) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text)
        style(out, p, active: active)
        return out
    }

    func style(_ text: NSMutableAttributedString, _ p: Place, active: NSRange?) {
        styler.styleCell(text, heading: p.row == 0, alignment: alignment(p.column), active: active)
        #if os(macOS)
        guard isNight else { return }
        let ink = NSColor(Palette.ink), whole = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.foregroundColor, in: whole) { value, r, _ in
            if value as? NSColor == ink { text.addAttribute(.foregroundColor, value: NSColor(p.row == 0 ? .white : NightStyle.text), range: r) }
        }
        #endif
    }

    // MARK: Points

    /// The cell nearest a point, scrolled as it is.
    func place(at point: CGPoint) -> Place {
        let x = point.x + scroll
        return Place(max(0, (tops.dropLast().lastIndex { $0 <= point.y }) ?? 0), max(0, (edges.dropLast().lastIndex { $0 <= x }) ?? 0))
    }

    /// Scrolls a table that's wider than the page to a cell.
    func reveal(_ p: Place) {
        guard overflow > 0, has(p) else { return }
        let f = frame(p)
        if f.minX < scroll || f.maxX > scroll + room { scroll = min(f.minX, f.maxX - room / 2) }
    }

    func contains(_ point: CGPoint) -> Bool { point.x >= 0 && point.x < min(room, width - scroll) && point.y >= tops[0] && point.y < tops[tops.count - 1] }

    /// The letter in a cell nearest a point.
    func offset(at point: CGPoint, in p: Place, edge: Bool = true) -> Int {
        let text = cell(p).text, box = words(p)
        guard text.length > 0 else { return 0 }
        let storage = NSTextStorage(attributedString: text), manager = NSLayoutManager(), container = NSTextContainer(size: CGSize(width: box.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        var part: CGFloat = 0
        let i = manager.characterIndex(for: CGPoint(x: point.x + scroll - box.minX, y: point.y - box.minY), in: container, fractionOfDistanceBetweenInsertionPoints: &part)
        return min(i + (edge && part > 0.5 ? (text.string as NSString).rangeOfComposedCharacterSequence(at: min(i, text.length - 1)).length : 0), table.text(p).utf16.count)
    }

    /// The offset in a cell under or over a place across it, on its first or its last line.
    func offset(x: CGFloat, in p: Place, onLastLine: Bool) -> Int {
        let box = words(p)
        return offset(at: CGPoint(x: box.minX - scroll + x, y: onLastLine ? box.minY + cell(p).height(box.width) - 2 : box.minY + 2), in: p)
    }

    /// Where a link under a point goes.
    func link(at point: CGPoint) -> String? {
        guard contains(point) else { return nil }
        let p = place(at: point), text = cell(p).text, box = words(p).offsetBy(dx: -scroll, dy: 0)
        guard text.length > 0, box.insetBy(dx: -2, dy: -2).contains(point), point.y <= box.minY + cell(p).height(box.width) else { return nil }
        let i = min(offset(at: point, in: p, edge: false), text.length - 1)
        guard let link = text.attribute(.noteLink, at: i, effectiveRange: nil) as? String else { return nil }
        // Not from the empty end of its line.
        let to = text.attributedSubstring(from: NSRange(location: 0, length: text.length)).size().width
        return text.string.contains(where: \.isNewline) || cell(p).height(box.width) > lineHeight * 1.5 || alignment(p.column) != .natural || point.x <= box.minX + to + 2 ? link : nil
    }

    // MARK: Drawing

    private nonisolated static let radius: CGFloat = 6

    /// Draws a row, its line starting at a point.
    /// - Parameters:
    ///   - isWhole: all of its width, for a view that scrolls by itself.
    ///   - selection: its colour, when all of the table is selected as part of the text.
    ///   - tint: behind a cell.
    func draw(_ row: Int, at point: CGPoint, in context: CGContext, isWhole: Bool = false, selection: CGColor? = nil, tint: (Place) -> CGColor? = { _ in nil }) {
        guard row < table.rowCount else { return }
        let top = tops[row], bottom = tops[row + 1], isFirst = row == 0, isLast = row == table.rowCount - 1
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: point.x, y: point.y - lineTop(row))
        context.clip(to: CGRect(x: 0, y: top - 1, width: (isWhole ? width : min(room, width)) + 0.5, height: bottom - top + 2))
        if !isWhole { context.translateBy(x: -scroll, y: 0) }
        let body = CGRect(x: 0.5, y: top + 0.5, width: width - 1, height: bottom - top)
        // The outline, of which each row has its part.
        let r = min(Self.radius, body.height / 2), outline = CGMutablePath()
        outline.move(to: CGPoint(x: body.minX, y: body.maxY - (isLast ? r : 0)))
        if isFirst {
            outline.addArc(tangent1End: CGPoint(x: body.minX, y: body.minY), tangent2End: CGPoint(x: body.midX, y: body.minY), radius: r)
            outline.addArc(tangent1End: CGPoint(x: body.maxX, y: body.minY), tangent2End: CGPoint(x: body.maxX, y: body.maxY), radius: r)
        } else {
            outline.addLine(to: CGPoint(x: body.minX, y: body.minY))
            outline.addLine(to: CGPoint(x: body.maxX, y: body.minY))
        }
        if isLast {
            outline.addArc(tangent1End: CGPoint(x: body.maxX, y: body.maxY), tangent2End: CGPoint(x: body.midX, y: body.maxY), radius: r)
            outline.addArc(tangent1End: CGPoint(x: body.minX, y: body.maxY), tangent2End: CGPoint(x: body.minX, y: body.minY), radius: r)
        } else { outline.addLine(to: CGPoint(x: body.maxX, y: body.maxY)) }
        context.saveGState()
        context.addPath(outline)
        context.clip()
        if isFirst {
            context.setFillColor(PlatformColor(Palette.pill.opacity(0.55)).cgColor)
            context.fill(body)
        }
        for column in 0..<table.columns {
            let p = Place(row, column), box = frame(p)
            if let color = tint(p) { context.setFillColor(color); context.fill(box) }
            if found == p { context.setFillColor(PlatformColor(Palette.star.opacity(0.3)).cgColor); context.fill(box) }
            if open?.place == p { context.setFillColor(PlatformColor(Palette.pane.opacity(isNight ? 0.06 : 1)).cgColor); context.fill(box) }
        }
        if let selection {
            context.setFillColor(selection)
            context.fill(body)
        }
        context.restoreGState()
        context.setLineWidth(1)
        context.setStrokeColor(PlatformColor(Palette.checkBorder.opacity(0.55)).cgColor)
        for x in edges.dropFirst().dropLast() {
            context.move(to: CGPoint(x: x + 0.5, y: top))
            context.addLine(to: CGPoint(x: x + 0.5, y: bottom))
        }
        context.strokePath()
        context.addPath(outline)
        context.strokePath()
        for column in 0..<table.columns {
            let p = Place(row, column)
            if open?.place == p { continue }
            cell(p).text.draw(with: words(p), options: Self.options, context: nil)
        }
        if let open, open.place.row == row {
            context.setStrokeColor(PlatformColor(Palette.blue).cgColor)
            context.setLineWidth(2)
            context.addPath(CGPath(roundedRect: frame(open.place).offsetBy(dx: 0.5, dy: 0.5).insetBy(dx: 0.5, dy: 0.5), cornerWidth: 3, cornerHeight: 3, transform: nil))
            context.strokePath()
        }
    }

    /// Where a table that's wider than the page is in it, under its last row.
    func drawScroller(at point: CGPoint, in context: CGContext) {
        guard overflow > 0 else { return }
        let long = max(30, room * room / width), x = (room - long) * scroll / overflow
        context.setFillColor(PlatformColor(Palette.checkBorder.opacity(0.7)).cgColor)
        context.addPath(CGPath(roundedRect: CGRect(x: point.x + x, y: point.y + tops[tops.count - 1] + 4, width: long, height: 3), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
        context.fillPath()
    }

    // MARK: Read out

    /// What a cell is, for someone who can't see where it is.
    func label(_ p: Place) -> String {
        let heading = Note.plainText(table.text(0, p.column)) ?? "", place = "Row \(p.row + 1), Column \(p.column + 1)"
        return p.row == 0 ? "Heading, Column \(p.column + 1)" : heading.isEmpty ? place : "\(heading), \(place)"
    }

    func value(_ p: Place) -> String {
        let text = table.text(p)
        return text.isEmpty ? "Empty" : text.split(whereSeparator: \.isNewline).map { Note.plainText(String($0)) ?? String($0) }.joined(separator: ", ")
    }
}
