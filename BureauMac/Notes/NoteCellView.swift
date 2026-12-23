import AppKit
import BureauCore
import BureauKit

/// The text view over the table cell being written in, as a table view's field editor is. What's typed goes into the note at
/// once; `NoteTableEditor` decides where the keys lead.
final class NoteCellView: NSTextView, NSTextViewDelegate, NoteCellField {
    private weak var page: NoteTextView?
    /// Cuts it off at the table's edges when that's wider than the page.
    private let clip = NoteCellClip()
    private let layout = NSLayoutManager()
    private var isShowing = false
    private var base: [NSAttributedString.Key: Any] = [:]

    private var editor: NoteEditor? { page?.editor }
    private var tables: NoteTableEditor? { editor?.tables }

    init(page: NoteTextView) {
        self.page = page
        let storage = NSTextStorage(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        container.widthTracksTextView = true
        delegate = self
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        // `NoteHistory` has Undo.
        allowsUndo = false
        isRichText = false
        importsGraphics = false
        usesFontPanel = false
        isContinuousSpellCheckingEnabled = page.isContinuousSpellCheckingEnabled
        selectedTextAttributes = page.selectedTextAttributes
        insertionPointColor = .controlAccentColor
        setAccessibilityIdentifier("noteCell")
        clip.clipsToBounds = true
        clip.addSubview(self)
    }

    override init(frame: NSRect, textContainer: NSTextContainer?) { super.init(frame: frame, textContainer: textContainer) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Its place

    /// - Parameter x: the cell's left edge from the table's, as far as that is scrolled.
    func place(frame: NSRect, x: CGFloat, width: CGFloat, padding: CGSize) {
        guard let page else { return }
        if clip.superview !== page { page.addSubview(clip) }
        if clip.frame != frame { clip.frame = frame }
        let inset = NSSize(width: padding.width, height: padding.height - 1), mine = NSRect(x: x, y: 0, width: width, height: frame.height)
        if textContainerInset != inset { textContainerInset = inset }
        if self.frame != mine { self.frame = mine }
        clip.isHidden = false
    }

    func remove() { clip.isHidden = true }

    /// Scrolls the page to the line being typed, with a little room round it.
    func reveal() {
        guard let page, let layoutManager, let textContainer else { return }
        let at = selectedRange().location, length = string.utf16.count
        layoutManager.ensureLayout(for: textContainer)
        var line = at == length && layoutManager.extraLineFragmentTextContainer != nil || length == 0 ? layoutManager.extraLineFragmentRect
            : layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: min(at, length - 1)), effectiveRange: nil)
        line.origin.x = 0
        line.size.width = 1
        page.scrollToVisible(page.convert(line.offsetBy(dx: textContainerInset.width, dy: textContainerInset.height), from: self).insetBy(dx: 0, dy: -textContainerInset.height - 4))
    }

    // MARK: Its words

    var words: String { string }
    var wordsSelection: NSRange {
        get { selectedRange() }
        set { setSelectedRange(newValue) }
    }
    var isComposing: Bool { hasMarkedText() }
    var styledWords: NSAttributedString { NSAttributedString(attributedString: textStorage ?? NSTextStorage()) }

    func finishComposing() {
        guard hasMarkedText() else { return }
        isShowing = true
        unmarkText()
        inputContext?.discardMarkedText()
        isShowing = false
    }

    func show(_ words: NSAttributedString, label: String) {
        isShowing = true
        defer { isShowing = false }
        inputContext?.discardMarkedText()
        textStorage?.setAttributedString(words)
        setAccessibilityLabel(label)
        needsDisplay = true
    }

    func restyle(_ style: (NSMutableAttributedString) -> Void) {
        guard let textStorage else { return }
        // What an empty cell would be typed in, and what's typed at the end of a link or bold words.
        let sample = NSMutableAttributedString(string: "x")
        style(sample)
        base = sample.attributes(at: 0, effectiveRange: nil)
        textStorage.beginEditing()
        style(textStorage)
        textStorage.endEditing()
        typingAttributes = base
    }

    /// The step in Undo that a command makes.
    private var editName: String?

    // Composing isn't reported as a change until it's done, but the cell has to grow meanwhile.
    override func didChangeText() {
        super.didChangeText()
        if !isShowing { tables?.fieldChanged(editName ?? NoteHistory.typing) }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if hasMarkedText() { tables?.fieldChanged() } else { composingEnded() }
    }

    override func unmarkText() {
        super.unmarkText()
        composingEnded()
    }

