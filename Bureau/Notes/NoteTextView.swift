import BureauCore
import BureauKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A note's page: its title, the line under it and its text, scrolling together. It draws and lays out; `NoteEditor` decides.
final class NoteTextView: UITextView {
    let title = NoteTitleView()
    let placeholder = UILabel()
    /// What's under the title (or, in the journal, over it).
    private var header: (any UIView & UIContentView)?
    var headerIsAbove = false
    private var checks: [CheckMark] = []
    /// The line whose box was just ticked, which animates once it's drawn again.
    var ticked: Int?
    private let fragments = NoteFragments()
    /// The images on screen, and some views to use again.
    private var pictures: [NotePictureView] = [], spare: [NotePictureView] = []
    var shape: (UUID) -> CGSize = { _ in .zero }
    var pictureSource: () -> AttachmentStore? = { nil }
    var pictureMenu: (NotePictureView) -> UIMenu? = { _ in nil }
    /// And whether it was the note that it hasn't been sent that was tapped.
    var onOpenPicture: (NotePictureView, Bool) -> Void = { _, _ in }
    /// The page it was written on, for a handwritten note, and what's under the text.
    var paper: NotePaper? { didSet { if paper != oldValue { setNeedsLayout() } } }
    var shows = PageMode.both { didSet { if shows != oldValue { setNeedsLayout() } } }
    private(set) var sheet: NotePaperView?
    /// What was searched for is on the page: said once it's on screen.
    var lightsSheet = false { didSet { if lightsSheet { setNeedsLayout() } } }
    private var footer: (any UIView & UIContentView)?
    private var plan = PaperPlan(in: .zero, bodySize: 17, ratio: nil, shows: .text)
    /// Where the page would be if nothing had scrolled, and the least the content can end at.
    private var sheetTop: CGFloat = 0, end: CGFloat = 0
    /// Only the page shows. The text is still there, far below where anything scrolls.
    var hidesText: Bool { paper != nil && shows == .page }
    /// The tables on screen, each with its grid.
    private var tables: [NoteTableView] = []
    /// Over the cell being written in.
    let cell = NoteCellView()
    private(set) lazy var tableHandles = [NoteTableHandle(.row) { [weak self] in self?.openTable() }, NoteTableHandle(.column) { [weak self] in self?.openTable() }]
    var openTable: () -> NoteTableEditor? = { nil }
    var onOpenCell: (MarkdownTable.Place, Int, NoteTableEditor.Caret) -> Void = { _, _, _ in }
    /// Pasting something other than words. Returns whether there was anything.
    var onPasteFiles: () -> Bool = { false }

    var onTab: (_ levels: Int) -> Void = { _ in }
    var onWrap: (String) -> Void = { _ in }
    /// A link pasted over some words. Returns whether it was taken.
    var onPasteLink: (String) -> Bool = { _ in false }
    /// Pasting words, just as they are or with their formatting. Returns whether there were any.
    var onPaste: (_ isPlain: Bool) -> Bool = { _ in false }
    /// Return, and Backspace, at a place in a list. Returns whether there was something else to do than usual.
    var onReturn: (NSRange) -> Bool = { _ in false }
    var onDeleteMark: (Int) -> Bool = { _ in false }
    /// A word was being composed, and isn't any more.
    var onComposed: () -> Void = {}
    /// VoiceOver's ways to tick a line and open a link.
    var onTick: (Int) -> Void = { _ in }
    var onOpen: (String) -> Void = { _ in }
    /// Backspace at the very start, which goes back to the title.
    var onDeleteAtStart: () -> Void = {}
    /// How wide the text is, and when that changes.
    private(set) var room: CGFloat = 0
    var onWidth: () -> Void = {}
    var bodySize: CGFloat = 17 { didSet { setNeedsLayout() } }

