import AppKit
import BureauCore
import BureauKit
import SwiftUI

/// The page a note is written on: its context line, title and linked to-dos, then the text, all scrolling together.
///
/// It's an `NSTextView`, so spelling, substitutions, Find, dictation and input methods are the Mac's own. `NoteEditor`
/// keeps it in step with the note; this handles the page's layout, the keys, and clicks on boxes and links.
final class NoteTextView: NSTextView {
    weak var editor: NoteEditor?
    let marks = NoteLayoutManager()
    let title: NoteTitleView
    /// What's above and below the title, from SwiftUI: where the note is, and its linked to-dos.
    private var above: NSView?, below: NSView?
    private var aboveHeight: CGFloat = 0, belowHeight: CGFloat = 0
    /// A handwritten note's page, beside the text or above it, and its to-dos, which come after both.
    private(set) var paper: NotePaperView?
    private var foot: NSView?
    private var footHeight: CGFloat = 0
    /// Where the text begins.
    private var top: CGFloat = 0, left: CGFloat = 0
    /// Only the page is showing. The text is there, but isn't laid out.
    private(set) var hidesText = false
    /// What's below the text reaches down to here, and the window to there.
    private var contentHeight: CGFloat = 0, clipHeight: CGFloat = 0
    private var laidOutWidth: CGFloat = -1
    private var wantsFocus = false
    /// Off while the saved choices are put back, so putting them back doesn't save them again.
    private var remembersSettings = false
    private var ticking: CADisplayLink?
    /// Over the table cell being written in, and what shows its row and column.
    private(set) lazy var cell = NoteCellView(page: self)
    private(set) lazy var tableHandles = [NoteTableHandle(.row, page: self), NoteTableHandle(.column, page: self)]
    /// A click or a drag is choosing the selection.
    private(set) var isTracking = false
    /// Where across the page ↑ or ↓ set out from.
    private(set) var movingFrom: CGFloat?
    /// An input method is about to put its text in.
    private(set) var isComposing = false
    var scrolling: NoteTableScroll = .undecided

    /// About 70 characters, the longest line that's still comfortable to read.
    static func measure(_ size: CGFloat) -> CGFloat { (size * 36).rounded() }
    private static let margin: CGFloat = 32
    private static let topMargin: CGFloat = 14
    private static let bottomMargin: CGFloat = 80
    /// Between the page and the text beside it, and the least width for the two together.
    private static let gutter: CGFloat = 28, roomForBoth: CGFloat = 540

