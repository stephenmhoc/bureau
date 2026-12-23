import BureauKit
import UIKit

/// What the format bar and the keyboard can do to a note.
enum NoteFormat: Hashable {
    case block(MarkdownEditing.Block), wrap(String), indent(Int), link, table, tick, tickAll(Bool), moveTicked, move(up: Bool)
}

/// Formatting on glass over the keyboard, and hiding the keyboard on its own at the end. The formats scroll when there
/// isn't room for all of them. It belongs to the note rather than the keyboard, so in an iPad's window it stays in the window.
final class NoteFormatBar: UIView {
    static let height: CGFloat = 46
    var perform: (NoteFormat) -> Void = { _ in }
    var hide: () -> Void = {}
    var add: (NoteEditor.Source) -> Void = { _ in }
    /// For a table's cell, whose own buttons take the lists' place.
    var tables: () -> NoteTableEditor? = { nil }
    var breakLine: () -> Void = {}
    private var forText: [UIView] = [], forCell: [UIView] = []
    private var toggles: [MarkdownEditing.Block: UIButton] = [:]
    private let formats = UIVisualEffectView(effect: UIGlassEffect()), scroll = UIScrollView()

    init() {
        super.init(frame: .zero)
        // Wide enough to tap; the text itself is what grows.
        maximumContentSizeCategory = .extraExtraExtraLarge
        let styles = button("Styles", "textformat")
        styles.menu = menu()
        styles.showsMenuAsPrimaryAction = true
        let picture = button("Add Image or File", "photo")
        picture.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] in $0(self?.sources ?? []) }])
        picture.showsMenuAsPrimaryAction = true
        let table = button("Table Options", "tablecells")
        table.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] in $0(self?.tables().map(NoteTableMenu.submenus) ?? []) }])
        table.showsMenuAsPrimaryAction = true
        func act(_ title: String, _ symbol: String, _ run: @escaping (NoteFormatBar) -> Void) -> UIButton {
            let b = button(title, symbol)
            b.addAction(UIAction { [weak self] _ in if let self { run(self) } }, for: .primaryActionTriggered)
            return b
        }
        forCell = [table, act("Previous Cell", "arrow.left.to.line") { $0.tables()?.tab(back: true) }, act("Next Cell", "arrow.right.to.line") { $0.tables()?.tab(back: false) },
                   act("Line Break", "return") { $0.breakLine() }, act("Add Row Below", "rectangle.split.1x2") { $0.tables()?.perform(.addRowBelow) },
                   act("Add Column After", "rectangle.split.2x1") { $0.tables()?.perform(.addColumnAfter) }]
        for v in forCell { v.isHidden = true }
        let items = [styles, button("Checklist", "checklist", .block(.check)), button("Bulleted List", "list.bullet", .block(.bullet)), picture,
                     button("Bold", "bold", .wrap("**")), button("Italic", "italic", .wrap("*")),
                     button("Outdent", "decrease.indent", .indent(-1)), button("Indent", "increase.indent", .indent(1)),
                     button("Link", "link", .link), button("Table", "tablecells", .table)]
        (toggles[.check], toggles[.bullet]) = (items[1], items[2])
        forText = [styles, items[1], items[2], items[6], items[7], items[9]]
        let stack = UIStackView(arrangedSubviews: forCell + items)
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        scroll.cornerConfiguration = .capsule()
        scroll.clipsToBounds = true
        scroll.addSubview(stack)
        formats.cornerConfiguration = .capsule()
        formats.contentView.addSubview(scroll)

        let hider = button("Hide Keyboard", "keyboard.chevron.compact.down")
        hider.addAction(UIAction { [weak self] _ in self?.hide() }, for: .primaryActionTriggered)
        let end = UIVisualEffectView(effect: UIGlassEffect())
        end.cornerConfiguration = .capsule()
        end.contentView.addSubview(hider)
        for v in [formats, end] { addSubview(v) }
        for v in [stack, scroll, formats, end, hider] { v.translatesAutoresizingMaskIntoConstraints = false }

        // Hugs the formats when they fit, and gives way when they don't.
        let hug = scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: 8)
        hug.priority = .defaultHigh
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            end.trailingAnchor.constraint(equalTo: trailingAnchor), end.topAnchor.constraint(equalTo: topAnchor), end.bottomAnchor.constraint(equalTo: bottomAnchor),
            end.widthAnchor.constraint(equalToConstant: Self.height),
            hider.centerXAnchor.constraint(equalTo: end.contentView.centerXAnchor), hider.centerYAnchor.constraint(equalTo: end.contentView.centerYAnchor),
            formats.leadingAnchor.constraint(equalTo: leadingAnchor), formats.trailingAnchor.constraint(equalTo: end.leadingAnchor, constant: -8),
            formats.topAnchor.constraint(equalTo: topAnchor), formats.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: formats.contentView.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: formats.contentView.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: formats.contentView.topAnchor), scroll.bottomAnchor.constraint(equalTo: formats.contentView.bottomAnchor),
            hug,
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor), stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows which list the cursor is in.
    func show(_ kind: MarkdownLine.Kind) {
        let on: MarkdownEditing.Block? = switch kind { case .check: .check; case .bullet: .bullet; default: nil }
        for (block, button) in toggles where button.isSelected != (block == on) {
            button.isSelected = block == on
        }
    }

    /// What there is for a table's cell, or for the text.
    func show(isInCell: Bool) {
        guard forCell[0].isHidden == isInCell else { return }
        for v in forCell { v.isHidden = !isInCell }
        for v in forText { v.isHidden = isInCell }
        scroll.contentOffset = .zero
    }

    private var sources: [UIMenuElement] {
        func action(_ title: String, _ symbol: String, _ source: NoteEditor.Source) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in self?.add(source) }
        }
        return [action("Photo Library", "photo.on.rectangle", .photos)] + (NotePicker.hasCamera ? [action("Take Photo", "camera", .camera)] : [])
            + [action("Choose Files", "folder", .files)]
    }

    private func menu() -> UIMenu {
        func action(_ title: String, _ symbol: String, _ format: NoteFormat) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in self?.perform(format) }
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: [
                action("Title", "textformat.size.larger", .block(.title)), action("Heading", "textformat.size", .block(.heading)),
                action("Subheading", "textformat.size.smaller", .block(.subheading)), action("Body", "text.alignleft", .block(.body)),
            ]),
            UIMenu(options: .displayInline, children: [action("Numbered List", "list.number", .block(.number)), action("Quote", "text.quote", .block(.quote))]),
            UIMenu(options: .displayInline, children: [action("Strikethrough", "strikethrough", .wrap("~~")), action("Code", "chevron.left.forwardslash.chevron.right", .wrap("`"))]),
            UIMenu(title: "Checklist Items", image: UIImage(systemName: "checklist"), children: [
                action("Check All", "checkmark.circle", .tickAll(true)), action("Uncheck All", "circle", .tickAll(false)),
                action("Move Checked to Bottom", "arrow.down.to.line", .moveTicked),
            ]),
        ])
    }

    private func button(_ title: String, _ symbol: String, _ format: NoteFormat? = nil) -> UIButton {
        var c = UIButton.Configuration.plain()
        c.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .body))
        c.contentInsets = .zero
        c.cornerStyle = .capsule
        let button = UIButton(configuration: c)
        button.configurationUpdateHandler = { b in
            b.configuration?.baseForegroundColor = b.isSelected ? UIColor(Palette.textButton) : UIColor(Palette.ink)
            b.configuration?.background.backgroundColor = .clear
            b.alpha = b.isHighlighted ? 0.5 : 1
        }
        if let format { button.addAction(UIAction { [weak self] _ in self?.perform(format) }, for: .primaryActionTriggered) }
        button.accessibilityLabel = title
        button.largeContentTitle = title
        button.showsLargeContentViewer = true
        button.isPointerInteractionEnabled = true
        button.widthAnchor.constraint(equalToConstant: 42).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return button
    }
}