    init() {
        super.init(frame: .zero, textContainer: nil)
        textLayoutManager?.delegate = fragments
        backgroundColor = .clear
        textContainer.lineFragmentPadding = 0
        contentInsetAdjustmentBehavior = .never
        keyboardDismissMode = .interactive
        alwaysBounceVertical = true
        isFindInteractionEnabled = true
        // "---" is a line across, not a long dash.
        smartDashesType = .no
        accessibilityLabel = "Note"
        placeholder.textColor = .placeholderText
        placeholder.isAccessibilityElement = false
        addSubview(placeholder)
        addSubview(title)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setHeader(_ configuration: some UIContentConfiguration) {
        if let header { header.configuration = configuration } else {
            let view = configuration.makeContentView()
            view.backgroundColor = .clear
            addSubview(view)
            header = view
        }
        setNeedsLayout()
    }

    /// What comes after the text.
    func setFooter(_ configuration: (some UIContentConfiguration)?) {
        if let configuration, let footer { footer.configuration = configuration } else if let configuration {
            let view = configuration.makeContentView()
            view.backgroundColor = .clear
            addSubview(view)
            footer = view
        } else {
            guard footer != nil else { return }
            footer?.removeFromSuperview()
            footer = nil
        }
        setNeedsLayout()
    }

    // MARK: Layout

    override func layoutSubviews() {
        plan = PaperPlan(in: bounds.size, bodySize: bodySize, ratio: paper?.ratio, shows: shows)
        let side = plan.side, width = plan.column
        var under: CGFloat = 0
        if width > 0 {
            var y: CGFloat = 4
            func place(_ view: UIView, _ height: CGFloat) {
                let frame = CGRect(x: side, y: y, width: width, height: ceil(height))
                if view.frame != frame { view.frame = frame }
                y += frame.height
            }
            let above = headerIsAbove ? header : nil, below = headerIsAbove ? nil : header
            func placeHeader(_ view: UIView) {
                place(view, view.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                         withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
            }
            if let above { placeHeader(above); y += 10 }
            place(title, title.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            if let below { y += 6; placeHeader(below) }
            y += 16
            (sheetTop, end) = (y, 0)
            if let page = plan.page {
                if plan.isBeside { end = y + page.height + 24 } else { y += page.height + 20 }
            }
            under = footer.map { ceil($0.systemLayoutSizeFitting(CGSize(width: plan.textWidth, height: UIView.layoutFittingCompressedSize.height), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height) } ?? 0
            if hidesText { end = y + (under > 0 ? under + 24 : 4) }
            let insets = UIEdgeInsets(top: hidesText ? y + 100_000 : y, left: plan.textLeft, bottom: under > 0 ? under + 24 + footerGap : 24, right: bounds.width - plan.textLeft - plan.textWidth)
            if textContainerInset != insets { textContainerInset = insets }
            if room != plan.textWidth {
                room = plan.textWidth
                onWidth()
            }
            placeholder.frame = CGRect(x: plan.textLeft, y: insets.top, width: room, height: placeholder.sizeThatFits(CGSize(width: room, height: .greatestFiniteMagnitude)).height)
        }
        super.layoutSubviews()
        if hidesText ? contentSize.height != least : contentSize.height < least { contentSize.height = least }
        layoutSheet()
        if let footer { footer.frame = CGRect(x: plan.textLeft, y: hidesText ? end - under - 24 : textHeight - textContainerInset.bottom + footerGap, width: plan.textWidth, height: under) }
        layoutChecks()
        layoutPictures()
        layoutTables()
        placeCell()
    }

    /// UIKit can hold on to the size the page had before its text was laid out, a line or two. A long note then doesn't scroll, and
    /// jumps back to its top. So it's never less than the text laid out so far.
    override var contentSize: CGSize {
        get { super.contentSize }
        set { super.contentSize = CGSize(width: newValue.width, height: hidesText ? least : max(newValue.height, least)) }
    }

    /// An empty line at the end, which most transcripts have, is room enough.
    private var footerGap: CGFloat { textStorage.mutableString.hasSuffix("\n") ? 2 : 20 }

    private var least: CGFloat { hidesText ? end : max(end, textHeight) }

    /// The page under the title, or beside the text, where it stays in sight as the text scrolls by.
    private func layoutSheet() {
        guard let paper, let size = plan.page else {
            sheet?.isHidden = true
            if window != nil { lightsSheet = false }
            return
        }
        let view: NotePaperView
        if let sheet { view = sheet } else {
            view = NotePaperView()
            view.menu = { [weak self] in self?.pictureMenu($0) }
            view.onTap = { [weak self] in self?.onOpenPicture($0, $1) }
            addSubview(view)
            sheet = view
        }
        var y = sheetTop
        let top = contentOffset.y + contentInset.top + 6
        if plan.isBeside, size.height + 30 < bounds.height - contentInset.top { y = max(y, min(top, contentSize.height - 24 - size.height)) }
        view.isHidden = false
        view.whole = size.width * paper.ratio
        view.frame = CGRect(origin: CGPoint(x: plan.side, y: y), size: size)
        view.show(paper.image, from: pictureSource(), scale: traitCollection.displayScale)
        if lightsSheet, window != nil {
            lightsSheet = false
            view.light()
        }
    }

    private var textHeight: CGFloat {
        guard let height = textLayoutManager?.usageBoundsForTextContainer.maxY, height.isFinite else { return 0 }
        // What there is to say while it's empty can take more lines.
        return ceil(max(height, placeholder.isHidden ? 0 : placeholder.frame.height) + textContainerInset.top + textContainerInset.bottom)
    }

    /// The paragraphs on screen, with where they are in the page.
    private func visibleFragments(_ body: (NoteFragment, CGRect) -> Void) {
        guard let manager = textLayoutManager, let start = manager.textViewportLayoutController.viewportRange?.location else { return }
        let end = bounds.maxY
        manager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { f in
            let frame = f.layoutFragmentFrame.offsetBy(dx: textContainerInset.left, dy: textContainerInset.top)
            if let f = f as? NoteFragment { body(f, frame) }
            return frame.minY < end
        }
    }

    private func layoutChecks() {
        var used = 0
        let size = min(30, round(bodySize * 1.06))
        visibleFragments { f, frame in
            guard case .check(let done) = f.mark, let at = f.markOrigin, let manager = textLayoutManager else { return }
            let view: CheckMark
            if used < checks.count { view = checks[used] } else {
                view = CheckMark()
                checks.append(view)
                addSubview(view)
            }
            used += 1
            view.isHidden = false
            view.location = manager.offset(from: manager.documentRange.location, to: f.rangeInElement.location)
            // Level with the middle of the small letters' line.
            let box = CGRect(x: frame.minX + at.x, y: frame.minY + at.y - bodySize * 0.33 - size / 2, width: size, height: size)
            (view.bounds.size, view.center) = (box.size, CGPoint(x: box.midX, y: box.midY))
            view.set(done: done, animated: ticked == view.location)
            if ticked == view.location { ticked = nil }
        }
        for view in checks.dropFirst(used) { view.isHidden = true }
    }

    // MARK: Tables

    /// The page or a cell in it has the keyboard.
    var isWriting: Bool { isFirstResponder || cell.isFirstResponder }

    /// Puts each table in sight over its lines, and the one being written in wherever it is.
    func layoutTables() {
        guard let manager = textLayoutManager else { return }
        var old = tables, shown: [NoteTableView] = []
        func show(_ grid: NoteGrid, _ location: Int, _ top: CGFloat) {
            guard !shown.contains(where: { $0.grid === grid }) else { return }
            let view: NoteTableView
            if let i = old.firstIndex(where: { $0.grid === grid }) { view = old.remove(at: i) } else {
                view = NoteTableView(grid, page: self)
                addSubview(view)
            }
            shown.append(view)
            view.location = location
            // The text view colours in every line that's selected with its ending, which the last of a table that ends the selection isn't.
            let isSelected = selectedRange.length > 0 && selectedRange.location <= location && NSMaxRange(selectedRange) == location + grid.table.contents.length
            view.lay(at: CGPoint(x: textContainerInset.left, y: top), visible: bounds, selection: isSelected ? tintColor.withAlphaComponent(0.2) : nil)
        }
        if let open = openTable(), open.isOpen, let grid = open.grid, let range = open.range, let top = tableTop(range.location) { show(grid, range.location, top) }
        visibleFragments { f, frame in
            guard let text = (f.textElement as? NSTextParagraph)?.attributedString, text.length > 0, let row = text.attribute(.noteTable, at: 0, effectiveRange: nil) as? NoteTableRow,
                  let at = NoteTables.table(at: manager.offset(from: manager.documentRange.location, to: f.rangeInElement.location), in: textStorage) else { return }
            show(row.grid, at.range.location, frame.minY - (row.index.map(row.grid.lineTop) ?? row.grid.lineHeight(0)))
        }
        // The cell being written in goes with its table, or it would lose the keyboard.
        if let grid = openTable()?.grid, let now = shown.first(where: { $0.grid === grid }), old.contains(where: { $0.scroller === cell.superview }) { now.scroller.addSubview(cell) }
        for view in old { view.removeFromSuperview() }
        tables = shown
    }

    private func tableTop(_ location: Int) -> CGFloat? {
        guard let manager = textLayoutManager, let at = manager.location(manager.documentRange.location, offsetBy: location) else { return nil }
        manager.ensureLayout(for: NSTextRange(location: at))
        return manager.textLayoutFragment(for: at).map { $0.layoutFragmentFrame.minY + textContainerInset.top }
    }

    /// Puts the text view for a cell over it, and the handles beside it.
    func placeCell(revealing: Bool = false) {
        guard let open = openTable(), let p = open.place, let grid = open.grid, let table = tables.first(where: { $0.grid === grid }) else { return }
        let frame = grid.frame(p), inset = UIEdgeInsets(top: grid.padding.height, left: grid.padding.width, bottom: 0, right: grid.padding.width)
        if cell.superview !== table.scroller { table.scroller.addSubview(cell) }
        cell.isHidden = false
        if cell.textContainerInset != inset { cell.textContainerInset = inset }
        if cell.frame != frame { cell.frame = frame }
        if revealing, grid.overflow > 0 {
            let x = grid.scroll, to = frame.minX < x ? frame.minX : frame.maxX > x + grid.room ? min(frame.minX, frame.maxX - grid.room) : x
            if to != x { table.scroller.setContentOffset(CGPoint(x: to, y: 0), animated: false) }
        }
        placeHandles()
    }

    func placeHandles() {
        guard let open = openTable(), let p = open.place, let grid = open.grid, let table = tables.first(where: { $0.grid === grid }) else { return }
        let frame = grid.frame(p).offsetBy(dx: table.frame.minX - grid.scroll, dy: table.frame.minY), left = max(frame.minX, table.frame.minX), right = min(frame.maxX, table.frame.maxX)
        for handle in tableHandles {
            if handle.superview !== self { addSubview(handle) }
            switch handle.kind {
            case .row:
                let x = table.frame.minX - 9
                handle.isHidden = false
                handle.place(target: CGRect(x: max(0, x - 24), y: frame.midY - 22, width: 44, height: 44), mark: CGPoint(x: x, y: frame.midY))
            case .column:
                let mark = CGPoint(x: (left + right) / 2, y: table.frame.minY + grid.tops[0] - 8)
                handle.isHidden = right - left < 24
                handle.place(target: CGRect(x: mark.x - 22, y: mark.y - 32, width: 44, height: 44), mark: mark)
            }
        }
    }

    /// The field keeps the keyboard, out of sight, until something else has it: the keyboard would come down and up again.
    func removeCell() {
        for handle in tableHandles { handle.removeFromSuperview() }
        cell.isHidden = true
        setNeedsLayout()
        Task { if openTable()?.isOpen != true { cell.removeFromSuperview() } }
    }

    /// The table at a point in the page.
    func table(at point: CGPoint) -> NoteTableView? { tables.first { $0.frame.contains(point) } }

    /// What's touched in a table is a cell, not the text its Markdown is in.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if isEditable, g.view === self, !(g is UIPanGestureRecognizer), table(at: g.location(in: self)) != nil { return false }
        return super.gestureRecognizerShouldBegin(g)
    }

    /// The title and what's under it, or over it.
    var beforeText: [UIView] {
        let under: [UIView] = header.map { [$0] } ?? []
        return headerIsAbove ? under + [title] : [title] + under
    }
    /// The page as VoiceOver goes through it, when it's more than text.
    var paperElements: [UIView]? {
        guard paper != nil else { return nil }
        return beforeText + [sheet].compactMap { $0?.isHidden == false ? $0 : nil } + (hidesText ? [] : [self])
    }
    var afterText: [UIView] { footer.map { [$0] } ?? [] }
    /// Cells for VoiceOver, for the page to put among its elements.
    var tableElements: [Any] { tables.flatMap { $0.elements() } }

    /// Puts each image in sight in the room above its line's text. Views stay with their image while the page scrolls and changes.
    private func layoutPictures() {
        guard let manager = textLayoutManager else { return }
        var old = pictures
        pictures = []
        visibleFragments { f, frame in
            guard let text = (f.textElement as? NSTextParagraph)?.attributedString, text.length > 0, let picture = text.attribute(.noteImage, at: 0, effectiveRange: nil) as? NoteImage else { return }
            let view: NotePictureView
            if let i = old.firstIndex(where: { $0.id == picture.id }) { view = old.remove(at: i) } else {
                view = spare.popLast() ?? NotePictureView()
                view.menu = { [weak self] in self?.pictureMenu($0) }
                view.onTap = { [weak self] in self?.onOpenPicture($0, $1) }
                // Under the cursor and the selection.
                if view.superview == nil { insertSubview(view, at: 0) }
            }
            pictures.append(view)
            view.location = manager.offset(from: manager.documentRange.location, to: f.rangeInElement.location)
            view.frame = CGRect(origin: CGPoint(x: frame.minX, y: frame.minY + NoteImages.margin(bodySize)), size: shape(picture.id))
            view.isHidden = false
            view.show(picture, from: pictureSource(), scale: traitCollection.displayScale)
        }
        for view in old {
            view.clear()
            view.isHidden = true
            if spare.count < 4 { spare.append(view) } else { view.removeFromSuperview() }
        }
    }

    /// Images are behind the text, so that a selection shows over them, but it's they that are touched.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        // The handles of a selection beside one come first.
        if isFirstResponder, selectedRange.length > 0, let r = selectedTextRange, [r.start, r.end].contains(where: { caretRect(for: $0).insetBy(dx: -22, dy: -14).contains(point) }) { return hit }
        // A handle reaches over the cell beside it, whose words come first.
        if hit is NoteTableHandle, !cell.isHidden, cell.superview != nil, cell.convert(cell.bounds, to: self).contains(point) { return cell.hitTest(convert(point, to: cell), with: event) ?? hit }
        return picture(at: point) ?? hit
    }

    func picture(at point: CGPoint) -> NotePictureView? { pictures.first { $0.frame.contains(point) } }
    func picture(_ id: UUID, near location: Int) -> NotePictureView? { pictures.filter { $0.id == id }.min { abs($0.location - location) < abs($1.location - location) } }
    func retryPictures() { for v in pictures + [sheet].compactMap(\.self) where v.trouble != nil || v.isLate { v.load() } }

    /// The line of the checkbox at a point, allowing for a finger.
    func check(at point: CGPoint) -> Int? {
        checks.first { !$0.isHidden && $0.frame.insetBy(dx: -12, dy: -9).contains(point) }?.location
    }

    /// Where a link under a point goes.
    func link(at point: CGPoint) -> String? {
        guard let range = characterRange(at: point) else { return nil }
        var i = offset(from: beginningOfDocument, to: range.start)
        // The room for a file's symbol belongs to the hidden bracket before its name.
        if i + 1 < textStorage.length, textStorage.mutableString.character(at: i) == 91, textStorage.attribute(.noteFile, at: i + 1, effectiveRange: nil) != nil { i += 1 }
        guard i < textStorage.length else { return nil }
        // A file's symbol is to the left of its name.
        let file = textStorage.attribute(.noteFile, at: i, effectiveRange: nil) as? UUID, r = firstRect(for: range)
        guard r.insetBy(dx: -6, dy: -6).union(file == nil ? r : r.offsetBy(dx: -NoteImages.symbolRoom(bodySize), dy: 0)).contains(point) else { return nil }
        if let file { return AttachmentLink.url(file) }
        return textStorage.attribute(.noteLink, at: i, effectiveRange: nil) as? String
    }

    /// The boxes and links in sight, which are only drawn, as VoiceOver's actions.
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            guard let manager = textLayoutManager else { return nil }
            var out: [UIAccessibilityCustomAction] = []
            visibleFragments { f, _ in
                guard let text = (f.textElement as? NSTextParagraph)?.attributedString else { return }
                if isEditable, case .check(let done) = f.mark {
                    let location = manager.offset(from: manager.documentRange.location, to: f.rangeInElement.location)
                    out.append(UIAccessibilityCustomAction(name: "\(done ? "Untick" : "Tick") \(Note.plainText(text.string) ?? "Empty Item")") { [weak self] _ in self?.onTick(location); return true })
                }
                if text.length > 0, let picture = text.attribute(.noteImage, at: 0, effectiveRange: nil) as? NoteImage {
                    let location = manager.offset(from: manager.documentRange.location, to: f.rangeInElement.location), which = picture.alt.isEmpty ? "" : ", \(picture.alt)"
                    var actions = [("Open Image", false)]
                    if self.picture(picture.id, near: location)?.failure != nil { actions.append(("Retry Sending Image", true)) }
                    for (name, onStatus) in actions {
                        out.append(UIAccessibilityCustomAction(name: name + which) { [weak self] _ in
                            guard let self, let v = self.picture(picture.id, near: location) else { return false }
                            self.onOpenPicture(v, onStatus)
                            return true
                        })
                    }
                }
                text.enumerateAttribute(.noteFile, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                    guard let id = value as? UUID else { return }
                    out.append(UIAccessibilityCustomAction(name: "Open \((text.string as NSString).substring(with: range))") { [weak self] _ in self?.onOpen(AttachmentLink.url(id)); return true })
                }
                text.enumerateAttribute(.noteLink, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                    guard let link = value as? String else { return }
                    out.append(UIAccessibilityCustomAction(name: "Open \((text.string as NSString).substring(with: range))") { [weak self] _ in self?.onOpen(link); return true })
                }
            }
            return out
        }
        set {}
    }