    init(title: NoteTitleView) {
        self.title = title
        let storage = NSTextStorage()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(marks)
        marks.addTextContainer(container)
        // A long note only lays out what's on screen.
        marks.allowsNonContiguousLayout = true
        super.init(frame: .zero, textContainer: container)
        autoresizingMask = .width
        isVerticallyResizable = true
        isHorizontallyResizable = false
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        drawsBackground = false
        // `NoteHistory` has Undo.
        allowsUndo = false
        isRichText = false
        importsGraphics = false
        // Markdown sets the type; the font panel can only add attributes nothing keeps.
        usesFontPanel = false
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        isContinuousSpellCheckingEnabled = true
        Self.restore(into: self)
        remembersSettings = true
        selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor]
        setAccessibilityIdentifier("note")
        setAccessibilityLabel("Note")
        addSubview(title)
    }

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        title = NoteTitleView()
        super.init(frame: frame, textContainer: textContainer)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Settings from Edit › Spelling and Substitutions, kept for every note

    private static let settings: [(key: String, get: (NSTextView) -> Bool, set: (NSTextView, Bool) -> Void)] = [
        ("note.checkSpelling", { $0.isContinuousSpellCheckingEnabled }, { $0.isContinuousSpellCheckingEnabled = $1 }),
        ("note.checkGrammar", { $0.isGrammarCheckingEnabled }, { $0.isGrammarCheckingEnabled = $1 }),
        ("note.correctSpelling", { $0.isAutomaticSpellingCorrectionEnabled }, { $0.isAutomaticSpellingCorrectionEnabled = $1 }),
        ("note.smartQuotes", { $0.isAutomaticQuoteSubstitutionEnabled }, { $0.isAutomaticQuoteSubstitutionEnabled = $1 }),
        ("note.smartDashes", { $0.isAutomaticDashSubstitutionEnabled }, { $0.isAutomaticDashSubstitutionEnabled = $1 }),
        ("note.textReplacement", { $0.isAutomaticTextReplacementEnabled }, { $0.isAutomaticTextReplacementEnabled = $1 }),
        ("note.smartCopyPaste", { $0.smartInsertDeleteEnabled }, { $0.smartInsertDeleteEnabled = $1 }),
    ]

    private static func restore(into view: NSTextView) {
        for setting in settings { if let saved = UserDefaults.standard.object(forKey: setting.key) as? Bool { setting.set(view, saved) } }
    }

    private func remember() {
        guard remembersSettings else { return }
        for setting in Self.settings { UserDefaults.standard.set(setting.get(self), forKey: setting.key) }
    }

    override var isContinuousSpellCheckingEnabled: Bool { didSet { remember() } }
    override var isGrammarCheckingEnabled: Bool { didSet { remember() } }
    override var isAutomaticSpellingCorrectionEnabled: Bool { didSet { remember() } }
    override var isAutomaticQuoteSubstitutionEnabled: Bool { didSet { remember() } }
    override var isAutomaticDashSubstitutionEnabled: Bool { didSet { remember() } }
    override var isAutomaticTextReplacementEnabled: Bool { didSet { remember() } }
    override var smartInsertDeleteEnabled: Bool { didSet { remember() } }

    // MARK: The page

    /// The title and what's around it sit inside the text view, where accessibility wouldn't look.
    override func accessibilityChildren() -> [Any]? { (super.accessibilityChildren() ?? []).filter { ($0 as AnyObject) !== cell } + [above, title, below, paper].compactMap { $0 } + (hidesText ? [] : boxElements() + fileElements() + tableElements()) + [foot].compactMap { $0 } }

    /// Only while the page is in a window: the views hold the editor, which holds this, and nothing else would let go.
    private func updateSurroundings() {
        guard let editor else { return }
        if window == nil {
            [above, below, paper, foot].forEach { $0?.removeFromSuperview() }
            (above, below, paper, foot) = (nil, nil, nil, nil)
        } else if above == nil {
            setSurroundings(above: NoteContextLine(editor: editor).environment(editor.library), below: NoteBelowTitle(editor: editor).environment(editor.library))
            pageChanged()
        }
    }

    /// The note's page came, went, or is another one now.
    func pageChanged() {
        guard let editor, window != nil else { return }
        if let id = editor.note?.page {
            if paper == nil {
                // What's after the text goes by where the text ends.
                marks.allowsNonContiguousLayout = false
                marks.delegate = self
                let paper = NotePaperView(page: self)
                addSubview(paper)
                self.paper = paper
                foot = host(NotePageTodos(editor: editor).environment(editor.library)) { [weak self] height in
                    guard let self, abs(height - footHeight) > 0.5 else { return }
                    footHeight = height
                    placeFoot()
                }
            }
            paper?.show(id)
        } else if paper != nil {
            [paper, foot].forEach { $0?.removeFromSuperview() }
            (paper, foot, footHeight) = (nil, nil, 0)
        }
        layOutPage()
        needsDisplay = true
    }

    /// Puts what comes after the text there, and makes the page tall enough for it.
    fileprivate func placeFoot() {
        guard let foot, let paper, let container = textContainer else {
            contentHeight = 0
            return fill()
        }
        if !hidesText { marks.ensureLayout(for: container) }
        let text = hidesText ? 0 : top + max(marks.usedRect(for: container).maxY, 24), y = max(text, paper.isHidden ? 0 : paper.frame.maxY) + 22
        foot.frame = NSRect(x: title.frame.minX, y: y, width: title.frame.width, height: max(1, footHeight))
        contentHeight = y + footHeight + 40
        fill()
    }

    private func setSurroundings(above: some View, below: some View) {
        self.above = host(above) { [weak self] height in
            guard let self, abs(height - aboveHeight) > 0.5 else { return }
            aboveHeight = height
            layOutPage()
        }
        self.below = host(below) { [weak self] height in
            guard let self, abs(height - belowHeight) > 0.5 else { return }
            belowHeight = height
            layOutPage()
        }
    }

    private func host(_ view: some View, height: @escaping (CGFloat) -> Void) -> NSView {
        let measured = NSHostingView(rootView: view
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height($0) })
        measured.sizingOptions = []
        measured.safeAreaRegions = []
        addSubview(measured)
        return measured
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if size.width != laidOutWidth { layOutPage() }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
        guard let clip = superview as? NSClipView else { return }
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(fillClip), name: NSView.frameDidChangeNotification, object: clip)
        fillClip()
    }

    /// The page reaches the bottom of the window, so a click below a short note's text lands in it.
    @objc private func fillClip() {
        guard let clip = superview as? NSClipView else { return }
        clipHeight = max(0, clip.bounds.height - clip.contentInsets.top - clip.contentInsets.bottom)
        fill()
    }

    private func fill() {
        let height = max(clipHeight, contentHeight)
        guard minSize.height != height else { return }
        minSize = NSSize(width: 0, height: height)
        sizeToFit()
    }

    /// The inset is the same above and below, so the origin moves the text down below the header.
    override var textContainerOrigin: NSPoint { NSPoint(x: left, y: top) }

    func layOutPage() {
        guard let editor, bounds.width > 0 else { return }
        // What's above the text has its height a moment later, which moves the text.
        defer { editor.settle() }
        // Centred whenever there's room, with a margin that never goes below the minimum.
        let measure = Self.measure(editor.styler.size)
        // A handwritten note can have its page beside the text, and then is as wide as the two.
        let mode = paper == nil ? .text : editor.shows, room = bounds.width - Self.margin * 2, isBeside = mode == .both && room >= Self.roomForBoth
        let shape = paper?.shape ?? .zero, tall = shape.height / max(shape.width, 1)
        let widest = isBeside ? measure + Self.gutter + 440 : mode == .page ? (measure * 1.25).rounded() : measure
        let side = max(Self.margin, ((bounds.width - widest) / 2).rounded()), whole = min(widest, bounds.width - side * 2)
        guard whole > 0 else { return }
        var width = whole
        var y = Self.topMargin
        above?.frame = NSRect(x: side, y: y, width: whole, height: max(1, aboveHeight))
        y += aboveHeight > 0 ? aboveHeight + 6 : 0
        let titleHeight = title.height(width: whole)
        title.frame = NSRect(x: side, y: y, width: whole, height: titleHeight)
        y += titleHeight + (belowHeight > 0 ? 8 : 0)
        below?.frame = NSRect(x: side, y: y, width: whole, height: max(1, belowHeight))
        y += belowHeight + editor.styler.size * 0.7
        var x = side
        if let paper, mode != .text {
            y += 4
            let wide = isBeside ? min(max(whole * 0.42, 220), 440).rounded() : whole
            paper.frame = NSRect(x: side, y: y, width: wide, height: (wide * tall).rounded())
            if isBeside { x = side + wide + Self.gutter; width = whole - wide - Self.gutter } else { y = paper.frame.maxY + 22 }
        }
        paper?.isHidden = mode == .text
        defer { placeFoot() }
        let widthChanged = textContainer?.size.width != width, hides = mode == .page
        guard laidOutWidth != bounds.width || top != y || left != x || hidesText != hides || widthChanged else { return }
        laidOutWidth = bounds.width
        (top, left) = (y, x)
        if hidesText != hides { hideText(hides) }
        textContainer?.size.width = width
        if widthChanged { editor.pageWidthChanged() }
        textContainerInset = NSSize(width: side, height: (top + Self.bottomMargin) / 2)
        invalidateTextContainerOrigin()
        // All of it, or marks like a spelling underline can stay where the text used to be.
        marks.invalidateDisplay(forCharacterRange: NSRange(location: 0, length: textStorage?.length ?? 0))
        needsDisplay = true
    }

    /// With no room in its container only a line of the text is laid out, and that isn't drawn, clicked or typed in.
    private func hideText(_ hides: Bool) {
        let hadKeyboard = window?.firstResponder === self || window?.firstResponder === cell
        if hides {
            if hadKeyboard { window?.makeFirstResponder(nil) }
            // Nothing is done to a selection that can't be seen.
            editor?.tables.settle()
            setSelectedRange(NSRange(location: NSMaxRange(selectedRange()), length: 0))
        }
        hidesText = hides
        textContainer?.size.height = hides ? 0.5 : .greatestFiniteMagnitude
        isEditable = !hides && editor?.isEditable == true
        isSelectable = !hides
        // ⌘Z still finds what I wrote, and shows it.
        if hides, hadKeyboard { window?.makeFirstResponder(self) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !hidesText else { return }
        super.draw(dirtyRect)
        guard let editor, isEditable, textStorage?.length == 0, !hasMarkedText() else { return }
        // Nobody has read the page yet, which isn't for me to do, though I can.
        let words = editor.note?.isUnread == true ? "Not transcribed yet. You can also type what it says." : "Start writing", size = textContainer?.size.width ?? 0
        (words as NSString).draw(with: NSRect(origin: textContainerOrigin, size: NSSize(width: size, height: 200)), options: .usesLineFragmentOrigin,
                                 attributes: [.font: editor.styler.body, .foregroundColor: NSColor.tertiaryLabelColor])
    }

    // MARK: Focus

    /// With only the page showing, for Quick Look's panel, which asks whoever has the keyboard.
    override var acceptsFirstResponder: Bool { hidesText || super.acceptsFirstResponder }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became, !hidesText { editor?.focusChanged(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        // Whatever is being composed is kept as typed.
        commitComposing()
        let resigned = super.resignFirstResponder()
        if resigned { editor?.focusChanged(false) }
        return resigned
    }

    /// Composing that's given up, or ends without a change, isn't reported as one, and text may be waiting to come in.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        isComposing = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        isComposing = false
        if !hasMarkedText() { composingEnded() }
    }

    override func unmarkText() {
        super.unmarkText()
        composingEnded()
    }

    private func composingEnded() {
        // Once the input method has finished what it's doing.
        DispatchQueue.main.async { [weak self] in
            guard let self, !hasMarkedText() else { return }
            editor?.takeIn()
        }
    }

    /// Keeps what an input method is composing as it stands, such as before saving on quitting.
    func commitComposing() {
        guard hasMarkedText() else { return }
        unmarkText()
        inputContext?.discardMarkedText()
        didChangeText()
    }

    func focusWhenReady() {
        if let window { window.makeFirstResponder(self) } else { wantsFocus = true }
    }

    @objc private func windowWillClose() { editor?.flush() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        updateSurroundings()
        if window == nil { editor?.files.release() }
        if let window { NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: window) }
        editor?.settle()
        guard let window, wantsFocus else { return }
        wantsFocus = false
        // After the view it's in has finished appearing.
        DispatchQueue.main.async { [weak self] in if let self, self.window === window { window.makeFirstResponder(self) } }
    }

    // MARK: Keys

    private var isPlainCaret: Bool { isEditable && !hasMarkedText() && selectedRange().length == 0 }

    override func insertNewline(_ sender: Any?) {
        if editor?.linking.key(.take) == true { return }
        // Return on an image goes on below it, rather than replacing it.
        if isEditable, let image = selectedImage {
            setSelectedRange(NSRange(location: NSMaxRange(image.range), length: 0))
            return super.insertNewline(sender)
        }
        guard isEditable, !hasMarkedText(), let editor else { return super.insertNewline(sender) }
        editor.catchUp()
        if isPlainCaret, finishDashes() { return }
        guard let edit = MarkdownEditing.newline(editor.text, selectedRange()) else { return super.insertNewline(sender) }
        // On an empty item it's no new line, but one level out, or the end of the list.
        editor.apply(edit, name: edit.text.contains(where: \.isNewline) ? NoteHistory.typing : "Outdent")
        scrollRangeToVisible(selectedRange())
    }

    /// ⇧Return and ⌥Return make a line without carrying a list on. AppKit's own line separator isn't Markdown.
    override func insertLineBreak(_ sender: Any?) { super.insertNewline(sender) }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { super.insertNewline(sender) }

    override func insertTab(_ sender: Any?) {
        if editor?.linking.key(.take) == true { return }
        editor?.catchUp()
        if isEditable, !hasMarkedText(), let editor, let edit = MarkdownEditing.indent(editor.text, selectedRange(), by: 1) {
            editor.apply(edit, name: "Indent")
        } else if hasMarkedText() || editor.map({ !$0.isInList || MarkdownEditing.isInCode($0.text, at: selectedRange().location) }) ?? true {
            // An item with nothing to go under stays: a tab in the middle of it would be worse.
            super.insertTab(sender)
        }
    }

    /// ⇧Tab moves a list item out, and elsewhere goes up to the title.
    override func insertBacktab(_ sender: Any?) {
        guard isEditable, !hasMarkedText(), let editor else { return super.insertBacktab(sender) }
        editor.catchUp()
        if let edit = MarkdownEditing.indent(editor.text, selectedRange(), by: -1) { editor.apply(edit, name: "Outdent") }
        else if !editor.isInList { title.focusAtEnd() }
    }

    /// ⌫ just after a list's mark, which looks like the start of the line, takes the mark away rather than its space.
    override func deleteBackward(_ sender: Any?) {
        if isEditable, !hasMarkedText(), selectedImage != nil {
            editor?.deleteSelectedImage()
        } else if isPlainCaret, selectedRange().location > 0, isAtLineEdge(start: true), let image = image(on: (string as NSString).lineRange(for: NSRange(location: selectedRange().location - 1, length: 0))) {
            // Joining the lines would break the image, so it's selected first.
            setSelectedRange(image.range)
        } else if isPlainCaret, isAtLineEdge(start: true), !isAtLineEdge(start: false), let table = table(beside: selectedRange().location - 1) {
            setSelectedRange(table)
        } else if isPlainCaret, let editor, let edit = editor.removingMark(at: selectedRange().location) {
            editor.apply(edit, name: "Remove List")
        } else {
            super.deleteBackward(sender)
        }
    }

    override func deleteForward(_ sender: Any?) {
        if isEditable, !hasMarkedText(), selectedImage != nil {
            editor?.deleteSelectedImage()
        } else if isPlainCaret, isAtLineEdge(start: false), let image = image(on: NSRange(location: NSMaxRange((string as NSString).lineRange(for: selectedRange())), length: 0)) {
            setSelectedRange(image.range)
        } else if isPlainCaret, isAtLineEdge(start: false), !isAtLineEdge(start: true), let table = table(beside: NSMaxRange((string as NSString).lineRange(for: selectedRange()))) {
            setSelectedRange(table)
        } else {
            super.deleteForward(sender)
        }
    }

    private func isAtLineEdge(start: Bool) -> Bool {
        let s = string as NSString, at = selectedRange().location
        var from = 0, contents = 0
        s.getLineStart(&from, end: nil, contentsEnd: &contents, for: NSRange(location: at, length: 0))
        return start ? at == from : at == contents
    }

    /// Space looks at the selected image, as in the Finder.
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", event.modifierFlags.isDisjoint(with: [.command, .option, .control]), !hasMarkedText(), let image = selectedImage { return quickLook(image) }
        super.keyDown(with: event)
    }

    override func moveUp(_ sender: Any?) {
        if editor?.linking.key(.up) == true { return }
        if isEditable, selectedRange().length == 0, isOnFirstLine { title.focusAtEnd() } else { vertically { super.moveUp(sender) } }
    }

    override func moveDown(_ sender: Any?) { if editor?.linking.key(.down) != true { vertically { super.moveDown(sender) } } }

    /// Into a table, the cursor goes on from where it was across the page.
    private func vertically(_ move: () -> Void) {
        movingFrom = selectedRange().length == 0 ? caretX : nil
        move()
        movingFrom = nil
    }

    private var caretX: CGFloat {
        let at = selectedRange().location, length = textStorage?.length ?? 0
        guard at < length else { return marks.extraLineFragmentTextContainer != nil || length == 0 ? 0 : marks.lineFragmentUsedRect(forGlyphAt: marks.glyphIndexForCharacter(at: length - 1), effectiveRange: nil).maxX }
        return marks.location(forGlyphAt: marks.glyphIndexForCharacter(at: at)).x
    }

    private var isOnFirstLine: Bool {
        let length = textStorage?.length ?? 0, at = selectedRange().location
        guard length > 0, at > 0 else { return true }
        var line = marks.lineFragmentRect(forGlyphAt: marks.glyphIndexForCharacter(at: min(at, length - 1)), effectiveRange: nil)
        if at == length, marks.extraLineFragmentTextContainer != nil { line = marks.extraLineFragmentRect }
        return line.minY <= marks.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY + 0.5
    }

    /// Esc closes the find bar, then leaves the text. While composing, the input method has it first.
    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() || editor?.linking.key(.leave) == true { return }
        if let scroll = enclosingScrollView, scroll.isFindBarVisible {
            find(.hideFindInterface)
            return
        }
        editor?.onEscape()
    }

    func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        // The next may be in a table, with or without the find bar.
        if [.nextMatch, .previousMatch].contains(action), let editor { editor.finding { performTextFinderAction(item) } } else { performTextFinderAction(item) }
    }

    // MARK: Undo

    @objc func undo(_ sender: Any?) { if !hasMarkedText() { editor?.undoLast() } }
    @objc func redo(_ sender: Any?) { if !hasMarkedText() { editor?.redoNext() } }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let menuItem = item as? NSMenuItem
        switch item.action {
        case #selector(undo(_:)):
            let next = editor?.nextUndo()
            menuItem?.title = next?.title ?? "Undo"
            return next != nil && !hasMarkedText()
        case #selector(redo(_:)):
            let next = editor?.nextRedo()
            menuItem?.title = next?.title ?? "Redo"
            return next != nil && !hasMarkedText()
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    // MARK: Substitutions

    /// Smart quotes and dashes follow the Mac's settings, but not where they'd break Markdown: hyphens that start a line
    /// or run on (a rule, a table), and anything inside code.
    override func handleTextCheckingResults(_ results: [NSTextCheckingResult], forRange range: NSRange, types checkingTypes: NSTextCheckingTypes,
                                            options: [NSSpellChecker.OptionKey: Any] = [:], orthography: NSOrthography, wordCount: Int) {
        super.handleTextCheckingResults(results.filter { !keepsLiteral($0) && !isInTable($0.range) }, forRange: range, types: checkingTypes, options: options,
                                        orthography: orthography, wordCount: wordCount)
    }

    /// A table's cells are checked as they're written in; here only their Markdown is.
    private func isInTable(_ range: NSRange) -> Bool {
        guard let storage = textStorage, range.location < storage.length else { return false }
        return storage.attribute(.noteTable, at: range.location, effectiveRange: nil) != nil
    }

    private func keepsLiteral(_ result: NSTextCheckingResult) -> Bool {
        // Checking takes a moment, and text from another device can move the words meanwhile. The word stays as it was typed.
        if [.dash, .quote, .replacement, .correction].contains(result.resultType), let editor, Date().timeIntervalSince(editor.arrived) < 2 { return true }
        guard result.resultType == .dash || result.resultType == .quote || result.resultType == .replacement else { return false }
        let s = string as NSString, found = result.range
        guard found.location != NSNotFound, NSMaxRange(found) <= s.length else { return true }
        let line = s.lineRange(for: NSRange(location: found.location, length: 0))
        let before = s.substring(with: NSRange(location: line.location, length: found.location - line.location))
        if !before.count(where: { $0 == "`" }).isMultiple(of: 2) || MarkdownEditing.isInCode(string, at: found.location) { return true }
        guard result.resultType == .dash else { return false }
        if before.allSatisfy({ $0 == " " || $0 == "-" }) || before.hasSuffix("-") || before.contains("|") { return true }
        return NSMaxRange(found) < s.length && s.character(at: NSMaxRange(found)) == 45
    }

    // MARK: Boxes and links

    private func character(at point: NSPoint) -> Int? {
        guard let textContainer, let length = textStorage?.length, length > 0 else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = marks.glyphIndex(for: p, in: textContainer)
        guard marks.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).insetBy(dx: -3, dy: -2).contains(p) else { return nil }
        let i = marks.characterIndexForGlyph(at: glyph)
        return i < length ? i : nil
    }

    /// The checkbox at a point, by where its mark starts, and its rectangle in the view.
    private func box(at point: NSPoint) -> (character: Int, rect: NSRect)? {
        guard let textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let line = (string as NSString).lineRange(for: NSRange(location: marks.characterIndexForGlyph(at: marks.glyphIndex(for: p, in: textContainer)), length: 0))
        var found: (Int, NSRect)?
        storage.enumerateAttribute(.noteMark, in: line) { value, range, stop in
            guard case .check? = value as? NoteMark, let rect = marks.checkbox(at: range.location) else { return }
            if rect.insetBy(dx: -4, dy: -4).contains(p) { found = (range.location, rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)) }
            stop.pointee = true
        }
        return found
    }

    func link(at point: NSPoint) -> URL? {
        guard let i = character(at: point), let raw = textStorage?.attribute(.noteLink, at: i, effectiveRange: nil) as? String else { return nil }
        return NoteLinks.url(raw)
    }

    override func mouseDown(with event: NSEvent) {
        guard !hidesText else { return }
        let point = convert(event.locationInWindow, from: nil)
        if clickFile(event, at: point) { return }
        if event.clickCount == 1, let box = box(at: point) {
            if isEditable { editor?.tick(at: box.character) }
            return
        }
        // A link opens with ⌘, or with a plain click while the note is only being read.
        if event.clickCount == 1, let url = link(at: point), event.modifierFlags.contains(.command) || !isEditable || window?.firstResponder !== self {
            editor?.linking.follow(url, inNewWindow: event.modifierFlags.contains(.command))
            return
        }
        if clickTable(event, at: point) { return }
        isTracking = true
        defer { isTracking = false }
        super.mouseDown(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        if let paper, !paper.isHidden, paper.frame.contains(point) { return NSCursor.zoomIn.set() }
        guard !hidesText else { return NSCursor.arrow.set() }
        if box(at: point) != nil { NSCursor.arrow.set() }
        else if let hit = tableHit(at: point) {
            if hit.grid.link(at: hit.point) != nil, event.modifierFlags.contains(.command) || !isEditable || !isWriting { NSCursor.pointingHand.set() }
        }
        else if let spot = fileSpot(at: point) { (spot.isImage ? NSCursor.arrow : .pointingHand).set() }
        else if link(at: point) != nil, event.modifierFlags.contains(.command) || !isEditable || window?.firstResponder !== self { NSCursor.pointingHand.set() }
    }

    /// Plays a box's tick, drawn by the layout manager, for as long as it takes.
    func animateTick(at character: Int) {
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        marks.ticks[character] = CACurrentMediaTime()
        guard ticking == nil else { return }
        let link = displayLink(target: self, selector: #selector(drawTicks))
        link.add(to: .main, forMode: .common)
        ticking = link
    }

    @objc private func drawTicks() {
        let now = CACurrentMediaTime()
        for (character, began) in marks.ticks {
            if let rect = marks.checkbox(at: character) { setNeedsDisplay(rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y).insetBy(dx: -8, dy: -8)) }
            if now - began > 0.25 { marks.ticks[character] = nil }
        }
        if marks.ticks.isEmpty {
            ticking?.invalidate()
            ticking = nil
        }
    }

    // MARK: Pasting and the context menu

    /// A web address pasted over some words links them to it.
    override func paste(_ sender: Any?) {
        let selected = selectedRange()
        let board = editor?.linking.pasteboard ?? .general
        if pasteFiles(from: board) { return }
        if isEditable, !hasMarkedText(), selected.length > 0, selectedImage == nil, let editor, let pasted = board.words?.trimmingCharacters(in: .whitespacesAndNewlines),
           NoteLinks.isAddress(pasted) || RecordLink.id(pasted) != nil, let edit = MarkdownEditing.link(string, pasting: pasted, over: selected) {
            editor.apply(edit, name: "Add Link")
        } else if let editor, !hasMarkedText(), selectedImage == nil, editor.pasteRich(from: board) {
        } else {
            pasteAsPlainText(sender)
        }
    }

    /// Paste and Match Style: the words exactly as they came. A note's images still become this one's.
    override func pasteAsPlainText(_ sender: Any?) {
        if let editor, isEditable, !hasMarkedText(), let text = editor.linking.pasteboard.words {
            editor.insert(text: text, at: selectedRange())
            scrollRangeToVisible(selectedRange())
        } else {
            super.pasteAsPlainText(sender)
        }
    }

    override func copy(_ sender: Any?) { if let image = selectedImage { copyFile(image) } else { super.copy(sender) } }

    /// A copy, a drag or a service gets the Markdown as it's written, and the same formatted. Only Bureau gets its own addresses.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.init(NoteCopy.raw), .init(NoteCopy.note)] + super.writablePasteboardTypes + [.html] }

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        // What's dragged is taken from where it was, so it's only what was selected.
        let range = pasteboard.name == .drag ? selectedRange() : MarkdownEditing.copied(string, selectedRange())
        return pasteboard.write(NoteCopy.items(string, range), as: type) ?? super.writeSelection(to: pasteboard, type: type)
    }

    override func cut(_ sender: Any?) {
        guard isEditable, let image = selectedImage else { return super.cut(sender) }
        copyFile(image)
        editor?.deleteSelectedImage()
    }

    /// Only what plain Markdown can use: no fonts, writing direction or layout orientation.
    override func menu(for event: NSEvent) -> NSMenu? {
        if isEditable, let hit = tableHit(at: convert(event.locationInWindow, from: nil)), !isTableSelected(hit) {
            editor?.tables.open(hit.grid.place(at: hit.point), at: hit.location, .point(hit.point))
            return cell.menu(for: event)
        }
        guard !hidesText, let menu = super.menu(for: event) else { return nil }
        Self.tidy(menu)
        var mine = fileMenu(at: convert(event.locationInWindow, from: nil))
        func add(_ title: String, _ action: Selector, _ object: Any? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = object
            mine.append(item)
        }
        let place = character(at: convert(event.locationInWindow, from: nil)), linked = place.flatMap { MarkdownEditing.link(in: string, at: NSRange(location: $0 + 1, length: 0)) }
        if let url = link(at: convert(event.locationInWindow, from: nil)) {
            add("Open Link", #selector(openLink(_:)), url)
            if AppLink(url) != nil { add("Open Link in New Window", #selector(openLinkInNewWindow(_:)), url) }
            add("Copy Link", #selector(copyLink(_:)), url)
        }
        if isEditable, let linked {
            add("Edit Link…", #selector(editLink(_:)), linked)
            if !linked.isBare { add("Remove Link", #selector(removeLink(_:)), linked) }
        }
        if selectedRange().length > 0, selectedImage == nil { add("New To-Do from Selection", #selector(makeTodo)) }
        if isEditable, selectedImage == nil, linked == nil { add("Add Link…", #selector(addLink)) }
        if !mine.isEmpty {
            for (i, item) in (mine + [.separator()]).enumerated() { menu.insertItem(item, at: i) }
        }
        Self.tidySeparators(menu)
        return menu
    }

    /// Takes out what plain Markdown can't use.
    static func tidy(_ menu: NSMenu) {
        let unwanted: Set<String> = [
            "orderFrontFontPanel:", "addFontTrait:", "underline:", "changeLayoutOrientation:",
            "makeBaseWritingDirectionNatural:", "makeBaseWritingDirectionLeftToRight:", "makeBaseWritingDirectionRightToLeft:",
            "makeTextWritingDirectionNatural:", "makeTextWritingDirectionLeftToRight:", "makeTextWritingDirectionRightToLeft:",
        ]
        func isUnwanted(_ item: NSMenuItem) -> Bool {
            if let action = item.action, unwanted.contains(NSStringFromSelector(action)) { return true }
            return item.submenu?.items.contains(where: isUnwanted) == true
        }
        for item in menu.items where isUnwanted(item) { menu.removeItem(item) }
    }

    /// None left doubled up, or at either end.
    static func tidySeparators(_ menu: NSMenu) {
        var lastWasSeparator = true
        for item in menu.items {
            if item.isSeparatorItem, lastWasSeparator { menu.removeItem(item) } else { lastWasSeparator = item.isSeparatorItem }
        }
        if menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
    }

    @objc private func openLink(_ item: NSMenuItem) { (item.representedObject as? URL).map { editor?.linking.follow($0) } }
    @objc private func openLinkInNewWindow(_ item: NSMenuItem) { (item.representedObject as? URL).map { editor?.linking.follow($0, inNewWindow: true) } }
    @objc private func editLink(_ item: NSMenuItem) { (item.representedObject as? MarkdownEditing.Link).map { editor?.linking.edit($0) } }
    @objc private func removeLink(_ item: NSMenuItem) { (item.representedObject as? MarkdownEditing.Link).map { editor?.linking.remove($0) } }
    @objc private func copyLink(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        NoteLinks.copy(url, titled: RecordLink.id(url.absoluteString).flatMap { editor?.library.snapshot.title(of: $0) })
    }
    @objc private func makeTodo() { editor?.newTodoFromSelection() }
    @objc private func addLink() { editor?.perform(.link) }
}

extension NoteTextView: @preconcurrency NSLayoutManagerDelegate {
    func layoutManager(_ manager: NSLayoutManager, didCompleteLayoutFor container: NSTextContainer?, atEnd: Bool) {
        // Not in the middle of laying out, which this is.
        if atEnd, paper != nil { DispatchQueue.main.async { [weak self] in self?.placeFoot() } }
    }
}

/// Links in notes, which agents write too: only the kinds that open a page or a new message, or show something in Bureau.
/// Never a file or another app's own scheme, and nothing that would fill in or connect anything.
enum NoteLinks {
    static func url(_ raw: String) -> URL? {
        if let url = URL(string: raw), let link = AppLink(url) {
            switch link { case .route(.list), .route(.record): return url; default: return nil }
        }
        let hasScheme = raw.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil
        guard let url = URL(string: hasScheme ? raw : "https://" + raw), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https": return url.host()?.isEmpty == false ? url : nil
        case "mailto": return url
        default: return nil
        }
    }

    /// Whether some pasted text is one web address.
    static func isAddress(_ s: String) -> Bool {
        guard s.hasPrefix("http://") || s.hasPrefix("https://"), !s.contains(where: \.isWhitespace) else { return false }
        return url(s) != nil
    }

    /// A link's address, and for something in Bureau its title too, which is what's pasted in a note.
    static func copy(_ url: URL, titled title: String? = nil, to board: NSPasteboard = .general) {
        board.clearContents()
        board.setString(url.absoluteString, forType: .string)
        if let title, let id = RecordLink.id(url.absoluteString) { board.setString(RecordLink.html(title, id), forType: .html) }
    }

    /// Copy Link on a note, a to-do or a project.
    static func copy(_ id: UUID, in s: LibrarySnapshot) { if let url = URL(string: RecordLink.url(id)) { copy(url, titled: s.title(of: id)) } }
}

/// The title at the top of the page. Return, Tab and ↓ go on to the text.
final class NoteTitleView: NSTextView, NSTextViewDelegate {
    weak var editor: NoteEditor?
    let undo = UndoManager()
    /// The title the note and this last agreed on.
    private var shown = ""
    private var wantsFocus = false
    private var font_ = NSFont.systemFont(ofSize: 28)

    init() {
        let storage = NSTextStorage(), layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        delegate = self
        UndoTimes.follow(undo)
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        usesFontPanel = false
        allowsUndo = true
        isVerticallyResizable = false
        isContinuousSpellCheckingEnabled = true
        textContainerInset = .zero
        setAccessibilityIdentifier("noteTitle")
        setAccessibilityLabel("Title")
    }

    override init(frame: NSRect, textContainer: NSTextContainer?) { super.init(frame: frame, textContainer: textContainer) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.init(NoteCopy.raw)] + super.writablePasteboardTypes }

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        pasteboard.write(NoteCopy.title((string as NSString).substring(with: selectedRange())), as: type) ?? super.writeSelection(to: pasteboard, type: type)
    }

    /// The title's type: the note's serif, larger; italic at night.
    func setFont(size: CGFloat, italic: Bool, color: NSColor) {
        var d = NSFont.systemFont(ofSize: size, weight: italic ? .regular : .semibold).fontDescriptor
        d = d.withDesign(.serif) ?? d
        if italic { d = d.withSymbolicTraits(d.symbolicTraits.union(.italic)) }
        font_ = NSFont(descriptor: d, size: size) ?? .systemFont(ofSize: size, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font_, .foregroundColor: color]
        typingAttributes = attributes
        textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: textStorage?.length ?? 0))
    }

    func height(width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        textContainer.size.width = width
        layoutManager.ensureLayout(for: textContainer)
        return max(layoutManager.usedRect(for: textContainer).height, layoutManager.defaultLineHeight(for: font_)).rounded(.up)
    }

    /// Shows a title from elsewhere. Its own undo is of text that's gone.
    func show(_ title: String) {
        guard !hasMarkedText() else { return }
        shown = title
        guard string != title else { return }
        let at = min(selectedRange().location, title.utf16.count)
        string = title
        setSelectedRange(NSRange(location: at, length: 0))
        // Nothing older is undone in its place.
        lost = max(lost, UndoTimes.last(undo))
        undo.removeAllActions()
        needsDisplay = true
    }

    /// When the last of the title's steps was made that a title from elsewhere took away.
    private(set) var lost: UInt64 = 0

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    /// Accepting a word as it stands isn't reported as a change.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if !hasMarkedText() { composingEnded() }
    }

    override func unmarkText() {
        super.unmarkText()
        composingEnded()
    }

    private func composingEnded() {
        // Once the input method has finished what it's doing.
        DispatchQueue.main.async { [weak self] in self?.editor?.takeIn() }
    }

    /// Gives the editor what's been typed, if it hasn't heard of it.
    func handOver() {
        guard !hasMarkedText(), !string.utf16.elementsEqual(shown.utf16) else { return }
        shown = string
        editor?.titleChanged(string)
    }

    func textDidChange(_ notification: Notification) {
        needsDisplay = true
        guard !hasMarkedText() else { return }
        // Composing that was given up changes nothing, and a title that arrived meanwhile can show.
        if string == shown { editor?.pull() } else { shown = string; editor?.titleChanged(string) }
    }

    /// One line: pasted line breaks become spaces.
    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString new: String?) -> Bool {
        // Typing goes on in the step before, unless something else was done meanwhile.
        if let editor, max(editor.history.made, UndoTimes.made(editor.undoManager() ?? window?.undoManager)) > UndoTimes.made(undo) { breakUndoCoalescing() }
        guard let new, new.contains(where: \.isNewline) else { return true }
        insertText(new.split(whereSeparator: \.isNewline).joined(separator: " "), replacementRange: range)
        return false
    }

    func focusAtEnd() {
        guard let window else { wantsFocus = true; return }
        guard window.makeFirstResponder(self) else { return }
        setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, wantsFocus else { return }
        wantsFocus = false
        // After the view it's in has finished appearing.
        DispatchQueue.main.async { [weak self] in self?.focusAtEnd() }
    }

    /// In the order things were done, with the text's typing and the window's steps.
    @objc func undo(_ sender: Any?) { editor?.page.undo(sender) }
    @objc func redo(_ sender: Any?) { editor?.page.redo(sender) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)), #selector(redo(_:)): editor?.page.validateUserInterfaceItem(item) ?? false
        default: super.validateUserInterfaceItem(item)
        }
    }

    override func resignFirstResponder() -> Bool {
        commitComposing()
        return super.resignFirstResponder()
    }

    func commitComposing() {
        guard hasMarkedText() else { return }
        unmarkText()
        inputContext?.discardMarkedText()
        didChangeText()
    }

    override func insertNewline(_ sender: Any?) { editor?.focusText(atStart: true) }
    override func insertTab(_ sender: Any?) { editor?.focusText(atStart: true) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(sender) }
    override func moveDown(_ sender: Any?) {
        let before = selectedRange()
        super.moveDown(sender)
        // On its last line ↓ only goes to the end, or nowhere.
        if selectedRange() == before || selectedRange().location == (string as NSString).length { editor?.focusText(atStart: true) }
    }

    override func cancelOperation(_ sender: Any?) { if !hasMarkedText() { editor?.onEscape() } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        ((isEditable ? "Title" : "Untitled") as NSString).draw(at: .zero, withAttributes: [.font: font_, .foregroundColor: NSColor.tertiaryLabelColor])
    }
}
