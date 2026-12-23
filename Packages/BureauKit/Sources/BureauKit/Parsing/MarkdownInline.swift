import Foundation

/// The marks among one line's words: where bold, code, links and the rest start and end. The editor's styling, its commands,
/// and copying all read a line this way, so they agree on what's bold.
public enum MarkdownInline {
    public enum Kind: Hashable, Sendable {
        case strong, emphasis, strike, code, image(String), link(String), address(String)
        /// A backslash, and the character it makes ordinary.
        case escape
    }

    public struct Span: Hashable, Sendable {
        public var kind: Kind
        /// With its marks, and the words alone, in the line's UTF-16.
        public var outer: NSRange
        public var inner: NSRange
    }

    private static func pattern(_ s: String) -> NSRegularExpression { try! NSRegularExpression(pattern: s) }
    // None looks further than a couple of thousand characters, and a line with thousands of marks is left as it is: notes come
    // from agents and other places too, and one made of marks that never close would otherwise take minutes.
    private static let escape = pattern(#"\\[!-/:-@\[-`{-~]"#)
    private static let code = pattern("(`+)(?!`)(.{1,2000}?)(?<!`)\\1(?!`)")
    // An address may have brackets in it, as Wikipedia's do, if they're in pairs.
    private static let words = pattern(#"(!?)\[((?:[^\[\]\\\n]|\\.){0,1000})\]\(((?:[^()\s]|\([^()\s]{0,1000}\)){1,3000})\)"#)
    private static let address = pattern(#"(?<![\w/])https?://(?:[^\s<>()\[\]`]|\([^\s<>()]{0,1000}\)){1,3000}"#)
    private static let strong = pattern(#"(\*\*|__)(?=\S)(.{1,2000}?)(?<=\S)\1(?!(?<=\*)\*|(?<=_)_)"#)
    private static let emphasis = pattern(#"(?<![*_\w])([*_])(?=[^\s*_])(.{1,2000}?)(?<=[^\s*_])\1(?![*_\w])"#)
    private static let strike = pattern(#"(~~)(?=\S)(.{1,2000}?)(?<=\S)\1"#)

    private static let marks = Set("*_`~[:\\".utf16)

    /// - Parameter from: where the line's words start, after a list's or heading's mark.
    public static func spans(_ line: String, from: Int = 0) -> [Span] {
        guard case let count = line.utf16.count(where: marks.contains), count > 0, count < 4000 else { return [] }
        var out: [Span] = []
        // What's been read already is written over, so that a `_` in an address or in code isn't taken for a mark: with a
        // letter where the words around should see one, and otherwise with something that's neither a letter nor a space.
        let text = NSMutableString(string: line), letter = "x", other = "\u{FFFC}"
        func cover(_ r: NSRange, _ with: String) { text.replaceCharacters(in: r, with: String(repeating: with, count: r.length)) }
        func each(_ p: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) {
            guard from < text.length else { return }
            for m in p.matches(in: text as String, options: .withTransparentBounds, range: NSRange(location: from, length: text.length - from)) { body(m) }
        }
        func add(_ kind: Kind, _ m: NSTextCheckingResult, _ inner: NSRange) { out.append(Span(kind: kind, outer: m.range, inner: inner)) }
        func ends(_ s: NSRange, _ inner: NSRange) -> [NSRange] {
            [NSRange(location: s.location, length: inner.location - s.location), NSRange(location: NSMaxRange(inner), length: NSMaxRange(s) - NSMaxRange(inner))]
        }
        // A backslash means nothing inside code, so code that starts before one is found first.
        if line.utf16.contains(96) {
            each(code) { m in
                var before = 0
                while m.range.location - before - 1 >= 0, text.character(at: m.range.location - before - 1) == 92 { before += 1 }
                guard before.isMultiple(of: 2) else { return }
                add(.code, m, m.range(at: 2))
                cover(m.range, letter)
            }
        }
        if line.utf16.contains(92) {
            each(escape) { m in
                add(.escape, m, NSRange(location: m.range.location + 1, length: 1))
                cover(m.range, other)
            }
        }
        if line.utf16.contains(91) {
            each(words) { m in
                let url = (line as NSString).substring(with: m.range(at: 3)), isImage = m.range(at: 1).length > 0
                // `[](address)` shows nothing at all, so it's left as it's written.
                guard isImage || m.range(at: 2).length > 0 else { return }
                add(isImage ? .image(url) : .link(url), m, m.range(at: 2))
                for r in ends(m.range, m.range(at: 2)) { cover(r, other) }
            }
        }
        each(address) { m in
            var r = m.range
            // What ends a sentence isn't the address's, nor are marks around it.
            while r.length > 0, let c = Unicode.Scalar(text.character(at: NSMaxRange(r) - 1)), ".,;:!?'\"*_~’”".unicodeScalars.contains(c) { r.length -= 1 }
            let url = (line as NSString).substring(with: r)
            guard url.utf16.count > 8, !url.hasSuffix("//") else { return }
            out.append(Span(kind: .address(url), outer: r, inner: r))
            cover(r, letter)
        }
        for (p, kind) in [(strong, Kind.strong), (emphasis, .emphasis), (strike, .strike)] {
            each(p) { m in
                add(kind, m, m.range(at: 2))
                for r in ends(m.range, m.range(at: 2)) { cover(r, other) }
            }
        }
        return out
    }

    /// An address as it can go between a link's brackets.
    public static func destination(_ url: String) -> String {
        var out = url.trimmingCharacters(in: .whitespacesAndNewlines), depth = 0
        for (c, with) in [("\\", "%5C"), ("<", "%3C"), (">", "%3E"), ("|", "%7C")] { out = out.replacingOccurrences(of: c, with: with) }
        out = out.components(separatedBy: .whitespacesAndNewlines).joined(separator: "%20")
        var deepest = 0, isPaired = true
        for c in out.utf8 {
            if c == 40 { depth += 1; deepest = max(deepest, depth) } else if c == 41 { depth -= 1; if depth < 0 { isPaired = false } }
        }
        if !isPaired || depth != 0 || deepest > 1 { out = out.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29") }
        return out
    }

    /// Words from elsewhere as they can stand in a note: a mark that would change how they look has a backslash before it, and
    /// nothing else does.
    public static func literal(_ words: String) -> String {
        guard words.utf16.contains(where: { marks.contains($0) || $0 == 60 }) else { return words }
        var at = Set<Int>()
        let s = words as NSString
        for span in spans(words) {
            switch span.kind {
            case .address: break
            case .escape:
                at.insert(span.outer.location)
                // The backslash no longer keeps the mark after it from being one.
                if marks.contains(s.character(at: span.inner.location)) { at.insert(span.inner.location) }
            case .link, .image: at.insert(span.inner.location - 1)
            default:
                at.formUnion(span.outer.location..<span.inner.location)
                at.formUnion(NSMaxRange(span.inner)..<NSMaxRange(span.outer))
            }
        }
        // A tag would be one again in a post.
        for i in 0..<max(0, s.length - 1) where s.character(at: i) == 60 {
            if let c = Unicode.Scalar(s.character(at: i + 1)), CharacterSet.letters.contains(c) || "/!?".unicodeScalars.contains(c) { at.insert(i) }
        }
        guard !at.isEmpty else { return words }
        let out = NSMutableString(string: words)
        for i in at.sorted(by: >) { out.insert("\\", at: i) }
        return out as String
    }
}
