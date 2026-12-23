import BureauCore
import BureauKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A table on the page, over the room its hidden Markdown leaves. One that's wider than the page scrolls sideways. A tap starts
/// writing in a cell.
final class NoteTableView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    let grid: NoteGrid
    /// Where it starts in the text.
    var location = 0
    let scroller = UIScrollView()
    private weak var page: NoteTextView?
    private var rows: [Int: NoteTableRowView] = [:], spare: [NoteTableRowView] = []
    private var cells: [NoteCellElement] = []

    init(_ grid: NoteGrid, page: NoteTextView) {
        (self.grid, self.page) = (grid, page)
        super.init(frame: .zero)
        scroller.delegate = self
        scroller.contentInsetAdjustmentBehavior = .never
        scroller.isDirectionalLockEnabled = true
        scroller.scrollsToTop = false
        scroller.showsVerticalScrollIndicator = false
        scroller.backgroundColor = .clear
        addSubview(scroller)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        addGestureRecognizer(tap)
        // Cells hold colours that follow the page's look, but what's drawn of them doesn't.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: NoteTableView, _) in for r in view.rows.values { r.setNeedsDisplay() } }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// - Parameters:
    ///   - visible: what can be seen of the page. Only rows in it are drawn.
    ///   - selection: the colour of the last row, when the selection ends there.
    func lay(at origin: CGPoint, visible: CGRect, selection: UIColor?) {
        let frame = CGRect(x: origin.x, y: origin.y, width: min(grid.room, grid.width), height: grid.height)
        if self.frame != frame { self.frame = frame }
        if scroller.frame != bounds { scroller.frame = bounds }
        let size = CGSize(width: grid.width, height: grid.height)
        if scroller.contentSize != size { scroller.contentSize = size }
        scroller.isScrollEnabled = grid.overflow > 0
        if abs(scroller.contentOffset.x - grid.scroll) > 0.5, !scroller.isTracking, !scroller.isDecelerating { scroller.contentOffset.x = grid.scroll }
        let shown = (0..<grid.table.rowCount).filter { grid.tops[$0 + 1] + origin.y > visible.minY - 40 && grid.tops[$0] + origin.y < visible.maxY + 40 }
        for (row, view) in rows where !shown.contains(row) {
            view.removeFromSuperview()
            rows[row] = nil
            if spare.count < 6 { spare.append(view) }
        }
        for row in shown {
            let view = rows[row] ?? spare.popLast() ?? NoteTableRowView()
            if view.superview !== scroller { scroller.insertSubview(view, at: 0) }
            rows[row] = view
            view.show(row, of: grid, selection: row == grid.table.rowCount - 1 ? selection : nil)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { grid.scroll = scrollView.contentOffset.x; page?.placeHandles() }

    // MARK: Touches

    private var cell: NoteCellView? { page?.cell }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let page else { return false }
        if let cell, touch.view?.isDescendant(of: cell) == true { return false }
        return page.isEditable || grid.link(at: touch.location(in: self)) != nil
    }

    // Nothing of the text view's own may take the tap too.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { !(other is UIPanGestureRecognizer) }

    @objc private func tapped(_ g: UITapGestureRecognizer) { tap(at: g.location(in: self)) }

    func tap(at point: CGPoint) {
        guard let page else { return }
        // As in the text, a link opens unless I'm writing.
        if !page.isWriting || !page.isEditable, let link = grid.link(at: point) { return page.onOpen(link) }
        if page.isEditable { page.onOpenCell(grid.place(at: point), location, .point(point)) }
    }

    // MARK: VoiceOver

    /// Each cell, whichever rows are on screen; the one being written in is the text view that's there.
    func elements() -> [Any] {
        var out: [Any] = []
        let known = Dictionary(cells.map { ($0.place, $0) }, uniquingKeysWith: { a, _ in a })
        cells = []
        for row in 0..<grid.table.rowCount {
            for column in 0..<grid.table.columns {
                let p = MarkdownTable.Place(row, column)
                if grid.open?.place == p, let cell { out.append(cell); continue }
                let e = known[p] ?? NoteCellElement(p, in: self)
                cells.append(e)
                out.append(e)
            }
        }
        return out
    }

    fileprivate var isEditable: Bool { page?.isEditable == true }

    /// Scrolls a wide table to a cell that VoiceOver has come to.
    fileprivate func reveal(_ p: MarkdownTable.Place) {
        guard grid.has(p), grid.overflow > 0 else { return }
        scroller.scrollRectToVisible(grid.frame(p), animated: false)
    }

    fileprivate func open(_ p: MarkdownTable.Place) -> Bool {
        guard let page, page.isEditable else { return false }
        page.onOpenCell(p, location, .end)
        return true
    }

    fileprivate func links(_ p: MarkdownTable.Place) -> [UIAccessibilityCustomAction] {
        var out: [UIAccessibilityCustomAction] = []
        let text = grid.styled(grid.table.text(p), p)
        text.enumerateAttribute(.noteLink, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let link = value as? String else { return }
            out.append(UIAccessibilityCustomAction(name: "Open \((text.string as NSString).substring(with: range))") { [weak self] _ in self?.page?.onOpen(link); return true })
        }
        return out
    }
}

/// A drawn cell, to VoiceOver. A double tap starts writing in it.
private final class NoteCellElement: UIAccessibilityElement {
    let place: MarkdownTable.Place
    private weak var table: NoteTableView?

    init(_ place: MarkdownTable.Place, in table: NoteTableView) {
        (self.place, self.table) = (place, table)
        super.init(accessibilityContainer: table)
    }

    private var grid: NoteGrid? { table?.grid.table.rowCount ?? 0 > place.row && table?.grid.table.columns ?? 0 > place.column ? table?.grid : nil }
    override var accessibilityLabel: String? { get { grid?.label(place) } set {} }
    override var accessibilityValue: String? { get { grid?.value(place) } set {} }
    override var accessibilityTraits: UIAccessibilityTraits { get { place.row == 0 ? .header : .staticText } set {} }
    override var accessibilityHint: String? { get { table?.isEditable == true ? "Double tap to edit" : nil } set {} }
    override func accessibilityElementDidBecomeFocused() { table?.reveal(place) }
    override var accessibilityFrame: CGRect {
        get {
            guard let table, let grid else { return .zero }
            return UIAccessibility.convertToScreenCoordinates(grid.frame(place).offsetBy(dx: -grid.scroll, dy: 0), in: table)
        }
        set {}
    }
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? { get { grid == nil ? nil : table?.links(place) } set {} }
    override func accessibilityActivate() -> Bool { grid != nil && table?.open(place) == true }
}

/// One row, drawn again only when something in it changed.
private final class NoteTableRowView: UIView {
    /// All that a row looks like.
    private struct Look: Equatable {
        var row: Int, isLast: Bool, text: [String], edges: [CGFloat], height: CGFloat, size: CGFloat, alignments: [NSTextAlignment], open: Int?, found: Int?, selection: UIColor?
    }
    private var look: Look?
    private weak var grid: NoteGrid?

    init() {
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ row: Int, of grid: NoteGrid, selection: UIColor?) {
        let t = grid.table, height = grid.tops[row + 1] - grid.tops[row]
        let now = Look(row: row, isLast: row == t.rowCount - 1, text: (0..<t.columns).map { t.text(row, $0) }, edges: grid.edges, height: height, size: grid.size,
                       alignments: (0..<t.columns).map(grid.alignment), open: grid.open.flatMap { $0.place.row == row ? $0.place.column : nil },
                       found: grid.found.flatMap { $0.row == row ? $0.column : nil }, selection: selection)
        // A point over and under for the lines.
        let frame = CGRect(x: 0, y: grid.tops[row] - 1, width: grid.width + 1, height: height + 2)
        if self.frame != frame { self.frame = frame }
        guard now != look || grid !== self.grid else { return }
        (look, self.grid) = (now, grid)
        // Nothing can be drawn wider than the graphics take.
        contentScaleFactor = min(traitCollection.displayScale, 12000 / max(frame.width, 1))
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let look, let grid, let context = UIGraphicsGetCurrentContext(), look.row < grid.table.rowCount else { return }
        grid.draw(look.row, at: CGPoint(x: 0, y: 1 - grid.tops[look.row] + grid.lineTop(look.row)), in: context, isWhole: true, selection: look.selection?.resolvedColor(with: traitCollection).cgColor)
    }
}

// MARK: The cell being written in

/// The text view over the cell being written in. What's typed goes into the note at once; `NoteTableEditor` decides where the
/// keys lead.
final class NoteCellView: UITextView, UITextViewDelegate, UITextDragDelegate, NoteCellField {
    weak var editor: NoteEditor?
    private var isShowing = false
    private var base: [NSAttributedString.Key: Any] = [:]
    private var tables: NoteTableEditor? { editor?.tables }

    init() {
        super.init(frame: .zero, textContainer: nil)
        delegate = self
        textDragDelegate = self
        isScrollEnabled = false
        backgroundColor = .clear
        clipsToBounds = false
        textContainer.lineFragmentPadding = 0
        returnKeyType = .next
        smartDashesType = .no
        accessibilityIdentifier = "noteCell"
        accessibilityHint = "Return goes to the cell below"
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var undoManager: UndoManager? { editor?.view.undo }

    var words: String { text }
    var wordsSelection: NSRange {
        get { selectedRange }
        set { if selectedRange != newValue { selectedRange = newValue } }
    }
    var isComposing: Bool { markedTextRange != nil }
    var styledWords: NSAttributedString { NSAttributedString(attributedString: textStorage) }

    func finishComposing() {
        isShowing = true
        super.unmarkText()
        isShowing = false
    }

    func show(_ words: NSAttributedString, label: String) {
        isShowing = true
        defer { isShowing = false }
        attributedText = words
        accessibilityLabel = label
    }

    func restyle(_ style: (NSMutableAttributedString) -> Void) {
        // What an empty cell would be typed in.
        let sample = NSMutableAttributedString(string: "x")
        style(sample)
        base = sample.attributes(at: 0, effectiveRange: nil)
        textStorage.beginEditing()
        style(textStorage)
        textStorage.endEditing()
        typingAttributes = base
    }

    // MARK: Typing

    func textViewDidChange(_ textView: UITextView) { if !isShowing { tables?.fieldChanged() } }

    func textViewDidChangeSelection(_ textView: UITextView) {
        // While typing this comes before `textViewDidChange`, which does it all.
        guard !isShowing, markedTextRange == nil, tables?.isUpToDate(text) == true else { return }
        tables?.fieldChanged()
    }

    /// Deleting what was being composed ends it too.
    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        super.setMarkedText(markedText, selectedRange: selectedRange)
        if markedTextRange == nil { composingEnded() }
    }

    override func unmarkText() {
        super.unmarkText()
        composingEnded()
    }

    private func composingEnded() {
        // After the event that did it: the text view may be halfway through putting the word in.
        Task {
            guard markedTextRange == nil else { return }
            tables?.fieldChanged()
            editor?.pull()
        }
    }

    // Not every way of typing asks the delegate first.
    override func insertText(_ new: String) {
        if new == "\n", markedTextRange == nil { down() } else if new == "\t", markedTextRange == nil { tab() } else { super.insertText(new) }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText new: String) -> Bool {
        guard new == "\n", markedTextRange == nil, !isBreaking else { return true }
        down()
        return false
    }

    /// Return and Tab, which are the list's while `>>` has one open.
    private func down() { if editor?.linker?.takeHighlighted() != true { tables?.down() } }

    private var isBreaking = false

    /// A new line in the cell, which Return doesn't make.
    @objc func breakLine() {
        guard markedTextRange == nil else { return }
        isBreaking = true
        super.insertText("\n")
        isBreaking = false
    }

    func textViewDidBeginEditing(_ textView: UITextView) { editor?.focusMoved() }

    func textViewDidEndEditing(_ textView: UITextView) {
        editor?.linker?.closeCompletion()
        tables?.settle()
        editor?.focusMoved()
        // Later: it may only be on its way to another table.
        Task { if !isFirstResponder { tables?.close() } }
    }

    // MARK: Keys

    override var keyCommands: [UIKeyCommand]? {
        guard markedTextRange == nil else { return super.keyCommands }
        var out = [UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(tab)), UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(backTab)),
                   UIKeyCommand(input: "\r", modifierFlags: .alternate, action: #selector(breakLine)), UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(breakLine)),
                   UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))]
        if editor?.linker?.takesKeys == true {
            out += [UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(chooseUp)), UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(chooseDown))]
        // Only where there's no further to go in the cell.
        } else if selectedRange.length == 0, let at = selectedTextRange?.start {
            let caret = caretRect(for: at)
            if selectedRange.location == 0 { out.append(UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(left))) }
            if selectedRange.location == textStorage.length { out.append(UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(right))) }
            if caret.minY <= caretRect(for: beginningOfDocument).minY + 2 { out.append(UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(up))) }
            if caret.maxY >= caretRect(for: endOfDocument).maxY - 2 { out.append(UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(cellDown))) }
        }
        for c in out { c.wantsPriorityOverSystemBehavior = true }
        return (super.keyCommands ?? []) + out
    }

    private var caretX: CGFloat { selectedTextRange.map { caretRect(for: $0.start).midX - textContainerInset.left } ?? 0 }

    @objc private func tab() { if editor?.linker?.takeHighlighted() != true { tables?.tab(back: false) } }
    @objc private func backTab() { tables?.tab(back: true) }
    @objc private func escape() { if let linker = editor?.linker, linker.takesKeys { linker.closeCompletion() } else { tables?.leave(above: false) } }
    @objc private func chooseUp() { editor?.linker?.move(by: -1) }
    @objc private func chooseDown() { editor?.linker?.move(by: 1) }
    @objc private func left() { tables?.move(.left) }
    @objc private func right() { tables?.move(.right) }
    @objc private func up() { tables?.move(.up, x: caretX) }
    @objc private func cellDown() { tables?.move(.down, x: caretX) }

    override func toggleBoldface(_ sender: Any?) { format(.wrap("**")) }
    override func toggleItalics(_ sender: Any?) { format(.wrap("*")) }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(toggleBoldface(_:)) || action == #selector(toggleItalics(_:)) { return isFirstResponder }
        if action == #selector(paste(_:)), isFirstResponder, UIPasteboard.general.hasImages || UIPasteboard.general.hasWords { return true }
        if action == #selector(pasteAndMatchStyle(_:)) { return isFirstResponder && UIPasteboard.general.hasWords }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Bold, a link and so on, in the cell. Moving up and down moves its row.
    func format(_ format: NoteFormat) {
        guard markedTextRange == nil else { return }
        let edit: TextEdit? = switch format {
        case .wrap(let mark): MarkdownEditing.wrap(mark, text, selectedRange)
        default: nil
        }
        if case .move(let up) = format { tables?.perform(up ? .moveRowUp : .moveRowDown) }
        if let edit { apply(edit, name: "Format") }
    }

    private func apply(_ edit: TextEdit, name: String) {
        guard let from = position(from: beginningOfDocument, offset: edit.range.location), let to = position(from: from, offset: edit.range.length), let range = textRange(from: from, to: to) else { return }
        isShowing = true
        replace(range, withText: edit.text)
        if let s = edit.selection { selectedRange = s }
        isShowing = false
        tables?.fieldChanged(name)
    }

    override func paste(_ sender: Any?) {
        guard markedTextRange == nil, let editor else { return }
        let board = UIPasteboard.general, isCode = MarkdownEditing.isLiteral(text, at: selectedRange.location)
        if selectedRange.length > 0, let url = NoteEditor.address(on: board), let edit = MarkdownEditing.link(text, pasting: url, over: selectedRange) {
            return apply(edit, name: "Add Link")
        }
        if editor.pasteFiles() { return }
        if !isCode, let copied = board.copied {
            if let rich = copied.isCell ? nil : copied.rich { put(rich.cellWords(), cells: rich.tableCells) } else { put(editor.files?.adopt(copied.markdown, into: editor.id) ?? copied.markdown) }
        } else if !isCode, let rich = RichPaste.read(html: board.data(forPasteboardType: UTType.html.identifier), rtf: board.data(forPasteboardType: UTType.rtf.identifier)) { put(rich.cellWords(), cells: rich.tableCells) }
        else { pasteAndMatchStyle(sender) }
    }

    /// The words as they came. Rows and columns still go into cells.
    override func pasteAndMatchStyle(_ sender: Any?) {
        // Text from another note may show its images, which this one then needs for itself.
        if markedTextRange == nil, let editor, let pasted = UIPasteboard.general.words { put(editor.files?.adopt(pasted, into: editor.id) ?? pasted) }
    }

    func put(_ words: String, cells: [[String]]? = nil) {
        if tables?.paste(words, cells: cells) == true { return }
        let new = words.trimmingCharacters(in: .newlines), at = selectedRange
        apply(TextEdit(at, new, selection: NSRange(location: at.location + new.utf16.count, length: 0)), name: NoteEditor.paste)
    }

    override func copy(_ sender: Any?) { if let items = copied() { UIPasteboard.general.set(items) } }

    override func cut(_ sender: Any?) {
        guard markedTextRange == nil, let items = copied() else { return }
        UIPasteboard.general.set(items)
        apply(TextEdit(selectedRange, "", selection: NSRange(location: selectedRange.location, length: 0)), name: "Cut")
    }

    /// As from the text: the words as they're written, and the same formatted.
    private func copied() -> [(type: String, text: String)]? {
        guard selectedRange.length > 0, let text else { return nil }
        return NoteCopy.items(text, selectedRange, isCell: true)
    }

    func textDraggableView(_ textDraggableView: UIView & UITextDraggable, itemsForDrag dragRequest: UITextDragRequest) -> [UIDragItem] { safe(dragRequest) }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let tables else { return nil }
        let link = tables.textRange(range).flatMap { editor?.linker?.menu(for: $0) }
        let add = UIAction(title: "Link…", image: UIImage(systemName: "link")) { [weak self] _ in self?.editor?.format(.link) }
        return UIMenu(children: (link.map { [$0] } ?? []) + safe(suggestedActions, for: range) + (link == nil && range.length > 0 ? [add] : []) + NoteTableMenu.submenus(tables))
    }
}

