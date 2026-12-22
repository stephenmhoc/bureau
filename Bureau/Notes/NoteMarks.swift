import UIKit

nonisolated extension NSAttributedString.Key {
    /// How much room an image takes over its line's words.
    static let noteImageRoom = NSAttributedString.Key("bureau.noteImageRoom")
}

/// The marks a note's text leaves room for: bullets, a quote's bar and a rule are drawn with the paragraph they belong to, so
/// they never lag behind it. Checkboxes are views (`CheckMark`), since they animate; here they only say where they go.
nonisolated final class NoteFragment: NSTextLayoutFragment {
    fileprivate(set) var mark: NoteMark?
    /// Where the mark's characters start in the paragraph.
    fileprivate var offset = 0
    fileprivate var color = UIColor.label
    /// The body's.
    fileprivate var font: UIFont?
    fileprivate var chip = UIColor.secondarySystemFill, fileTint = UIColor.secondaryLabel

    /// A table's row, when it's drawn here rather than set as text.
    fileprivate(set) var row: NoteTableRow?
    /// The line under a table's row.
    fileprivate var line: UIColor?
    /// How far below its words' line that is: TextKit puts a row's spacing over the words, and this evens it out.
    fileprivate var lineDrop: CGFloat = 0

    /// Whether a file's name is among its words, to draw as a chip.
    fileprivate var hasFile = false

    /// The room over an image's words while they show.
    fileprivate var above: CGFloat = 0
    override var topMargin: CGFloat { above > 0 ? above : super.topMargin }

    override var renderingSurfaceBounds: CGRect {
        guard mark != nil || row != nil || line != nil || hasFile else { return super.renderingSurfaceBounds }
        let width = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        return super.renderingSurfaceBounds.union(CGRect(x: -layoutFragmentFrame.minX, y: 0, width: width, height: layoutFragmentFrame.height + lineDrop))
    }

    /// The first line's baseline and the mark's place on it, from the fragment's origin.
    var markOrigin: CGPoint? {
        guard let line = textLineFragments.first else { return nil }
        return CGPoint(x: line.typographicBounds.minX + line.locationForCharacter(at: offset).x, y: line.typographicBounds.minY + line.glyphOrigin.y)
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if hasFile { drawFiles(at: point, in: context) }
        super.draw(at: point, in: context)
        drawRow(at: point, in: context)
        guard let mark, let at = markOrigin else { return }
        let left = point.x - layoutFragmentFrame.minX
        let font = font ?? .preferredFont(forTextStyle: .body)
        context.saveGState()
        defer { context.restoreGState() }
        color.setFill()
        color.setStroke()
        switch mark {
        case .bullet(let level):
            let d = font.pointSize * (level % 3 == 2 ? 0.26 : 0.3)
            let rect = CGRect(x: point.x + at.x + font.pointSize * 0.42, y: point.y + at.y - font.xHeight / 2 - d / 2, width: d, height: d)
            switch level % 3 {
            case 0: context.fillEllipse(in: rect)
            case 1:
                context.setLineWidth(1.3)
                context.strokeEllipse(in: rect.insetBy(dx: 0.65, dy: 0.65))
            default: context.fill(rect)
            }
        case .quote:
            let bar = CGRect(x: left, y: point.y, width: 3, height: layoutFragmentFrame.height)
            context.addPath(CGPath(roundedRect: bar, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            context.fillPath()
        case .rule:
            let width = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
            context.fill(CGRect(x: left, y: point.y + at.y - font.xHeight / 2, width: width, height: 1))
        case .check: break
        }
    }
}

private nonisolated extension NoteFragment {
    /// A chip behind each file's name, on every line it wraps to, with a symbol in the room before it.
    func drawFiles(at point: CGPoint, in context: CGContext) {
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        for line in textLineFragments {
            let text = line.attributedString, all = line.characterRange
            text.enumerateAttribute(.noteFile, in: all) { value, range, _ in
                guard value != nil, let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont else { return }
                let size = font.pointSize / 0.82, room = NoteImages.symbolRoom(size), isStart = range.location > 0 && (text.string as NSString).character(at: range.location - 1) == 91
                let origin = CGPoint(x: point.x + line.typographicBounds.minX, y: point.y + line.typographicBounds.minY)
                // Half of a letter's extra room counts as before the place between it and the next.
                let from = origin.x + line.locationForCharacter(at: range.location).x - (isStart ? room / 2 : size * 0.4)
                let to = origin.x + line.locationForCharacter(at: NSMaxRange(range)).x + size * 0.225
                let base = origin.y + line.glyphOrigin.y, box = CGRect(x: from, y: base - font.ascender - size * 0.14, width: to - from, height: font.lineHeight + size * 0.28)
                chip.setFill()
                UIBezierPath(roundedRect: box, cornerRadius: box.height * 0.3).fill()
                guard isStart else { return }
                let isImage = range.location > 1 && (text.string as NSString).character(at: range.location - 2) == 33
                guard let symbol = UIImage(systemName: isImage ? "photo" : "doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.9))?.withTintColor(fileTint, renderingMode: .alwaysOriginal) else { return }
                symbol.draw(at: CGPoint(x: from + size * 0.35, y: box.midY - symbol.size.height / 2))
            }
        }
    }

    func drawRow(at point: CGPoint, in context: CGContext) {
        guard row != nil || line != nil else { return }
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        let left = point.x - layoutFragmentFrame.minX
        row?.draw(at: CGPoint(x: left, y: point.y))
        if let line {
            line.setFill()
            let width = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
            context.fill(CGRect(x: left, y: point.y + layoutFragmentFrame.height - 1 + lineDrop, width: width, height: 1))
        }
    }
}

/// Gives each paragraph of a note a fragment that knows its mark.
nonisolated final class NoteFragments: NSObject, NSTextLayoutManagerDelegate {
    private let ink: UIColor, quiet: UIColor, chip: UIColor, file: UIColor, headingLine: UIColor, rowLine: UIColor

    @MainActor override init() {
        (ink, quiet) = (UIColor(Palette.ink), UIColor(Palette.checkBorder))
        (chip, file) = (UIColor(Palette.pill), UIColor(Palette.metaIcon))
        (headingLine, rowLine) = (UIColor(Palette.checkBorder.opacity(0.6)), UIColor(Palette.separator))
    }

    func textLayoutManager(_ manager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation, in element: NSTextElement) -> NSTextLayoutFragment {
        let fragment = NoteFragment(textElement: element, range: element.elementRange)
        guard let text = (element as? NSTextParagraph)?.attributedString else { return fragment }
        if text.length > 0, text.attribute(.noteTable, at: 0, effectiveRange: nil) != nil {
            fragment.row = text.attribute(.noteTableRow, at: 0, effectiveRange: nil) as? NoteTableRow
            fragment.line = (text.attribute(.noteTableLine, at: 0, effectiveRange: nil) as? Bool).map { $0 ? headingLine : rowLine }
            if fragment.row == nil, let p = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle { fragment.lineDrop = p.lineSpacing * 0.45 }
            return fragment
        }
        if text.length > 0, let room = text.attribute(.noteImageRoom, at: 0, effectiveRange: nil) as? CGFloat { fragment.above = room }
        text.enumerateAttribute(.noteFile, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { fragment.hasFile = true; (fragment.chip, fragment.fileTint) = (chip, file); stop.pointee = true }
        }
        // The mark is at the start, past the indent if there is one.
        var at = 0
        while at < text.length {
            var range = NSRange()
            if let mark = text.attribute(.noteMark, at: at, longestEffectiveRange: &range, in: NSRange(location: 0, length: text.length)) as? NoteMark {
                // Only the mark's last space keeps its size.
                fragment.font = text.attribute(.font, at: NSMaxRange(range) - 1, effectiveRange: nil) as? UIFont
                (fragment.mark, fragment.offset, fragment.color) = (mark, at, mark.isBullet ? ink : quiet)
                break
            }
            guard [32, 9].contains((text.string as NSString).character(at: at)) else { break }
            at += 1
        }
        return fragment
    }
}

private nonisolated extension NoteMark {
    var isBullet: Bool { if case .bullet = self { true } else { false } }
}

/// A checkbox in a note, as `TodoCheckbox` draws a to-do's: it fills and swells inside a pale ring, and the tick is drawn.
final class CheckMark: UIView {
    /// Where its line starts in the text.
    var location = 0
    private(set) var isDone = false
    private let ring = CAShapeLayer(), box = CAShapeLayer(), tick = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        ring.opacity = 0
        tick.fillColor = nil
        tick.strokeColor = UIColor.white.cgColor
        (tick.lineCap, tick.lineJoin, tick.strokeEnd) = (.round, .round, 0)
        for l in [ring, box, tick] { layer.addSublayer(l) }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: CheckMark, _) in view.color() }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        color()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let s = bounds.width, u = s / 16, width: CGFloat = s > 20 ? 1.7 : 1.5
        for l in [ring, box, tick] { l.frame = bounds }
        box.path = UIBezierPath(roundedRect: bounds.insetBy(dx: width / 2, dy: width / 2), cornerRadius: s * 0.3 - width / 2).cgPath
        box.lineWidth = width
        ring.path = UIBezierPath(roundedRect: bounds.insetBy(dx: -3, dy: -3), cornerRadius: s * 0.39).cgPath
        let p = UIBezierPath()
        p.move(to: CGPoint(x: 4 * u, y: 8.4 * u))
        p.addLine(to: CGPoint(x: 6.8 * u, y: 11.2 * u))
        p.addLine(to: CGPoint(x: 12.2 * u, y: 5.2 * u))
        tick.path = p.cgPath
        tick.lineWidth = s * 0.115
        CATransaction.commit()
    }

    private func color() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let blue = UIColor(Palette.blue).cgColor
        ring.fillColor = UIColor(Palette.blue.opacity(0.28)).cgColor
        box.fillColor = isDone ? blue : UIColor(Palette.checkFill).resolvedColor(with: traitCollection).cgColor
        box.strokeColor = isDone ? blue : UIColor(Palette.checkBorder).resolvedColor(with: traitCollection).cgColor
        tick.strokeEnd = isDone ? 1 : 0
        CATransaction.commit()
    }

    func set(done: Bool, animated: Bool) {
        guard done != isDone else { return }
        let from = (box.fillColor, box.strokeColor)
        isDone = done
        color()
        guard animated, !UIAccessibility.isReduceMotionEnabled else { return }
        func animate(_ l: CALayer, _ key: String, _ values: [Any?], _ times: [NSNumber], _ duration: TimeInterval) {
            let a = CAKeyframeAnimation(keyPath: key)
            (a.values, a.keyTimes, a.duration) = (values.compactMap(\.self), times, duration)
            l.add(a, forKey: key)
        }
        animate(box, "fillColor", [from.0, box.fillColor], [0, 1], 0.08)
        animate(box, "strokeColor", [from.1, box.strokeColor], [0, 1], 0.08)
        guard done else { return }
        let pop = Motion.Pop.swell + Motion.Pop.settle, peak = NSNumber(value: Motion.Pop.swell / pop)
        animate(layer, "transform.scale", [1, Motion.Pop.scale, 1], [0, peak, 1], pop)
        animate(ring, "opacity", [0, 1, 1, 0], [0, NSNumber(value: peak.doubleValue * 0.6), peak, 1], pop)
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        (draw.fromValue, draw.toValue, draw.duration) = (0, 1, 0.22)
        draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
        tick.add(draw, forKey: "strokeEnd")
    }
}