    /// Read out, an image is what it shows rather than its address, a link its words, and a box whether it's checked. While I'm typing it's the text as it is, which the cursor is in.
    override var accessibilityValue: String? {
        get {
            guard !isFirstResponder, let text else { return super.accessibilityValue }
            return RecordLink.outside(withoutTables(text)).replacing(/(!?)\[([^\]\n]*)\]\(bureau:\/\/attachment\/[0-9a-fA-F-]{36}\)/) {
                let kind = $0.1.isEmpty ? "File" : "Image"
                return $0.2.isEmpty ? kind : "\(kind): \($0.2)"
            }.replacing(#/^([ \t>]*)[-*+] \[([ xX])\] /#.anchorsMatchLineEndings()) { "\($0.1)\($0.2 == " " ? "Unchecked" : "Checked"), " }
        }
        set { super.accessibilityValue = newValue }
    }

    /// A table's cells are read one by one, after the text.
    private func withoutTables(_ text: String) -> String {
        let s = NSMutableString(string: text)
        var found: [(NSRange, NoteGrid)] = []
        textStorage.enumerateAttribute(.noteTable, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
            guard value != nil, let t = NoteTables.table(at: range.location, in: textStorage), found.last?.0.location != t.range.location else { return }
            found.append((NSRange(location: t.range.location, length: t.grid.table.contents.length), t.grid))
        }
        for (range, grid) in found.reversed() where NSMaxRange(range) <= s.length { s.replaceCharacters(in: range, with: "Table, \(grid.table.rowCount) rows, \(grid.table.columns) columns") }
        return s as String
    }