    /// Once the input method has finished what it's doing. Text may be waiting to come in.
    private func composingEnded() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !hasMarkedText() else { return }
            tables?.fieldChanged()
            editor?.takeIn()
        }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        // While typing this comes before `didChangeText`, which does it all.
        guard !isShowing, !hasMarkedText(), tables?.isUpToDate(string) == true else { return }
        tables?.fieldChanged()
    }

    // MARK: The keyboard

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            typingAttributes = base.isEmpty ? typingAttributes : base
            editor?.focusMoved()
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        tables?.settle()
        let resigned = super.resignFirstResponder()
        if resigned {
            editor?.focusMoved()
            // Later: it may only be on its way to the next cell.
            DispatchQueue.main.async { [weak self] in
                guard let self, page?.window?.firstResponder !== self else { return }
                tables?.close()
            }
        }
        return resigned
    }

    // While `>>` has a list open, these are its.
    private func isTaken(_ key: NoteLinker.Key) -> Bool { editor?.linking.key(key) == true }

    override func insertNewline(_ sender: Any?) { if !isTaken(.take) { tables?.down() } }
    override func insertLineBreak(_ sender: Any?) { insertText("\n", replacementRange: selectedRange()) }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { insertText("\n", replacementRange: selectedRange()) }
    override func insertTab(_ sender: Any?) { if !isTaken(.take) { tables?.tab(back: false) } }
    override func insertBacktab(_ sender: Any?) { tables?.tab(back: true) }

    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() || isTaken(.leave) { return }
        if let scroll = page?.enclosingScrollView, scroll.isFindBarVisible { page?.find(.hideFindInterface) } else { tables?.leave(above: false) }
    }

    override func moveLeft(_ sender: Any?) { if isCaret(at: 0) { tables?.move(.left) } else { super.moveLeft(sender) } }
    override func moveRight(_ sender: Any?) { if isCaret(at: string.utf16.count) { tables?.move(.right) } else { super.moveRight(sender) } }

    override func moveUp(_ sender: Any?) {
        if isTaken(.up) { return }
        if selectedRange().length == 0, let line = caretLine, line.minY <= 0.5 { tables?.move(.up, x: caretX) } else { super.moveUp(sender) }
    }

    override func moveDown(_ sender: Any?) {
        if isTaken(.down) { return }
        if selectedRange().length == 0, let line = caretLine, let layoutManager, let textContainer, line.maxY >= layoutManager.usedRect(for: textContainer).maxY - 0.5 { tables?.move(.down, x: caretX) }
        else { super.moveDown(sender) }
    }

    private func isCaret(at location: Int) -> Bool { !hasMarkedText() && selectedRange() == NSRange(location: location, length: 0) }

    private var caretLine: NSRect? {
        guard let layoutManager, let textContainer, !hasMarkedText() else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let at = selectedRange().location, length = string.utf16.count
        if length == 0 || at == length && layoutManager.extraLineFragmentTextContainer != nil { return layoutManager.extraLineFragmentRect }
        return layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: min(at, length - 1)), effectiveRange: nil)
    }

    private var caretX: CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        layoutManager.ensureLayout(for: textContainer)
        let at = selectedRange().location, length = string.utf16.count
        guard layoutManager.numberOfGlyphs > 0 else { return 0 }
        if at < length { return layoutManager.location(forGlyphAt: layoutManager.glyphIndexForCharacter(at: at)).x }
        return layoutManager.extraLineFragmentTextContainer != nil || length == 0 ? 0 : layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.numberOfGlyphs - 1, effectiveRange: nil).maxX - textContainer.lineFragmentPadding
    }

    /// The cell's words, and when they're all selected, the note's.
    override func selectAll(_ sender: Any?) {
        guard selectedRange().length == string.utf16.count, let page, let editor else { return super.selectAll(sender) }
        tables?.close()
        editor.leaveTable(selecting: NSRange(location: 0, length: page.string.utf16.count))
    }

    // MARK: Commands

    /// Bold, a link and so on, in the cell. Moving up and down moves its row.
    func perform(_ command: NoteEditor.Command) {
        guard !hasMarkedText() else { return }
        let selection = selectedRange()
        let (edit, name): (TextEdit?, String) = switch command {
        case .bold: (MarkdownEditing.wrap("**", string, selection), "Bold")
        case .italic: (MarkdownEditing.wrap("*", string, selection), "Italic")
        case .strikethrough: (MarkdownEditing.wrap("~~", string, selection), "Strikethrough")
        case .code: (MarkdownEditing.wrap("`", string, selection), "Code")
        default: (nil, "")
        }
        if case .move(let up) = command { tables?.perform(up ? .moveRowUp : .moveRowDown) }
        if let edit { apply(edit, name: name) }
    }

    private func apply(_ edit: TextEdit, name: String) {
        guard shouldChangeText(in: edit.range, replacementString: edit.text) else { return }
        editName = name
        defer { editName = nil }
        isShowing = true
        textStorage?.replaceCharacters(in: edit.range, with: edit.text)
        if let selection = edit.selection { setSelectedRange(selection) }
        isShowing = false
        didChangeText()
    }

    override func paste(_ sender: Any?) {
        guard let page, !hasMarkedText() else { return }
        let board = editor?.linking.pasteboard ?? .general
        // An image goes under the table. Words with a file or an image among them stay in the cell.
        let words = board.words ?? ""
        if AttachmentLink.ids(in: words).isEmpty || NoteImages.image(in: words.trimmingCharacters(in: .whitespacesAndNewlines)) != nil, page.pasteFiles(from: board) { return }
        let selected = selectedRange(), isCode = MarkdownEditing.isLiteral(string, at: selected.location)
        let one = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if selected.length > 0, NoteLinks.isAddress(one) || RecordLink.id(one) != nil, let edit = MarkdownEditing.link(string, pasting: one, over: selected) { return apply(edit, name: "Add Link") }
        if !isCode, let copied = board.copied {
            if let rich = copied.isCell ? nil : copied.rich { put(rich.cellWords(), cells: rich.tableCells) } else { put(mine(copied.markdown)) }
        } else if !isCode, let rich = RichPaste.read(html: board.data(forType: .html), rtf: board.data(forType: .rtf)) { put(rich.cellWords(), cells: rich.tableCells) }
        else { pasteAsPlainText(sender) }
    }

    /// The words as they came. Rows and columns still go into cells.
    override func pasteAsPlainText(_ sender: Any?) {
        guard !hasMarkedText(), let pasted = (editor?.linking.pasteboard ?? .general).words else { return }
        put(mine(pasted))
    }

    /// Text from another note may show its images, which this one then needs for itself.
    private func mine(_ pasted: String) -> String { editor.flatMap { $0.files.store?.adopt(pasted, into: $0.id) } ?? pasted }

    private func put(_ words: String, cells: [[String]]? = nil) {
        if tables?.paste(words, cells: cells) == true { return }
        let new = words.trimmingCharacters(in: .newlines), at = selectedRange()
        apply(TextEdit(at, new, selection: NSRange(location: at.location + new.utf16.count, length: 0)), name: NoteEditor.paste)
    }

    /// As from the text: the words as they're written, and the same formatted.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.init(NoteCopy.raw), .init(NoteCopy.cell)] + super.writablePasteboardTypes + [.html] }

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        pasteboard.write(NoteCopy.items(string, selectedRange(), isCell: true), as: type) ?? super.writeSelection(to: pasteboard, type: type)
    }

    @objc func undo(_ sender: Any?) { if !hasMarkedText() { page?.undo(sender) } }
    @objc func redo(_ sender: Any?) { if !hasMarkedText() { page?.redo(sender) } }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)), #selector(redo(_:)), #selector(performTextFinderAction(_:)): page?.validateUserInterfaceItem(item) ?? false
        default: super.validateUserInterfaceItem(item)
        }
    }

    /// Find looks through the whole note.
    override func performTextFinderAction(_ sender: Any?) { page?.performTextFinderAction(sender) }

    /// Nothing is made smart in code.
    override func handleTextCheckingResults(_ results: [NSTextCheckingResult], forRange range: NSRange, types checkingTypes: NSTextCheckingTypes,
                                            options: [NSSpellChecker.OptionKey: Any] = [:], orthography: NSOrthography, wordCount: Int) {
        let s = string as NSString
        super.handleTextCheckingResults(results.filter { found in
            guard [.dash, .quote, .replacement].contains(found.resultType), found.range.location <= s.length else { return true }
            return s.substring(to: found.range.location).count { $0 == "`" }.isMultiple(of: 2)
        }, forRange: range, types: checkingTypes, options: options, orthography: orthography, wordCount: wordCount)
    }

    // MARK: The mouse

    private func link(at event: NSEvent) -> String? { character(at: event).flatMap { textStorage?.attribute(.noteLink, at: $0, effectiveRange: nil) as? String } }

    private func character(at event: NSEvent) -> Int? {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil), at = NSPoint(x: p.x - textContainerInset.width, y: p.y - textContainerInset.height), glyph = layoutManager.glyphIndex(for: at, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).insetBy(dx: -3, dy: -2).contains(at) else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), let link = link(at: event) { page?.openTableLink(link, inNewWindow: true); return }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = super.menu(for: event) else { return nil }
        NoteTextView.tidy(menu)
        var mine: [NSMenuItem] = []
        if let raw = link(at: event) {
            mine.append(NoteTableMenu.item("Open Link") { [weak page] in page?.openTableLink(raw) })
            if let url = NoteLinks.url(raw) {
                if AppLink(url) != nil { mine.append(NoteTableMenu.item("Open Link in New Window") { [weak page] in page?.openTableLink(raw, inNewWindow: true) }) }
                mine.append(NoteTableMenu.item("Copy Link") { [weak page] in NoteLinks.copy(url, titled: RecordLink.id(raw).flatMap { page?.editor?.library.snapshot.title(of: $0) }) })
            }
        }
        // In the note's own text, which is what's changed.
        let at = character(at: event).map { NSMaxRange((string as NSString).rangeOfComposedCharacterSequence(at: $0)) }, linked = at.flatMap { tables?.textRange(NSRange(location: $0, length: 0)) }.flatMap { at in editor.flatMap { MarkdownEditing.link(in: $0.text, at: at) } }
        if let linked {
            mine.append(NoteTableMenu.item("Edit Link…") { [weak self] in
                if let at { self?.setSelectedRange(NSRange(location: at, length: 0)) }
                self?.editor?.linking.edit()
            })
            if !linked.isBare { mine.append(NoteTableMenu.item("Remove Link") { [weak page] in page?.editor?.linking.remove(linked) }) }
        } else { mine.append(NoteTableMenu.item("Add Link…") { [weak page] in page?.editor?.perform(.link) }) }
        mine.append(.separator())
        if let tables { mine += NoteTableMenu.submenus(tables) + [.separator()] }
        for (i, item) in mine.enumerated() { menu.insertItem(item, at: i) }
        NoteTextView.tidySeparators(menu)
        return menu
    }
}

