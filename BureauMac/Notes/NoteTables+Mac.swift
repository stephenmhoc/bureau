import AppKit
import BureauCore
import BureauKit

/// Whether a scroll that began over a table moves it sideways, until the fingers are lifted.
enum NoteTableScroll { case undecided, page, table(NoteGrid) }

/// A table under a point.
struct NoteTableHit {
    var grid: NoteGrid
    /// Where the table starts in the text.
    var location: Int
    /// From the grid's top left.
    var point: NSPoint
}

// MARK: The cell's place in the page

extension NoteEditor: NoteTableHost {
    var tableText: NSTextStorage { page.textStorage! }
    var cellField: any NoteCellField { page.cell }
    var canEditTables: Bool { isEditable }

    func placeCell(revealing: Bool) { page.placeCell(revealing: revealing) }
    func focusCell() { if page.window?.firstResponder !== page.cell { page.window?.makeFirstResponder(page.cell) } }
    func removeCell() { page.removeCell(); tableClosed() }

    func leaveTable(selecting range: NSRange) {
        let length = tableText.length, range = NSMaxRange(range) <= length ? range : NSRange(location: length, length: 0)
        page.setSelectedRange(range)
        page.focusWhenReady()
        page.scrollRangeToVisible(range)
    }

    func location(besideTable range: NSRange, above: Bool, x: CGFloat) -> Int {
        guard let storage = page.textStorage, let container = page.textContainer else { return range.location }
        var start = 0, contents = 0
        storage.mutableString.getLineStart(&start, end: nil, contentsEnd: &contents, for: NSRange(location: above ? range.location - 1 : NSMaxRange(range), length: 0))
        guard contents > start else { return start }
        // On the nearest of the lines it wraps to.
        let line = page.marks.lineFragmentRect(forGlyphAt: page.marks.glyphIndexForCharacter(at: above ? contents - 1 : start), effectiveRange: nil)
        var part: CGFloat = 0
        let i = page.marks.characterIndex(for: NSPoint(x: x, y: line.midY), in: container, fractionOfDistanceBetweenInsertionPoints: &part)
        return min(max(start, part > 0.5 ? NSMaxRange(storage.mutableString.rangeOfComposedCharacterSequence(at: min(i, contents - 1))) : i), contents)
    }

    var textSelection: NSRange { page.selectedRange() }
    func leaveTableAtTop() { page.title.focusAtEnd() }
}

extension NoteTextView {
    /// The page or a cell in it has the keyboard.
    var isWriting: Bool { window?.firstResponder === self || window?.firstResponder === cell }

    private func origin(ofTableAt location: Int) -> NSPoint? {
        marks.tableTop(at: location).map { NSPoint(x: textContainerOrigin.x, y: textContainerOrigin.y + $0) }
    }

    func placeCell(revealing: Bool) {
        guard let tables = editor?.tables, let place = tables.place, let grid = tables.grid, let origin = origin(ofTableAt: tables.location) else { return }
        let frame = grid.frame(place)
        if revealing {
            // Sideways first, then the page.
            if frame.minX < grid.scroll { grid.scroll = frame.minX } else if frame.maxX > grid.scroll + grid.room { grid.scroll = min(frame.minX, frame.maxX - grid.room) }
        }
        let visible = NSRect(x: origin.x, y: origin.y + frame.minY + 1, width: min(grid.room, grid.width), height: frame.height - 1)
        cell.place(frame: visible, x: frame.minX - grid.scroll, width: frame.width, padding: grid.padding)
        for handle in tableHandles {
            handle.place(row: NSRect(x: origin.x - 17, y: origin.y + frame.minY, width: 14, height: frame.height),
                         column: NSRect(x: origin.x + frame.minX - grid.scroll, y: origin.y + grid.tops[0] - 11, width: frame.width, height: 10), within: visible)
        }
        if revealing { cell.reveal() }
    }

    func removeCell() {
        cell.remove()
        for handle in tableHandles { handle.removeFromSuperview() }
        needsDisplay = true
    }

