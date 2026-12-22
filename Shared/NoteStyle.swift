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

    init(size: CGFloat) {
        self.size = size
        func serif(_ scale: CGFloat, _ weight: PlatformFont.Weight, italic: Bool = false) -> PlatformFont {
            var d = PlatformFont.systemFont(ofSize: size * scale, weight: weight).fontDescriptor
            d = d.withDesign(.serif) ?? d
            #if os(macOS)
            if italic { d = d.withSymbolicTraits(d.symbolicTraits.union(.italic)) }
            return NSFont(descriptor: d, size: size * scale) ?? .systemFont(ofSize: size * scale, weight: weight)
            #else
            if italic { d = d.withSymbolicTraits(d.symbolicTraits.union(.traitItalic)) ?? d }
            return UIFont(descriptor: d, size: size * scale)
            #endif
        }
        fonts = ["body": serif(1, .regular), "bold": serif(1, .bold), "italic": serif(1, .regular, italic: true), "both": serif(1, .bold, italic: true),
                 "h1": serif(1.5, .semibold), "h2": serif(1.25, .semibold), "h3": serif(1.08, .semibold),
                 "code": .monospacedSystemFont(ofSize: size * 0.86, weight: .regular), "none": .systemFont(ofSize: 0.01)]
    }

    var body: PlatformFont { fonts["body"]! }

    private static let ink = PlatformColor(Palette.ink), quiet = PlatformColor(Palette.checkBorder), muted = PlatformColor(Palette.muted)
    private static let link = PlatformColor(Palette.textButton), code = PlatformColor(Palette.pill)

    /// What new text starts as.
    var base: [NSAttributedString.Key: Any] { [.font: body, .foregroundColor: Self.ink, .paragraphStyle: paragraph()] }

    private func paragraph(indent: CGFloat = 0, hang: CGFloat = 0, before: CGFloat = 0, after: CGFloat = 0.35) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = size * 0.28
        p.firstLineHeadIndent = indent
        p.headIndent = indent + hang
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
    func style(_ storage: NSTextStorage, around range: NSRange? = nil, active: NSRange?) {
        let s = storage.string as NSString, whole = NSRange(location: 0, length: s.length)
        // Opening or closing a code block changes every line after it.
        let marks = Self.fences(in: s), count = marks.count
        var codeLines = IndexSet()
        for i in stride(from: 0, to: count, by: 2) {
            let end = i + 1 < count ? NSMaxRange(marks[i + 1]) : s.length
            if end > marks[i].location { codeLines.insert(integersIn: marks[i].location..<end) }
        }
        var target = range.map { NSIntersectionRange($0, whole) } ?? whole
        if count != fences { target = whole }
        fences = count
        target = s.lineRange(for: target)
        storage.beginEditing()
        defer { storage.endEditing() }
        var at = target.location
        repeat {
            let l = s.lineRange(for: NSRange(location: at, length: 0))
            let isActive = active.map { $0.location <= NSMaxRange(l) && NSMaxRange($0) >= l.location && (NSMaxRange(l) == s.length || $0.location < NSMaxRange(l)) } ?? false
            styleLine(storage, s, l, active: isActive, inCode: codeLines.contains(l.location))
            at = NSMaxRange(l)
        } while at < NSMaxRange(target)
    }

    /// The lines that open or close a code block. It runs at every key, so it looks for the marks rather than reading every line.
    private static func fences(in s: NSString) -> [NSRange] {
        var out: [NSRange] = []
        for mark in ["```", "~~~"] {
            var at = 0
            while at < s.length {
                let found = s.range(of: mark, options: .literal, range: NSRange(location: at, length: s.length - at))
                guard found.location != NSNotFound else { break }
                let l = s.lineRange(for: found)
                if MarkdownLine(s.substring(with: l).trimmingCharacters(in: .newlines)).kind == .fence { out.append(l) }
                at = NSMaxRange(l)
            }
        }
        return out.sorted { $0.location < $1.location }
    }

    private func styleLine(_ storage: NSTextStorage, _ s: NSString, _ l: NSRange, active: Bool, inCode: Bool) {
        guard l.length > 0 else { return }
        storage.setAttributes(base, range: l)
        let text = s.substring(with: l).trimmingCharacters(in: .newlines), line = MarkdownLine(text)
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
            storage.addAttributes([.font: fonts[font]!, .paragraphStyle: paragraph(before: 0.6, after: 0.25)], range: l)
            hide(mark)
        case .bullet, .check, .number:
            // The mark stays its own width, so the words line up under each other; the text view draws over it.
            let level = line.indent / 2, step = size * 1.5
            let sign = NSRange(location: l.location + line.indent, length: line.prefix - line.indent)
            if line.indent > 0 { storage.addAttributes([.font: fonts["none"]!], range: NSRange(location: l.location, length: line.indent)) }
            // Kern makes every mark one step wide, whatever it's made of. One that's drawn over is only its last space, which keeps
            // the line's height: "[x]" and "[ ]" would otherwise come out differently.
            var width = s.substring(with: sign).size(withAttributes: [.font: body]).width
            if case .number = line.kind {} else {
                storage.addAttribute(.font, value: fonts["none"]!, range: NSRange(location: sign.location, length: sign.length - 1))
                width = " ".size(withAttributes: [.font: body]).width
            }
            storage.addAttribute(.kern, value: step - width, range: NSRange(location: NSMaxRange(sign) - 1, length: 1))
            storage.addAttribute(.paragraphStyle, value: paragraph(indent: CGFloat(level) * step, hang: step, after: 0.2), range: l)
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
        case .body, .fence:
            // A blank line is space enough by itself.
            if text.allSatisfy(\.isWhitespace) { storage.addAttribute(.paragraphStyle, value: NSParagraphStyle.default, range: l) }
        }
        inline(storage, NSRange(location: NSMaxRange(mark), length: max(0, l.length - line.prefix)), heading: font != "body", hide: hide)
    }

    private func inline(_ storage: NSTextStorage, _ r: NSRange, heading: Bool, hide: (NSRange) -> Void) {
        guard r.length > 0 else { return }
        let text = storage.string
        var literal = IndexSet(), bold = IndexSet()
        func each(_ p: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) {
            p.enumerateMatches(in: text, options: [.withTransparentBounds], range: r) { m, _, _ in
                if let m, !literal.contains(m.range.location) { body(m) }
            }
        }
        func ends(_ m: NSTextCheckingResult, _ n: Int) {
            hide(NSRange(location: m.range.location, length: n))
            hide(NSRange(location: NSMaxRange(m.range) - n, length: n))
        }
        each(Self.codeSpan) { m in
            literal.insert(integersIn: m.range.location..<NSMaxRange(m.range))
            storage.addAttributes([.font: fonts["code"]!, .backgroundColor: Self.code], range: m.range(at: 2))
            ends(m, m.range(at: 1).length)
        }
        each(Self.strong) { m in
            bold.insert(integersIn: m.range.location..<NSMaxRange(m.range))
            if !heading { storage.addAttribute(.font, value: fonts["bold"]!, range: m.range(at: 2)) }
            ends(m, 2)
        }
        each(Self.emphasis) { m in
            let inner = m.range(at: 2).location == NSNotFound ? m.range(at: 4) : m.range(at: 2)
            if !heading { storage.addAttribute(.font, value: fonts[bold.contains(inner.location) ? "both" : "italic"]!, range: inner) }
            ends(m, 1)
        }
        each(Self.strike) { m in
            storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: Self.muted], range: m.range(at: 2))
            ends(m, 2)
        }
        each(Self.words) { m in
            literal.insert(integersIn: m.range.location..<NSMaxRange(m.range))
            storage.addAttributes([.foregroundColor: Self.link, .noteLink: (text as NSString).substring(with: m.range(at: 2))], range: m.range(at: 1))
            hide(NSRange(location: m.range.location, length: 1))
            hide(NSRange(location: NSMaxRange(m.range(at: 1)), length: NSMaxRange(m.range) - NSMaxRange(m.range(at: 1))))
        }
        each(Self.address) { m in
            storage.addAttributes([.foregroundColor: Self.link, .noteLink: (text as NSString).substring(with: m.range)], range: m.range)
        }
    }
}