    func textRange(_ r: NSRange) -> UITextRange? {
        guard let a = position(from: beginningOfDocument, offset: r.location), let b = position(from: a, offset: r.length) else { return nil }
        return textRange(from: a, to: b)
    }

    // MARK: Keys and the edit menu

    override var keyCommands: [UIKeyCommand]? {
        // Also asked while the title, which is in it, has the keyboard.
        guard isEditable, isFirstResponder, markedTextRange == nil else { return super.keyCommands }
        let tabs = [UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(tab)), UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(backTab))]
        // While `>>` has a list open, they're its.
        let list = choosesWithKeys() ? [UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(chooseUp)), UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(chooseDown)),
                                        UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(chooseNone))] : []
        for c in tabs + list { c.wantsPriorityOverSystemBehavior = true }
        return (super.keyCommands ?? []) + tabs + list
    }

    var choosesWithKeys: () -> Bool = { false }
    /// By how many rows, or nil to close the list.
    var onChoose: (Int?) -> Void = { _ in }
    @objc private func chooseUp() { onChoose(-1) }
    @objc private func chooseDown() { onChoose(1) }
    @objc private func chooseNone() { onChoose(nil) }

    @objc private func tab() { onTab(1) }
    @objc private func backTab() { onTab(-1) }

    /// Set while writing ends, when it takes no cursor.
    var isLeaving = false
    override var canBecomeFirstResponder: Bool { !isLeaving && super.canBecomeFirstResponder }

    override func toggleBoldface(_ sender: Any?) { onWrap("**") }
    override func toggleItalics(_ sender: Any?) { onWrap("*") }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(toggleBoldface(_:)) || action == #selector(toggleItalics(_:)) { return isEditable && isFirstResponder }
        if action == #selector(paste(_:)), isEditable, isFirstResponder, UIPasteboard.general.hasImages || UIPasteboard.general.hasWords { return true }
        if action == #selector(pasteAndMatchStyle(_:)) { return isEditable && isFirstResponder && UIPasteboard.general.hasWords }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        if isEditable, selectedRange.length > 0, let url = NoteEditor.address(on: .general), onPasteLink(url) { return }
        if isEditable, onPasteFiles() || onPaste(false) { return }
        super.paste(sender)
    }

    override func pasteAndMatchStyle(_ sender: Any?) { if !onPaste(true) { super.pasteAndMatchStyle(sender) } }

    override func copy(_ sender: Any?) {
        guard let items = copied() else { return super.copy(sender) }
        UIPasteboard.general.set(items)
    }

    override func cut(_ sender: Any?) {
        guard isEditable, markedTextRange == nil, let items = copied() else { return super.cut(sender) }
        // UIKit would put the words there as they are first.
        UIPasteboard.general.set(items)
        super.deleteBackward()
    }

    /// The selection's Markdown as it's written, and the same formatted for other apps.
    private func copied() -> [(type: String, text: String)]? {
        guard selectedRange.length > 0, let text else { return nil }
        return NoteCopy.items(text, MarkdownEditing.copied(text, selectedRange))
    }

    let undo = NoteUndo()
    override var undoManager: UndoManager? { undo }

    // Not every way of typing (dictation, some keyboards) asks the delegate first.
    override func insertText(_ new: String) {
        if new == "\n", markedTextRange == nil, onReturn(selectedRange) { return }
        super.insertText(new)
    }

    override func unmarkText() {
        super.unmarkText()
        onComposed()
    }

    override func deleteBackward() {
        if selectedRange.length == 0, markedTextRange == nil {
            if selectedRange.location == 0 { onDeleteAtStart(); return }
            if onDeleteMark(selectedRange.location) { return }
        }
        super.deleteBackward()
    }
}