    override func viewWillDraw() {
        // Pictures arriving and text laid out since can have moved it.
        if editor?.tables.isOpen == true { placeCell(revealing: false) }
        super.viewWillDraw()
    }

    // MARK: Around tables

    /// All of the table at a place, without its last line's ending, to select it.
    func table(beside location: Int) -> NSRange? {
        guard let storage = textStorage, let (range, grid) = NoteTables.table(at: location, in: storage) else { return nil }
        return NSRange(location: range.location, length: grid.table.contents.length)
    }

    /// Return after dashes typed by hand makes the table, with a row to go on in.
    func finishDashes() -> Bool {
        guard let editor, let storage = textStorage, case let at = selectedRange().location, NoteTables.table(at: at, in: storage) == nil,
              let t = MarkdownTable(storage.mutableString, at: at), at == NSMaxRange(t.line(nil)), t.rowCount == 1, var edit = t.insertingRow(at: 1),
              let new = t.applying(edit, to: storage.mutableString) else { return false }
        edit.selection = NSRange(location: new.range(1, 0).location, length: 0)
        editor.apply(edit, name: "Insert Table")
        return true
    }

    func isTableSelected(_ hit: NoteTableHit) -> Bool { selectedRange().length > 0 && NSLocationInRange(hit.location, selectedRange()) }

    // MARK: The mouse

    /// The table under a point, or beside it on one of its rows.
    func tableHit(at point: NSPoint) -> NoteTableHit? {
        guard !hidesText, let textContainer, let storage = textStorage, storage.length > 0, marks.numberOfGlyphs > 0 else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = marks.glyphIndex(for: p, in: textContainer), line = marks.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        guard line.minY <= p.y, p.y < line.maxY, let (range, grid) = NoteTables.table(at: min(marks.characterIndexForGlyph(at: glyph), storage.length - 1), in: storage),
              let top = marks.tableTop(at: range.location) else { return nil }
        return NoteTableHit(grid: grid, location: range.location, point: NSPoint(x: p.x, y: p.y - top))
    }

    /// Returns true when the click was in a table, which it starts writing in.
    func clickTable(_ event: NSEvent, at point: NSPoint) -> Bool {
        guard let hit = tableHit(at: point), !event.modifierFlags.contains(.shift) else { return false }
        if event.clickCount == 1, let link = hit.grid.link(at: hit.point), event.modifierFlags.contains(.command) || !isEditable || !isWriting {
            openTableLink(link, inNewWindow: event.modifierFlags.contains(.command))
            return true
        }
        guard isEditable, let editor else { return false }
        let scroll = hit.grid.scroll
        editor.tables.open(hit.grid.place(at: hit.point), at: hit.location, .point(hit.point))
        // Dragging and double-clicking go on in the cell, unless it has moved from under the pointer to be seen whole.
        if window?.firstResponder === cell, hit.grid.scroll == scroll, hit.grid.contains(hit.point) { cell.mouseDown(with: event) }
        return true
    }

