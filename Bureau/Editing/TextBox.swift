import BureauKit
import SwiftUI
import UIKit

/// Keys a text box or picker acts on itself, from a hardware keyboard.
enum EditKey: CaseIterable {
    case up, down, left, right, enter, escape, tab, backTab, commandEnter

    fileprivate var command: (input: String, modifiers: UIKeyModifierFlags) {
        switch self {
        case .up: (UIKeyCommand.inputUpArrow, [])
        case .down: (UIKeyCommand.inputDownArrow, [])
        case .left: (UIKeyCommand.inputLeftArrow, [])
        case .right: (UIKeyCommand.inputRightArrow, [])
        case .enter: ("\r", [])
        case .escape: (UIKeyCommand.inputEscape, [])
        case .tab: ("\t", [])
        case .backTab: ("\t", .shift)
        case .commandEnter: ("\r", .command)
        }
    }

    fileprivate static func commands(_ keys: Set<EditKey>, action: Selector) -> [UIKeyCommand] {
        allCases.filter(keys.contains).map { key in
            let c = UIKeyCommand(input: key.command.input, modifierFlags: key.command.modifiers, action: action)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
    }

    fileprivate init?(_ c: UIKeyCommand) {
        guard let key = Self.allCases.first(where: { $0.command.input == c.input && $0.command.modifiers == c.modifierFlags }) else { return nil }
        self = key
    }
}

/// Text in a card or picker. A `UITextView`, for what a `TextField` can't do: highlight words, notice Backspace in an
/// empty line, move the cursor on without the keyboard dropping, and carry the capture bar over the keyboard.
struct TextBox: UIViewRepresentable {
    struct Style: Equatable {
        var textStyle: UIFont.TextStyle
        var weight: UIFont.Weight = .regular
        /// The line height at the standard text size, from the mockup.
        var line: CGFloat = 22
        var color: Color = Palette.ink

        static let title = Style(textStyle: .body, weight: .semibold)
        static let newTitle = Style(textStyle: .body)
        static let notes = Style(textStyle: .callout, color: Palette.projectText)
        static func item(done: Bool) -> Style { Style(textStyle: .callout, color: done ? Palette.muted : Palette.ink) }
        static let picker = Style(textStyle: .body)
    }

    @Binding var text: String
    var placeholder = ""
    var label: String
    var style: Style
    var isFocused: Bool
    /// The cursor is in another field of the same card, or on its way there.
    var movesOn = false
    var focusChanged: (Bool) -> Void
    var highlights: [Range<Int>] = []
    var accessory: UIView?
    /// Return, if it doesn't make a new line. The text is then one line.
    var onReturn: (() -> Void)?
    var onDeleteEmpty: (() -> Void)?
    /// Several lines pasted into a one-line text; otherwise they're joined.
    var onPasteLines: (([String]) -> Void)?
    var keys: Set<EditKey> = []
    var onKey: (EditKey) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> CardTextView {
        let view = CardTextView()
        view.delegate = context.coordinator
        view.onKey = { [weak c = context.coordinator] in c?.box.onKey($0) }
        view.onDeleteEmpty = { [weak c = context.coordinator] in c?.box.onDeleteEmpty?() }
        view.inputAccessoryView = accessory
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: CardTextView, context: Context) {
        context.coordinator.box = self
        view.keys = keys
        view.accessibilityLabel = label
        view.onReturn = onReturn
        view.returnKeyType = onReturn == nil ? .default : onPasteLines == nil ? .done : .next
        view.placeholder.text = placeholder
        view.show(text: text, style: style, highlights: highlights)
        view.wantsFocus = isFocused
        // Only when nothing is to have the cursor: a field that's taking over ends this one itself, and resigning here
        // as well would drop the keyboard between them.
        // And after this update, never taking it later: by then the cursor may have moved again.
        if !isFocused, !movesOn, view.isFirstResponder {
            Task { if !view.wantsFocus { view.resignFirstResponder() } }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CardTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: uiView.height(for: width))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var box: TextBox

        init(_ box: TextBox) { self.box = box }

        func textViewDidBeginEditing(_ textView: UITextView) { box.focusChanged(true) }
        func textViewDidEndEditing(_ textView: UITextView) {
            box.focusChanged(false)
            // Leaving saved the text as a step of the window's undo, in order with what's done next.
            (textView as? CardTextView)?.forgetTyping()
        }

        func textViewDidChange(_ textView: UITextView) {
            box.text = textView.text
            (textView as? CardTextView)?.textChanged()
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText new: String) -> Bool {
            guard let onReturn = box.onReturn, new.contains(where: \.isNewline) else { return true }
            if new.count == 1 { onReturn(); return false }
            let lines = new.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if lines.count > 1, let onPasteLines = box.onPasteLines {
                onPasteLines(lines)
            } else if let r = textView.textRange(range) {
                textView.replace(r, withText: lines.joined(separator: " "))
            }
            return false
        }
    }
}

private extension UITextView {
    func textRange(_ r: NSRange) -> UITextRange? {
        guard let a = position(from: beginningOfDocument, offset: r.location), let b = position(from: a, offset: r.length) else { return nil }
        return textRange(from: a, to: b)
    }
}

final class CardTextView: UITextView {
    let placeholder = UILabel()
    var keys: Set<EditKey> = []
    var onKey: (EditKey) -> Void = { _ in }
    var onDeleteEmpty: () -> Void = {}
    var onReturn: (() -> Void)?
    /// Whether it should have the keyboard. It takes it when this turns on, or as soon as it's in a window; not on
    /// every update, as a row on its way out still gets some and would take the cursor back.
    var wantsFocus = false { didSet { if !oldValue { takeFocus() } } }