private final class NoteCellClip: NSView {
    override var isFlipped: Bool { true }
}

// MARK: Menus

/// The table commands as a menu's items, from a handle or a right click.
@MainActor
enum NoteTableMenu {
    /// What an item does. The item holds on to it, since a target isn't held.
    private final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func pressed() { run() }
    }

    static func item(_ title: String, symbol: String? = nil, _ run: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(Action.pressed), keyEquivalent: ""), action = Action(run)
        (item.target, item.representedObject) = (action, action)
        item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        return item
    }

    static func items(_ groups: [[NoteTableCommand]], _ tables: NoteTableEditor) -> [NSMenuItem] {
        // A separator for each place, since a menu item can only be in one.
        groups.enumerated().flatMap { i, group in
            (i > 0 ? [.separator()] : []) + group.map { command in
                let item = item(command.title, symbol: command.symbol) { [weak tables] in tables?.perform(command) }
                item.state = tables.isOn(command) ? .on : .off
                if !tables.can(command) { item.action = nil }
                return item
            }
        }
    }

    static func align(_ tables: NoteTableEditor) -> NSMenuItem { submenu("Align Column", items([NoteTableCommand.align], tables)) }

    static func submenus(_ tables: NoteTableEditor) -> [NSMenuItem] {
        [submenu("Row", items(NoteTableCommand.row, tables)), submenu("Column", items(NoteTableCommand.column, tables) + [.separator(), align(tables)]),
         submenu("Table", items(NoteTableCommand.table, tables))]
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = NSMenu(title: title)
        item.submenu?.items = items
        return item
    }
}