/// The title, on as many lines as it needs. Return goes on to the text.
final class NoteTitleView: UITextView {
    let placeholder = UILabel()
    var onComposed: () -> Void = {}
    /// Tab goes on to the text, as Return does.
    var onTab: () -> Void = {}

    override var keyCommands: [UIKeyCommand]? {
        guard isEditable, isFirstResponder, markedTextRange == nil else { return super.keyCommands }
        let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(tab))
        tab.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [tab]
    }

    @objc private func tab() { onTab() }

    override func copy(_ sender: Any?) { if let selectedTextRange, let words = text(in: selectedTextRange), !words.isEmpty { UIPasteboard.general.set(NoteCopy.title(words)) } }

    override func cut(_ sender: Any?) {
        guard isEditable, markedTextRange == nil, selectedRange.length > 0 else { return super.cut(sender) }
        copy(sender)
        super.deleteBackward()
    }

    override func unmarkText() {
        super.unmarkText()
        onComposed()
    }

    init() {
        super.init(frame: .zero, textContainer: nil)
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        returnKeyType = .next
        accessibilityLabel = "Title"
        placeholder.text = "Title"
        placeholder.textColor = .placeholderText
        placeholder.isAccessibilityElement = false
        addSubview(placeholder)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// New York at the mockup's size, following the reader's; the journal's is a light italic.
    func style(isJournal: Bool) {
        let size = UIFontMetrics(forTextStyle: .title1).scaledValue(for: isJournal ? 34 : 28, compatibleWith: traitCollection)
        var d = UIFont.systemFont(ofSize: size, weight: isJournal ? .regular : .semibold).fontDescriptor
        d = d.withDesign(.serif) ?? d
        if isJournal { d = d.withSymbolicTraits(.traitItalic) ?? d }
        font = UIFont(descriptor: d, size: size)
        textColor = UIColor(Palette.ink)
        placeholder.font = font
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholder.frame = CGRect(x: 0, y: 0, width: bounds.width, height: placeholder.font.lineHeight)
    }

    override func insertText(_ new: String) {
        // Not every way of typing asks the delegate first.
        if new == "\n", markedTextRange == nil { _ = delegate?.textView?(self, shouldChangeTextIn: selectedRange, replacementText: new) } else { super.insertText(new) }
    }
}
