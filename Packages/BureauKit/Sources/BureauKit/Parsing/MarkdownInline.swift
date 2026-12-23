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
        let styles = styles(line as NSString, text, from: from, links: out.compactMap { if case .link = $0.kind { $0.inner } else { nil } })
        // Each kind in the order it's in the line, the outer of two first.
        return out + [Kind.strong, .emphasis, .strike].flatMap { kind in styles.filter { $0.kind == kind }.sorted { $0.outer.location < $1.outer.location } }
    }

    /// A row of one mark, such as `***`, less what's been paired.
    private struct Row { var mark: unichar, start: Int, end: Int, count: Int, opens: Bool, closes: Bool, scope = -1 }

    /// Bold, italic and strikethrough, whose marks pair up as CommonMark says, so that a post looks the same and one's marks are
    /// never taken for another's. What that leaves alone though it's written against its words, as in `**Note:**this`, pairs
    /// up after.
    /// - Parameters:
    ///   - text: the line with what isn't to be read written over.
    ///   - links: their words, which marks don't go in or out of.
    private static func styles(_ line: NSString, _ text: NSString, from: Int, links: [NSRange]) -> [Span] {
        var rows: [Row] = [], i = from
        while i < text.length {
            let c = text.character(at: i), start = i
            i += 1
            guard c == 42 || c == 95 || c == 126 else { continue }
            while i < text.length, text.character(at: i) == c { i += 1 }
            guard c != 126 || i - start == 2 else { continue }
            let before = scalar(line, before: start), after = scalar(line, at: i)
            // A sum, as `2*3*4` is.
            if c == 42, i - start == 1, let before, let after, before.properties.numericType != nil, after.properties.numericType != nil { continue }
            let opens = !isSpace(after) && (!isPunctuation(after) || isSpace(before) || isPunctuation(before)), closes = !isSpace(before) && (!isPunctuation(before) || isSpace(after) || isPunctuation(after))
            rows.append(Row(mark: c, start: start, end: i, count: i - start, opens: opens && (c != 95 || !closes || isPunctuation(before)), closes: closes && (c != 95 || !opens || isPunctuation(after))))
        }
        guard rows.count > 1 else { return [] }
        place(&rows, in: links)
        let paired = pair(&rows)
        rows.removeAll { $0.start == $0.end || $0.mark == 95 }
        guard rows.count > 1 else { return paired }
        for i in rows.indices { (rows[i].opens, rows[i].closes) = (!isSpace(scalar(line, at: rows[i].end)), !isSpace(scalar(line, before: rows[i].start))) }
        place(&rows, in: links + paired.map(\.inner))
        return paired + pair(&rows)
    }

    private static func isSpace(_ c: Unicode.Scalar?) -> Bool { c?.properties.isWhitespace ?? true }

    private static func isPunctuation(_ c: Unicode.Scalar?) -> Bool {
        guard let c else { return false }
        if c.isASCII { return c.value > 32 && c.value < 127 && !(48...57).contains(c.value) && !(65...90).contains(c.value) && !(97...122).contains(c.value) }
        return switch c.properties.generalCategory { case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation: true; default: false }
    }

    private static func scalar(_ s: NSString, at i: Int) -> Unicode.Scalar? {
        guard i < s.length else { return nil }
        let c = s.character(at: i)
        if UTF16.isLeadSurrogate(c), i + 1 < s.length, UTF16.isTrailSurrogate(s.character(at: i + 1)) { return UTF16.decode(UTF16.EncodedScalar([c, s.character(at: i + 1)])) }
        return Unicode.Scalar(c) ?? "x"
    }

    private static func scalar(_ s: NSString, before i: Int) -> Unicode.Scalar? {
        guard i > 0 else { return nil }
        return scalar(s, at: i > 1 && UTF16.isTrailSurrogate(s.character(at: i - 1)) ? i - 2 : i - 1)
    }

    /// Says which of some ranges, none of which cross, each row is right inside.
    private static func place(_ rows: inout [Row], in ranges: [NSRange]) {
        let ranges = ranges.sorted { ($0.location, -$0.length) < ($1.location, -$1.length) }
        var open: [Int] = [], next = 0
        for i in rows.indices {
            while next < ranges.count, ranges[next].location <= rows[i].start { open.append(next); next += 1 }
            while let last = open.last, NSMaxRange(ranges[last]) <= rows[i].start { open.removeLast() }
            rows[i].scope = open.last ?? -1
        }
    }

    private static func pair(_ rows: inout [Row]) -> [Span] {
        struct Key: Hashable { var mark: unichar, scope: Int, opens: Bool, count: Int }
        // Those that may still be opened with, and how far down it's known that there's none for one like it.
        var out: [Span] = [], open: [Int] = [], bottoms: [Key: Int] = [:]
        for i in rows.indices {
            while rows[i].closes, rows[i].start < rows[i].end {
                let r = rows[i], key = Key(mark: r.mark, scope: r.scope, opens: r.opens, count: r.count % 3), bottom = bottoms[key] ?? -1
                var at = open.count - 1
                while at >= 0, open[at] > bottom {
                    let o = rows[open[at]]
                    if o.mark == r.mark, o.scope == r.scope, !((o.closes || r.opens) && r.mark != 126 && (o.count + r.count).isMultiple(of: 3) && !(o.count.isMultiple(of: 3) && r.count.isMultiple(of: 3))) { break }
                    at -= 1
                }
                guard at >= 0, open[at] > bottom else { bottoms[key] = i - 1; break }
                let o = open[at], some = min(rows[o].end - rows[o].start, r.end - r.start), use = some == 2 || some > 3 ? 2 : 1
                let inner = NSRange(location: rows[o].end, length: r.start - rows[o].end)
                out.append(Span(kind: r.mark == 126 ? .strike : use == 2 ? .strong : .emphasis, outer: NSRange(location: inner.location - use, length: inner.length + 2 * use), inner: inner))
                rows[o].end -= use
                rows[i].start += use
                open.removeSubrange((rows[o].start == rows[o].end ? at : at + 1)...)
            }
            if rows[i].opens, rows[i].start < rows[i].end { open.append(i) }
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
        // What comes after isn't known here, and a `<` or a backslash at the end could make something of it.
        let end = words.utf16.last == 60 ? 1 : words.utf16.reversed().prefix { $0 == 92 }.count % 2
        var at = Set<Int>()
        let s = words as NSString
        // With more marks than are read, there's no telling which of them would be some.
        let isMany = words.utf16.count(where: marks.contains) > 1000
        if isMany { for i in 0..<s.length where s.character(at: i) != 58 && marks.contains(s.character(at: i)) { at.insert(i) } } else { at = keeping(spans(words)) }
        // Those in code as well, which it won't be once its backticks have one.
        for m in escape.matches(in: words, range: NSRange(location: 0, length: s.length)) {
            at.insert(m.range.location)
            // The backslash no longer keeps the mark after it from being one.
            if marks.contains(s.character(at: m.range.location + 1)) { at.insert(m.range.location + 1) }
        }
        // A tag would be one again in a post.
        for i in 0..<max(0, s.length - 1) where s.character(at: i) == 60 {
            if let c = Unicode.Scalar(s.character(at: i + 1)), CharacterSet.letters.contains(c) || "/!?".unicodeScalars.contains(c) { at.insert(i) }
        }
        if end == 1 { at.insert(s.length - 1) }
        guard !at.isEmpty else { return words }
        let out = NSMutableString(string: words)
        for i in at.sorted(by: >) { out.insert("\\", at: i) }
        // Marks that were among those, or in what was code, may be some now.
        while !isMany, case let left = keeping(spans(out as String)), !left.isEmpty {
            // One with a backslash already has only to lose the mark that made a pair of it.
            func isKept(_ i: Int) -> Bool { var n = 0; while i > n, out.character(at: i - n - 1) == 92 { n += 1 }; return n % 2 == 1 }
            let new = left.filter { !isKept($0) }
            guard !new.isEmpty else { break }
            for i in new.sorted(by: >) { out.insert("\\", at: i) }
        }
        return out as String
    }

    /// Where backslashes go for none of these to be a mark.
    private static func keeping(_ spans: [Span]) -> Set<Int> {
        var at = Set<Int>()
        for span in spans {
            switch span.kind {
            case .address, .escape: break
            case .link, .image: at.insert(span.inner.location - 1)
            default:
                at.formUnion(span.outer.location..<span.inner.location)
                at.formUnion(NSMaxRange(span.inner)..<NSMaxRange(span.outer))
            }
        }
        return at
    }
}