// MARK: Handles

/// Beside the row or over the column being written in: a click has its menu, and a drag takes it somewhere else.
final class NoteTableHandle: NSView {
    enum Kind { case row, column }
    private let kind: Kind
    private weak var page: NoteTextView?
    private var isPressed = false { didSet { needsDisplay = true } }
    private var isUnder = false { didSet { needsDisplay = true } }
    /// Where a dragged row or column would go.
    private let mark = NoteDropMark()

    private var tables: NoteTableEditor? { page?.editor?.tables }

    init(_ kind: Kind, page: NoteTextView) {
        (self.kind, self.page) = (kind, page)
        super.init(frame: .zero)
        toolTip = kind == .row ? "Row: click for its menu, or drag to move it" : "Column: click for its menu, or drag to move it"
        setAccessibilityElement(true)
        setAccessibilityRole(.menuButton)
        setAccessibilityLabel(kind == .row ? "Row" : "Column")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func place(row: NSRect, column: NSRect, within visible: NSRect) {
        guard let page else { return }
        let rect: NSRect
        switch kind {
        case .row: rect = row
        case .column:
            rect = column.intersection(NSRect(x: visible.minX, y: column.minY, width: visible.width, height: column.height))
        }
        if superview !== page { page.addSubview(self) }
        isHidden = rect.width < 8
        if frame != rect { frame = rect; needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        // A short bar with three dots.
        let long: CGFloat = 26, thick: CGFloat = 10
        let bar = kind == .row ? NSRect(x: bounds.midX - thick / 2, y: bounds.midY - min(long, bounds.height - 4) / 2, width: thick, height: min(long, bounds.height - 4))
            : NSRect(x: bounds.midX - min(long, bounds.width - 4) / 2, y: bounds.midY - thick / 2, width: min(long, bounds.width - 4), height: thick)
        (isPressed || isUnder ? NSColor.controlAccentColor : NSColor(Palette.checkBorder).withAlphaComponent(0.45)).setFill()
        NSBezierPath(roundedRect: bar, xRadius: thick / 2, yRadius: thick / 2).fill()
        (isPressed || isUnder ? NSColor.white : NSColor(Palette.ink).withAlphaComponent(0.65)).setFill()
        for i in -1...1 {
            let c = kind == .row ? NSPoint(x: bar.midX, y: bar.midY + CGFloat(i) * 5) : NSPoint(x: bar.midX + CGFloat(i) * 5, y: bar.midY)
            NSBezierPath(ovalIn: NSRect(x: c.x - 1.1, y: c.y - 1.1, width: 2.2, height: 2.2)).fill()
        }
    }

    override func mouseEntered(with event: NSEvent) { isUnder = true }
    override func mouseExited(with event: NSEvent) { isUnder = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func accessibilityPerformPress() -> Bool { popUp(); return true }

    func menu() -> NSMenu {
        let menu = NSMenu()
        guard let tables else { return menu }
        menu.items = kind == .row ? NoteTableMenu.items(NoteTableCommand.row, tables) : NoteTableMenu.items(NoteTableCommand.column, tables) + [.separator(), NoteTableMenu.align(tables)]
        return menu
    }

    private func popUp() { menu().popUp(positioning: nil, at: NSPoint(x: bounds.minX, y: bounds.maxY + 4), in: self) }

    override func menu(for event: NSEvent) -> NSMenu? { menu() }

    // The keyboard stays in the cell.
    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        defer { isPressed = false; mark.removeFromSuperview() }
        var to: Int?, isDragging = false
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]), next.type == .leftMouseDragged {
            if !isDragging, hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) < 4 { continue }
            isDragging = true
            page?.autoscroll(with: next)
            to = target(next)
        }
        guard isDragging else { return popUp() }
        guard let to, let tables, let place = tables.place else { return }
        if kind == .row { tables.move(row: place.row, to: to) } else { tables.move(column: place.column, to: to) }
    }

    /// Where it would be if it were let go here, marked with a line. nil where it already is.
    private func target(_ event: NSEvent) -> Int? {
        guard let page, let tables, let place = tables.place, let grid = tables.grid, let hitTop = page.marks.tableTop(at: tables.location) else { return nil }
        let p = page.convert(event.locationInWindow, from: nil), origin = NSPoint(x: page.textContainerOrigin.x, y: page.textContainerOrigin.y + hitTop)
        let lines = kind == .row ? grid.tops : grid.edges, at = kind == .row ? p.y - origin.y : p.x - origin.x + grid.scroll, mine = kind == .row ? place.row : place.column
        guard let gap = lines.indices.min(by: { abs(lines[$0] - at) < abs(lines[$1] - at) }), gap != mine, gap != mine + 1 else {
            mark.removeFromSuperview()
            return nil
        }
        let wide = min(grid.room, grid.width)
        mark.frame = kind == .row ? NSRect(x: origin.x, y: origin.y + lines[gap] - 1, width: wide, height: 3)
            : NSRect(x: origin.x + min(max(0, lines[gap] - grid.scroll), wide) - 1, y: origin.y + grid.tops[0], width: 3, height: grid.tops[grid.tops.count - 1] - grid.tops[0])
        if mark.superview !== page { page.addSubview(mark) }
        return gap > mine ? gap - 1 : gap
    }
}

private final class NoteDropMark: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1.5, yRadius: 1.5).fill()
    }
}