    /// Where a link goes, or an image or file of the note's.
    func openTableLink(_ link: String, inNewWindow: Bool = false) {
        if let id = AttachmentLink.ids(in: link).first { quickLook(NoteFileSpot(id: id, words: "", isImage: false, range: NSRange(), rect: .zero)) }
        else if let url = NoteLinks.url(link) { editor?.linking.follow(url, inNewWindow: inNewWindow) }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || event.phase == .mayBegin || event.phase == [] && event.momentumPhase == [] { scrolling = .undecided }
        if case .undecided = scrolling, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            let grid = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? tableHit(at: convert(event.locationInWindow, from: nil))?.grid : nil
            scrolling = grid.flatMap { $0.overflow > 0 ? .table($0) : nil } ?? .page
        }
        guard case .table(let grid) = scrolling else { return super.scrollWheel(with: event) }
        grid.scroll -= event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1 : 12)
        needsDisplay = true
        placeCell(revealing: false)
    }

    // MARK: VoiceOver

    /// The text without the tables' Markdown, whose cells are read from the grid. As long as it was, so that places in it stay right.
    private func spoken(_ range: NSRange) -> NSAttributedString? {
        guard let storage = textStorage, NSMaxRange(range) <= storage.length else { return nil }
        let out = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        out.enumerateAttribute(.noteTable, in: NSRange(location: 0, length: out.length)) { value, r, _ in
            if value != nil { out.mutableString.replaceOccurrences(of: "[^\\r\\n]", with: " ", options: .regularExpression, range: r) }
        }
        return out
    }

    override func accessibilityValue() -> String? { hidesText ? "" : spoken(NSRange(location: 0, length: textStorage?.length ?? 0))?.string ?? super.accessibilityValue() }
    override func accessibilityString(for range: NSRange) -> String? { hidesText ? nil : spoken(range)?.string }
    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        if hidesText { return nil }
        let isInTable = textStorage.map { s in NSMaxRange(range) <= s.length && (0..<range.length).contains { s.attribute(.noteTable, at: range.location + $0, effectiveRange: nil) != nil } } ?? false
        return isInTable ? spoken(range) : super.accessibilityAttributedString(for: range)
    }

    /// The tables on screen, cell by cell, which are only drawn.
    func tableElements() -> [Any] {
        guard window != nil, let textContainer, let storage = textStorage, storage.length > 0 else { return [] }
        let glyphs = marks.glyphRange(forBoundingRectWithoutAdditionalLayout: visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y), in: textContainer)
        let shown = NSIntersectionRange(marks.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), NSRange(location: 0, length: storage.length))
        var groups: [NSAccessibilityElement] = [], last: NoteGrid?, cells: [Any] = []
        storage.enumerateAttribute(.noteTable, in: shown) { value, range, _ in
            guard let row = value as? NoteTableRow, let index = row.index, let (table, grid) = NoteTables.table(at: range.location, in: storage), index < grid.table.rowCount, let origin = origin(ofTableAt: table.location) else { return }
            if last !== grid {
                last = grid
                cells = []
                let group = NSAccessibilityElement()
                group.setAccessibilityRole(.group)
                group.setAccessibilityLabel("Table, \(grid.table.rowCount) rows, \(grid.table.columns) columns")
                group.setAccessibilityParent(self)
                group.setAccessibilityFrame(screen(NSRect(x: origin.x, y: origin.y, width: min(grid.room, grid.width), height: grid.height)))
                groups.append(group)
            }
            for column in 0..<grid.table.columns {
                let p = MarkdownTable.Place(index, column)
                if grid.open?.place == p { cells.append(cell); continue }
                let e = NoteCellElement(p, at: table.location, in: self)
                e.setAccessibilityParent(groups[groups.count - 1])
                e.setAccessibilityRole(.cell)
                e.setAccessibilityLabel(grid.label(p))
                e.setAccessibilityValue(grid.value(p))
                e.setAccessibilityFrame(screen(grid.frame(p).offsetBy(dx: origin.x - grid.scroll, dy: origin.y)))
                cells.append(e)
            }
            groups[groups.count - 1].setAccessibilityChildren(cells)
        }
        return groups
    }

    private func screen(_ rect: NSRect) -> NSRect { window?.convertToScreen(convert(rect, to: nil)) ?? .zero }
}

/// A drawn cell, to VoiceOver: pressing it starts writing in it.
private nonisolated final class NoteCellElement: NSAccessibilityElement {
    private let place: MarkdownTable.Place, location: Int
    private let press: @MainActor @Sendable () -> Bool

    @MainActor init(_ place: MarkdownTable.Place, at location: Int, in page: NoteTextView) {
        (self.place, self.location) = (place, location)
        press = { [weak page] in
            guard let editor = page?.editor, editor.isEditable else { return false }
            editor.tables.open(place, at: location, .end)
            return true
        }
        super.init()
    }

    override func accessibilityPerformPress() -> Bool {
        let press = press
        return MainActor.assumeIsolated { press() }
    }
    override func isEqual(_ other: Any?) -> Bool { (other as? NoteCellElement).map { $0.place == place && $0.location == location } ?? false }
    override var hash: Int { place.hashValue }
}