    private var asking: Task<Void, Never>?
    private var style: TextBox.Style?
    private var sizeCategory: UIContentSizeCategory?
    private var highlights: [Range<Int>] = []
    private var highlightViews: [UIView] = []
    private let typing = TypingUndo()

    init() {
        super.init(frame: .zero, textContainer: nil)
        isScrollEnabled = false
        // A highlight at the start of a line reaches a little past the text.
        clipsToBounds = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        textDragInteraction?.isEnabled = false
        placeholder.textColor = .placeholderText
        placeholder.isAccessibilityElement = false
        addSubview(placeholder)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardShown), name: UIResponder.keyboardDidShowNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var undoManager: UndoManager? {
        typing.window = next?.undoManager
        return typing
    }

    fileprivate func forgetTyping() { typing.removeAllActions() }

    // MARK: Focus

    override func didMoveToWindow() {
        super.didMoveToWindow()
        takeFocus()
    }

    private func takeFocus() {
        guard wantsFocus, window != nil, !isFirstResponder, !becomeFirstResponder() else { return }
        // Refused while the list is still preparing a row that's off screen, so ask again as it scrolls into view.
        asking?.cancel()
        asking = Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(30))
                guard !Task.isCancelled, let self, wantsFocus, window != nil, !isFirstResponder else { return }
                if becomeFirstResponder() { return }
            }
        }
    }

    @objc private func keyboardShown() { if isFirstResponder { revealCursor() } }

    /// Keeps the line being typed, and the one below it, above the keyboard and its bar.
    private func revealCursor() {
        guard let end = selectedTextRange?.end, let scroll = enclosingScroll else { return }
        let caret = caretRect(for: end)
        guard caret.origin.y.isFinite else { return }
        var rect = convert(caret, to: scroll).insetBy(dx: 0, dy: -28)
        rect.size.height += lineHeight + 16
        scroll.scrollRectToVisible(rect, animated: true)
    }

    // MARK: Keys

    override var keyCommands: [UIKeyCommand]? {
        // A keyboard's Return, except while it's picking a word, as in Japanese.
        EditKey.commands(onReturn != nil && markedTextRange == nil ? keys.union([.enter]) : keys, action: #selector(keyPressed))
    }

    @objc private func keyPressed(_ command: UIKeyCommand) {
        guard let key = EditKey(command) else { return }
        if key == .enter, let onReturn { onReturn() } else { onKey(key) }
    }

    // Not every way of typing (dictation, some keyboards) asks the delegate first.
    override func insertText(_ new: String) {
        if new.count == 1, new.first!.isNewline, let onReturn { onReturn() } else { super.insertText(new) }
    }

    override func deleteBackward() {
        if text.isEmpty { onDeleteEmpty() } else { super.deleteBackward() }
    }

    // MARK: Text

    func show(text new: String, style newStyle: TextBox.Style, highlights newHighlights: [Range<Int>]) {
        // Never while a word is being composed (Japanese, dictation): changing the text would end it.
        guard markedTextRange == nil else { return }
        let changed = text != new
        if changed {
            text = new
            typing.removeAllActions()
        }
        let category = traitCollection.preferredContentSizeCategory
        if changed || style != newStyle || category != sizeCategory || highlights != newHighlights {
            let appeared = newHighlights.filter { !highlights.contains($0) }
            (style, sizeCategory, highlights) = (newStyle, category, newHighlights)
            restyle(appeared: appeared)
        }
        placeholder.isHidden = !text.isEmpty
    }

    func textChanged() {
        placeholder.isHidden = !text.isEmpty
        invalidateIntrinsicContentSize()
        revealCursor()
    }

    /// The mockup's line height, scaled with the text, with the extra shared above and below each line.
    private var lineHeight: CGFloat {
        guard let style else { return 22 }
        return UIFontMetrics(forTextStyle: style.textStyle).scaledValue(for: style.line, compatibleWith: traitCollection)
    }

    private func restyle(appeared: [Range<Int>]) {
        guard let style else { return }
        let base = UIFont.preferredFont(forTextStyle: style.textStyle, compatibleWith: traitCollection)
        let font = UIFont.systemFont(ofSize: base.pointSize, weight: style.weight)
        let extra = max(0, lineHeight - font.lineHeight)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = extra
        textContainerInset = UIEdgeInsets(top: extra / 2, left: 0, bottom: extra / 2, right: 0)
        let color = UIColor(style.color)
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        typingAttributes = plain
        placeholder.font = font
        textStorage.beginEditing()
        textStorage.setAttributes(plain, range: NSRange(location: 0, length: textStorage.length))
        for range in highlights.compactMap(nsRange) {
            textStorage.addAttribute(.foregroundColor, value: UIColor(Palette.textButton), range: range)
            // Room for the highlight's rounded ends.
            for last in [range.location - 1, range.upperBound - 1] where last >= 0 {
                textStorage.addAttribute(.kern, value: 5, range: textStorage.mutableString.rangeOfComposedCharacterSequence(at: last))
            }
        }
        textStorage.endEditing()
        invalidateIntrinsicContentSize()
        layoutHighlights(appeared: appeared)
        setNeedsLayout()
    }

    private func nsRange(_ r: Range<Int>) -> NSRange? {
        let s = text ?? ""
        guard r.lowerBound >= 0, r.upperBound <= s.count, !r.isEmpty else { return nil }
        return NSRange(s.index(s.startIndex, offsetBy: r.lowerBound)..<s.index(s.startIndex, offsetBy: r.upperBound), in: s)
    }

    /// Rounded shapes behind the recognised words, which spring in as they're understood.
    private func layoutHighlights(appeared: [Range<Int>] = []) {
        var rects: [(CGRect, isNew: Bool)] = []
        for h in highlights {
            guard let r = nsRange(h).flatMap(textRange) else { continue }
            for line in selectionRects(for: r) where line.rect.width > 1 {
                let height = lineHeight
                rects.append((CGRect(x: line.rect.minX - 5, y: line.rect.midY - height / 2, width: line.rect.width + 5, height: height), appeared.contains(h)))
            }
        }
        while highlightViews.count > rects.count {
            let v = highlightViews.removeLast()
            UIView.animate(springDuration: 0.2) { v.alpha = 0 } completion: { _ in v.removeFromSuperview() }
        }
        let known = highlightViews.count
        for (i, (rect, isNew)) in rects.enumerated() {
            if i >= known {
                let v = UIView()
                v.backgroundColor = UIColor(Palette.highlight)
                v.layer.cornerRadius = 6
                v.isUserInteractionEnabled = false
                insertSubview(v, at: 0)
                highlightViews.append(v)
            }
            let v = highlightViews[i]
            (v.bounds.size, v.center) = (rect.size, CGPoint(x: rect.midX, y: rect.midY))
            guard isNew, i >= known, window != nil else { continue }
            v.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled { v.transform = CGAffineTransform(scaleX: 0.7, y: 0.7) }
            UIView.animate(springDuration: 0.36, bounce: 0.35, options: .allowUserInteraction) {
                v.alpha = 1
                v.transform = .identity
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholder.frame = CGRect(x: 0, y: textContainerInset.top, width: bounds.width, height: placeholder.font.lineHeight)
        if !highlights.isEmpty { layoutHighlights() }
    }

    func height(for width: CGFloat) -> CGFloat {
        max(ceil(sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height), lineHeight)
    }
}

/// Typing's own undo, so it never mixes with the window's undo of commands. Once there's no typing left to undo, it
/// goes on to the window's: with the cursor in a card, Undo still takes back what a picker just did.
private final class TypingUndo: UndoManager {
    weak var window: UndoManager?

    override var canUndo: Bool { super.canUndo || window?.canUndo == true }
    override var canRedo: Bool { super.canRedo || window?.canRedo == true }
    override func undo() { if super.canUndo { super.undo() } else { window?.undo() } }
    override func redo() { if super.canRedo { super.redo() } else { window?.redo() } }
}

/// Keeps a whole card above the keyboard and its bar while it's typed in, as it grows, if it fits. If it doesn't, the
/// text views keep the line being typed in view.
struct KeepsInView: UIViewRepresentable {
    var isActive: Bool

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.isActive = isActive }

    final class Probe: UIView {
        var isActive = false { didSet { if isActive, !oldValue { reveal() } } }
        private var height: CGFloat = 0

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            NotificationCenter.default.addObserver(self, selector: #selector(reveal), name: UIResponder.keyboardDidShowNotification, object: nil)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard abs(bounds.height - height) > 1 else { return }
            height = bounds.height
            // Once the list has made room for it.
            Task { reveal() }
        }

        @objc private func reveal() {
            guard isActive, window != nil, let scroll = enclosingScroll else { return }
            let card = convert(bounds, to: scroll).insetBy(dx: 0, dy: -10)
            guard card.height <= scroll.bounds.inset(by: scroll.adjustedContentInset).height else { return }
            scroll.scrollRectToVisible(card, animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }
}

private extension UIView {
    /// The list, past the text views themselves, which don't scroll.
    var enclosingScroll: UIScrollView? {
        sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0 as? UIScrollView }.first(where: \.isScrollEnabled)
    }
}

/// Takes keys for a picker while nothing in it is being typed in, without bringing the keyboard up. Typing anything
/// goes to its field.
struct KeyCatcher: UIViewRepresentable {
    var isActive: Bool
    let onKey: (EditKey) -> Void
    var onType: ((String) -> Void)?

    func makeUIView(context: Context) -> Catcher { Catcher() }

    func updateUIView(_ view: Catcher, context: Context) {
        (view.onKey, view.onType, view.isActive) = (onKey, onType, isActive)
        view.take()
    }

    final class Catcher: UIView {
        var onKey: (EditKey) -> Void = { _ in }
        var onType: ((String) -> Void)?
        var isActive = false

        override var canBecomeFirstResponder: Bool { isActive }
        override var keyCommands: [UIKeyCommand]? {
            EditKey.commands([.up, .down, .left, .right, .enter, .escape], action: #selector(keyPressed))
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            take()
        }

        func take() { if isActive, window != nil, !isFirstResponder { becomeFirstResponder() } }

        @objc private func keyPressed(_ command: UIKeyCommand) {
            if let key = EditKey(command) { onKey(key) }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if let onType, let key = presses.first?.key, key.modifierFlags.isDisjoint(with: [.command, .control, .alternate]),
               let c = key.characters.first, key.characters.count == 1, c.isLetter || c.isNumber || c.isPunctuation || c.isSymbol {
                onType(key.characters)
            } else {
                super.pressesBegan(presses, with: event)
            }
        }
    }
}

extension Palette {
    /// Behind words recognised in a new to-do, and the chosen row in a picker: the mockup's --rowsel.
    static let highlight = Color(light: Color(hex: 0xD5E6FB), dark: Color(hex: 0x26425F))
    /// A raised card's hairline edge: the mockup's --rim.
    static let rim = Color(light: .black.opacity(0.12), dark: .white.opacity(0.18))
}
