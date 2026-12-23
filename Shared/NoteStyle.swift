import BureauKit
import SwiftUI

#if os(macOS)
typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
#else
typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
#endif

/// What a text view draws itself, over marks this leaves invisible: a bullet, a checkbox, a quote's bar, a line across.
nonisolated enum NoteMark: Hashable {
    case bullet(level: Int)
    case check(done: Bool)
    case quote
    case rule
}

nonisolated extension NSAttributedString.Key {
    /// A `NoteMark`, on the characters it stands in for (the dash, or the brackets).
    static let noteMark = NSAttributedString.Key("bureau.noteMark")
    /// Where a link goes, as a String, on the words that stand for it.
    static let noteLink = NSAttributedString.Key("bureau.noteLink")
}

/// Styles a note's Markdown as it's written. It only sets attributes: the text is always plain Markdown, which is what
/// syncs and what agents read. Marks such as `**` and `#` show, quietly, only on the line the cursor is on; elsewhere they
/// take no room, so a note reads as finished type.
@MainActor
final class NoteStyler {
    /// The body's size: New York at 17 points on the Mac times its zoom, and Dynamic Type's on the iPhone and iPad.
    let size: CGFloat
    private let fonts: [String: PlatformFont]
    private var fences = 0

    /// - Parameter isCell: for a table's cells, which are set in the interface's face rather than the page's.
    init(size: CGFloat, isCell: Bool = false) {
        self.size = size
        func serif(_ scale: CGFloat, _ weight: PlatformFont.Weight, italic: Bool = false) -> PlatformFont {
            var d = PlatformFont.systemFont(ofSize: size * scale, weight: weight).fontDescriptor
            if !isCell { d = d.withDesign(.serif) ?? d }
            #if os(macOS)
            if italic { d = d.withSymbolicTraits(d.symbolicTraits.union(.italic)) }
            return NSFont(descriptor: d, size: size * scale) ?? .systemFont(ofSize: size * scale, weight: weight)
            #else
            if italic { d = d.withSymbolicTraits(d.symbolicTraits.union(.traitItalic)) ?? d }
            return UIFont(descriptor: d, size: size * scale)
            #endif
        }
        fonts = ["body": serif(1, .regular), "bold": serif(1, .bold), "italic": serif(1, .regular, italic: true), "both": serif(1, .bold, italic: true),
                 "h1": serif(1.5, .semibold), "h2": serif(1.25, .semibold), "h3": serif(1.08, .semibold), "row": serif(1, .semibold),
                 "code": .monospacedSystemFont(ofSize: size * 0.86, weight: .regular), "none": .systemFont(ofSize: 0.01)]
    }

    var body: PlatformFont { fonts["body"]! }

    private static let ink = PlatformColor(Palette.ink), quiet = PlatformColor(Palette.checkBorder), muted = PlatformColor(Palette.muted)
    private static let link = PlatformColor(Palette.textButton), code = PlatformColor(Palette.pill)

    /// What new text starts as.
    var base: [NSAttributedString.Key: Any] { [.font: body, .foregroundColor: Self.ink, .paragraphStyle: paragraph()] }