// MARK: Menus and handles

/// The table commands as menus, from a handle, the bar over the keyboard or a cell's edit menu.
@MainActor
enum NoteTableMenu {
    static func items(_ groups: [[NoteTableCommand]], _ tables: NoteTableEditor) -> [UIMenuElement] {
        groups.map { group in
            UIMenu(options: .displayInline, children: group.map { command in
                UIAction(title: command.title, image: UIImage(systemName: command.symbol), attributes: tables.can(command) ? command.isDestructive ? .destructive : [] : .disabled,
                         state: tables.isOn(command) ? .on : .off) { [weak tables] _ in tables?.perform(command) }
            })
        }
    }

    static func column(_ tables: NoteTableEditor) -> [UIMenuElement] {
        items(NoteTableCommand.column, tables) + [UIMenu(title: "Align Column", image: UIImage(systemName: "text.alignleft"), children: items([NoteTableCommand.align], tables))]
    }

    static func submenus(_ tables: NoteTableEditor) -> [UIMenuElement] {
        [UIMenu(title: "Row", image: UIImage(systemName: "rectangle.split.1x2"), children: items(NoteTableCommand.row, tables)),
         UIMenu(title: "Column", image: UIImage(systemName: "rectangle.split.2x1"), children: column(tables)),
         UIMenu(title: "Table", image: UIImage(systemName: "tablecells"), children: items(NoteTableCommand.table, tables))]
    }
}

