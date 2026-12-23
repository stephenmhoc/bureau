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

    // MARK: Layout

    /// The longest line that's comfortable to read, or the margins of a narrow page.
    private var side: CGFloat { max(bounds.width < 500 ? 20 : 40, (bounds.width - bodySize * 40) / 2) }

    override func layoutSubviews() {
        let side = side, width = bounds.width - side * 2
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
            let insets = UIEdgeInsets(top: y, left: side, bottom: 24, right: side)
            if textContainerInset != insets { textContainerInset = insets }
            if room != width {
                room = width
                onWidth()
            }
            placeholder.frame = CGRect(x: side, y: y, width: width, height: placeholder.font.lineHeight)
        }
        super.layoutSubviews()
        layoutChecks()
        layoutPictures()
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
        return picture(at: point) ?? hit
    }

    func picture(at point: CGPoint) -> NotePictureView? { pictures.first { $0.frame.contains(point) } }
    func picture(_ id: UUID, near location: Int) -> NotePictureView? { pictures.filter { $0.id == id }.min { abs($0.location - location) < abs($1.location - location) } }
    func retryPictures() { for v in pictures where v.trouble != nil { v.load() } }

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

    /// Read out, an image is what it shows rather than its address. While I'm typing it's the text as it is, which the cursor is in.
    override var accessibilityValue: String? {
        get {
            guard !isFirstResponder, let text, text.contains(AttachmentLink.prefix) else { return super.accessibilityValue }
            return text.replacing(/(!?)\[([^\]\n]*)\]\(bureau:\/\/attachment\/[0-9a-fA-F-]{36}\)/) {
                let kind = $0.1.isEmpty ? "File" : "Image"
                return $0.2.isEmpty ? kind : "\(kind): \($0.2)"
            }
        }
        set { super.accessibilityValue = newValue }
    }

    /// A tap on a table's row that's drawn goes to the letter that shows there.
    override func closestPosition(to point: CGPoint) -> UITextPosition? {
        let p = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        guard let manager = textLayoutManager, let f = manager.textLayoutFragment(for: p) as? NoteFragment, let row = f.row,
              f.layoutFragmentFrame.minY <= p.y, p.y < f.layoutFragmentFrame.maxY else { return super.closestPosition(to: point) }
        let start = manager.offset(from: manager.documentRange.location, to: f.rangeInElement.location)
        return position(from: beginningOfDocument, offset: start + row.character(at: CGPoint(x: p.x, y: p.y - f.layoutFragmentFrame.minY)))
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

    override func toggleBoldface(_ sender: Any?) { onWrap("**") }
    override func toggleItalics(_ sender: Any?) { onWrap("*") }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(toggleBoldface(_:)) || action == #selector(toggleItalics(_:)) { return isEditable && isFirstResponder }
        if action == #selector(paste(_:)), isEditable, isFirstResponder, UIPasteboard.general.hasImages { return true }
        if action == #selector(pasteAndMatchStyle(_:)) { return isEditable && isFirstResponder && UIPasteboard.general.hasStrings }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        if isEditable, selectedRange.length > 0, UIPasteboard.general.hasURLs, let url = UIPasteboard.general.url?.absoluteString, onPasteLink(url) { return }
        if isEditable, onPasteFiles() || onPaste(false) { return }
        super.paste(sender)
    }

    override func pasteAndMatchStyle(_ sender: Any?) { if !onPaste(true) { super.pasteAndMatchStyle(sender) } }

    override func copy(_ sender: Any?) {
        guard let items = copied() else { return super.copy(sender) }
        UIPasteboard.general.setItems([items])
    }

    override func cut(_ sender: Any?) {
        let items = copied()
        super.cut(sender)
        if let items { UIPasteboard.general.setItems([items]) }
    }

    /// The selection's Markdown as it's written, and the same formatted for other apps.
    private func copied() -> [String: Any]? {
        guard selectedRange.length > 0, let text else { return nil }
        let range = MarkdownEditing.copied(text, selectedRange)
        return [UTType.utf8PlainText.identifier: (text as NSString).substring(with: range), UTType.html.identifier: Data(MarkdownEditing.formatted(text, range).utf8)]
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