    private func paragraph(indent: CGFloat = 0, hang: CGFloat = 0, tabs: Int = 0, before: CGFloat = 0, after: CGFloat = 0.35) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = size * 0.28
        p.firstLineHeadIndent = indent
        p.headIndent = indent + hang
        if tabs > 0 {
            // Each tab steps in by one level, ending where the same indent in spaces would.
            let level = size * 1.5
            p.firstLineHeadIndent = indent - CGFloat(tabs) * level
            p.tabStops = (1...tabs).map { NSTextTab(textAlignment: .left, location: p.firstLineHeadIndent + CGFloat($0) * level) }
        }
        p.paragraphSpacingBefore = size * before
        p.paragraphSpacing = size * after
        return p
    }

    private static func pattern(_ s: String) -> NSRegularExpression { try! NSRegularExpression(pattern: s) }
    private static let codeSpan = pattern("(`+)(?!`)(.+?)(?<!`)\\1(?!`)")
    private static let strong = pattern(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let emphasis = pattern(#"(?<![*_\w])([*_])(?=[^\s*_])(.+?)(?<=[^\s*_])\1(?![*_\w])|(?<=\*\*)(\*)(?=[^\s*])(.+?)(?<=[^\s*])\3(?=\*\*)"#)
    private static let strike = pattern(#"(~~)(?=\S)(.+?)(?<=\S)\1"#)
    private static let words = pattern(#"(?<!!)\[([^\]\n]+)\]\(([^)\s]+)\)"#)
    private static let address = pattern(#"(?<![(\w])https?://[^\s<>()]*[^\s<>().,;:!?'"]"#)

    /// - Parameters:
    ///   - range: what changed, or nil for the whole note.
    ///   - active: the selection, whose lines show their marks. nil when the note isn't being edited.
    /// - Returns: the lines it styled, which can be more than asked for.
    @discardableResult
    func style(_ storage: NSTextStorage, around range: NSRange? = nil, active: NSRange?) -> NSRange {
        let s = storage.string as NSString, whole = NSRange(location: 0, length: s.length)
        // Opening or closing a code block changes every line after it.
        let (codeLines, count) = Self.codeLines(s)
        // Not `NSIntersectionRange`, which moves an empty range, such as a blank line's, to the start.
        var target = range.map { r in
            let from = min(max(0, r.location), s.length)
            return NSRange(location: from, length: min(r.length, s.length - from))
        } ?? whole
        if count != fences { target = whole }
        fences = count
        target = s.lineRange(for: target)
        storage.beginEditing()
        defer { storage.endEditing() }
        var at = target.location
        repeat {
            let l = s.lineRange(for: NSRange(location: at, length: 0)), end = NSMaxRange(l)
            // The end of the note is on its last line, unless that line is finished.
            let isLast = end == s.length && l.length > 0 && !Self.isLineEnd(s.character(at: end - 1))
            let isActive = active.map { $0.location <= end && NSMaxRange($0) >= l.location && (isLast || $0.location < end) } ?? false
            styleLine(storage, s, l, active: isActive, inCode: codeLines.contains(l.location))
            at = end
        } while at < NSMaxRange(target)
        return target
    }

    /// Sets a table cell's words. Its lines are only ever words: a dash that starts one isn't a list.
    /// - Parameter active: the selection, while the cell is written in.
    func styleCell(_ cell: NSMutableAttributedString, heading: Bool, alignment: NSTextAlignment, active: NSRange?) {
        let p = NSMutableParagraphStyle(), s = cell.string as NSString
        p.lineSpacing = (size * 0.12).rounded()
        p.alignment = alignment
        cell.setAttributes([.font: heading ? fonts["row"]! : body, .foregroundColor: Self.ink, .paragraphStyle: p], range: NSRange(location: 0, length: s.length))
        var at = 0
        while at < s.length {
            var end = 0, contents = 0
            s.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: at, length: 0))
            let line = NSRange(location: at, length: contents - at), isActive = active.map { $0.location <= contents && NSMaxRange($0) >= at } ?? false
            inline(cell, s.substring(with: line), at: at, NSRange(location: 0, length: line.length), heading: heading) { r in
                cell.addAttributes(isActive ? [.foregroundColor: Self.quiet] : [.font: fonts["none"]!, .foregroundColor: PlatformColor.clear], range: r)
            }
            at = end
        }
    }

    private static func isLineEnd(_ c: unichar) -> Bool { c == 10 || c == 13 || c == 0x2028 || c == 0x2029 || c == 0x85 }

    /// Where the fenced code blocks are, and how many fences there are. This reads the whole note at every keystroke, so it
    /// goes over the characters once, looking only at how each line starts.
    private static func codeLines(_ s: NSString) -> (lines: IndexSet, fences: Int) {
        var text = [unichar](repeating: 0, count: s.length)
        s.getCharacters(&text, range: NSRange(location: 0, length: s.length))
        var lines = IndexSet(), fences = 0, open: Int?
        text.withUnsafeBufferPointer { t in
            var i = 0
            while i < t.count {
                let start = i
                while i < t.count, t[i] == 32 || t[i] == 9 { i += 1 }
                let isFence = i + 2 < t.count && (t[i] == 96 || t[i] == 126) && t[i + 1] == t[i] && t[i + 2] == t[i]
                while i < t.count, !isLineEnd(t[i]) { i += 1 }
                if i + 1 < t.count, t[i] == 13, t[i + 1] == 10 { i += 1 }
                i = min(i + 1, t.count)
                guard isFence else { continue }
                fences += 1
                if let from = open { lines.insert(integersIn: from..<i); open = nil } else { open = start }
            }
            if let from = open { lines.insert(integersIn: from..<t.count) }
        }
        return (lines, fences)
    }

    private func styleLine(_ storage: NSTextStorage, _ s: NSString, _ l: NSRange, active: Bool, inCode: Bool) {
        guard l.length > 0 else { return }
        storage.setAttributes(base, range: l)
        var end = l.length
        while end > 0, Self.isLineEnd(s.character(at: l.location + end - 1)) { end -= 1 }
        let text = s.substring(with: NSRange(location: l.location, length: end)), line = MarkdownLine(text)
        let mark = NSRange(location: l.location, length: line.prefix)
        func hide(_ r: NSRange) {
            storage.addAttributes(active ? [.foregroundColor: Self.quiet] : [.font: fonts["none"]!, .foregroundColor: PlatformColor.clear], range: r)
        }
        if inCode {
            storage.addAttributes([.font: fonts["code"]!, .foregroundColor: line.kind == .fence ? Self.quiet : Self.ink, .paragraphStyle: paragraph(after: 0)], range: l)
            return
        }
        var font = "body"
        switch line.kind {
        case .heading(let n):
            font = n == 1 ? "h1" : n == 2 ? "h2" : "h3"
            storage.addAttributes([.font: fonts[font]!, .paragraphStyle: paragraph(before: 0.3, after: 0.2)], range: l)
            hide(mark)
        case .bullet, .check, .number:
            // The mark stays its own width, so the words line up under each other; the text view draws over it.
            let tabs = text.utf16.prefix(line.indent).count { $0 == 9 }, level = tabs + (line.indent - tabs) / 2
            var step = size * 1.5
            let sign = NSRange(location: l.location + line.indent, length: line.prefix - line.indent)
            if line.indent > 0 { storage.addAttributes([.font: fonts["none"]!], range: NSRange(location: l.location, length: line.indent)) }
            let width = s.substring(with: sign).size(withAttributes: [.font: body]).width
            let indent = CGFloat(level) * step
            // A long number takes the room it needs.
            if case .number = line.kind { step = max(step, width) }
            // Kern makes every mark one step wide, whatever it's made of. A narrow mark's room goes after it. A wide one, such
            // as `- [x] `, is drawn in over all its characters, since one can't give up more than its own width.
            let spread = step < width ? sign : NSRange(location: NSMaxRange(sign) - 1, length: 1)
            storage.addAttribute(.kern, value: (step - width) / CGFloat(spread.length), range: spread)
            storage.addAttribute(.paragraphStyle, value: paragraph(indent: indent, hang: step, tabs: tabs, after: 0.2), range: l)
            if case .number = line.kind { storage.addAttribute(.foregroundColor, value: Self.muted, range: sign) } else {
                let drawn: NoteMark = if case .check(let done) = line.kind { .check(done: done) } else { .bullet(level: level) }
                storage.addAttributes([.foregroundColor: PlatformColor.clear, .noteMark: drawn], range: sign)
            }
            if case .check(true) = line.kind {
                storage.addAttribute(.foregroundColor, value: Self.muted, range: NSRange(location: NSMaxRange(mark), length: max(0, NSMaxRange(l) - NSMaxRange(mark))))
            }
        case .quote:
            storage.addAttributes([.foregroundColor: Self.muted, .paragraphStyle: paragraph(indent: size, hang: 0), .noteMark: NoteMark.quote], range: l)
            hide(mark)
        case .rule:
            if active { storage.addAttribute(.foregroundColor, value: Self.quiet, range: l) } else {
                storage.addAttributes([.foregroundColor: PlatformColor.clear, .noteMark: NoteMark.rule], range: l)
            }
            return
        case .table:
            storage.addAttributes([.font: fonts["code"]!, .paragraphStyle: paragraph(after: 0)], range: l)
            return
        case .body where text.allSatisfy(\.isWhitespace):
            // A blank line is space enough between paragraphs without theirs too.
            storage.addAttribute(.paragraphStyle, value: paragraph(after: 0), range: l)
            return
        case .body, .fence:
            break
        }
        inline(storage, text, at: l.location, NSRange(location: line.prefix, length: max(0, (text as NSString).length - line.prefix)), heading: font != "body", hide: hide)
    }

    /// - Parameter at: where the line starts in the note; `r` is within the line. The patterns run on the line alone, since
    ///   handing them the note would copy it for every line.
    private func inline(_ storage: NSMutableAttributedString, _ line: String, at start: Int, _ r: NSRange, heading: Bool, hide: (NSRange) -> Void) {
        guard r.length > 0, line.utf16.contains(where: { $0 == 42 || $0 == 95 || $0 == 96 || $0 == 126 || $0 == 91 || $0 == 58 }) else { return }
        let ns = line as NSString
        func moved(_ r: NSRange) -> NSRange { NSRange(location: r.location + start, length: r.length) }
        var literal = IndexSet(), bold = IndexSet()
        func each(_ p: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) {
            p.enumerateMatches(in: line, options: [.withTransparentBounds], range: r) { m, _, _ in
                if let m, !literal.contains(m.range.location) { body(m) }
            }
        }
        /// Sets type on words, leaving any code among them as code.
        func set(_ font: String, _ r: NSRange) {
            guard let words = Range(r) else { return }
            for part in IndexSet(integersIn: words).subtracting(literal).rangeView { storage.addAttribute(.font, value: fonts[font]!, range: moved(NSRange(part))) }
        }
        func ends(_ m: NSTextCheckingResult, _ n: Int) {
            hide(moved(NSRange(location: m.range.location, length: n)))
            hide(moved(NSRange(location: NSMaxRange(m.range) - n, length: n)))
        }
        each(Self.codeSpan) { m in
            literal.insert(integersIn: m.range.location..<NSMaxRange(m.range))
            storage.addAttributes([.font: fonts["code"]!, .backgroundColor: Self.code], range: moved(m.range(at: 2)))
            ends(m, m.range(at: 1).length)
        }
        each(Self.strong) { m in
            bold.insert(integersIn: m.range.location..<NSMaxRange(m.range))
            if !heading { set("bold", m.range(at: 2)) }
            ends(m, 2)
        }
        each(Self.emphasis) { m in
            let inner = m.range(at: 2).location == NSNotFound ? m.range(at: 4) : m.range(at: 2)
            if !heading { set(bold.contains(inner.location) ? "both" : "italic", inner) }
            ends(m, 1)
        }
        each(Self.strike) { m in
            storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: Self.muted], range: moved(m.range(at: 2)))
            ends(m, 2)
        }
        each(Self.words) { m in
            literal.insert(integersIn: m.range.location..<NSMaxRange(m.range))
            storage.addAttributes([.foregroundColor: Self.link, .noteLink: ns.substring(with: m.range(at: 2))], range: moved(m.range(at: 1)))
            #if os(macOS)
            // The words can say anything, so resting the pointer on them shows where they really go.
            storage.addAttribute(.toolTip, value: ns.substring(with: m.range(at: 2)), range: moved(m.range(at: 1)))
            #endif
            hide(moved(NSRange(location: m.range.location, length: 1)))
            hide(moved(NSRange(location: NSMaxRange(m.range(at: 1)), length: NSMaxRange(m.range) - NSMaxRange(m.range(at: 1)))))
        }
        each(Self.address) { m in
            storage.addAttributes([.foregroundColor: Self.link, .noteLink: ns.substring(with: m.range)], range: moved(m.range))
        }
    }
}