/// Beside the row, or over the column, being written in: small to see, large to touch, with its menu.
final class NoteTableHandle: UIButton {
    enum Kind { case row, column }
    let kind: Kind
    private let bar = UIView()

    init(_ kind: Kind, tables: @escaping () -> NoteTableEditor?) {
        self.kind = kind
        super.init(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        bar.isUserInteractionEnabled = false
        bar.layer.cornerRadius = 6
        bar.backgroundColor = UIColor(Palette.pill)
        bar.layer.borderWidth = 0.5
        let dots = UIImageView(image: UIImage(systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)))
        dots.tintColor = UIColor(Palette.metaIcon)
        dots.contentMode = .center
        bar.frame.size = kind == .row ? CGSize(width: 12, height: 26) : CGSize(width: 26, height: 12)
        if kind == .row { dots.transform = CGAffineTransform(rotationAngle: .pi / 2) }
        dots.center = CGPoint(x: bar.bounds.midX, y: bar.bounds.midY)
        bar.addSubview(dots)
        addSubview(bar)
        menu = UIMenu(children: [UIDeferredMenuElement.uncached { done in done(tables().map { kind == .row ? NoteTableMenu.items(NoteTableCommand.row, $0) : NoteTableMenu.column($0) } ?? []) }])
        showsMenuAsPrimaryAction = true
        preferredMenuElementOrder = .fixed
        accessibilityLabel = kind == .row ? "Row" : "Column"
        isPointerInteractionEnabled = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// - Parameter mark: the middle of what's seen of it.
    func place(target: CGRect, mark: CGPoint) {
        if frame != target { frame = target }
        bar.center = CGPoint(x: mark.x - target.minX, y: mark.y - target.minY)
        bar.layer.borderColor = UIColor(Palette.checkBorder).resolvedColor(with: traitCollection).cgColor
    }
}
