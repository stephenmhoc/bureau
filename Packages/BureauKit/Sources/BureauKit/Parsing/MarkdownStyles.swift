import Foundation

/// A line's words and which of them are bold, italic or struck out, apart from the marks that say so. Commands that change a
/// style go through this, so that what they write reads back as just that, with no mark left standing among the words.
struct StyledLine {
    struct Style: OptionSet, Hashable {
        let rawValue: UInt8
        static let bold = Style(rawValue: 1), italic = Style(rawValue: 2), strike = Style(rawValue: 4)

        init(rawValue: UInt8) { self.rawValue = rawValue }
        init?(_ kind: MarkdownInline.Kind) {
            switch kind { case .strong: self = .bold; case .emphasis: self = .italic; case .strike: self = .strike; default: return nil }
        }
    }

    /// A character, or something marks can't go inside, such as code or an address.
    struct Piece {
        var range: NSRange
        var text: String
        var style: Style
        /// Which link it's one of the words of.
        var link: Int?
        var isSpace: Bool { text == " " || text == "\t" || text == "\u{A0}" }
    }

    let line: NSString
    /// Where its words start.
    let from: Int
    let spans: [MarkdownInline.Span]
    private(set) var pieces: [Piece] = []

    init(_ line: NSString, from: Int, spans: [MarkdownInline.Span]) {
        (self.line, self.from, self.spans) = (line, from, spans)
        // What isn't words: a mark, or the parts of a link around its own.
        var skip = [Bool](repeating: false, count: line.length), style = [Style](repeating: [], count: line.length), link: [Int: Int] = [:], solid: [Int: NSRange] = [:]
        for (n, x) in spans.enumerated() {
            let inner = x.inner.location..<NSMaxRange(x.inner)
            if let s = Style(x.kind) { for i in inner { style[i].insert(s) } } else if case .link = x.kind { for i in inner { link[i] = n } } else {
                if solid[x.outer.location].map({ $0.length < x.outer.length }) ?? true { solid[x.outer.location] = x.outer }
                continue
            }
            for i in x.outer.location..<NSMaxRange(x.outer) where !inner.contains(i) { skip[i] = true }
        }
        var i = from
        while i < line.length {
            if skip[i] { i += 1; continue }
            var r = solid[i] ?? line.rangeOfComposedCharacterSequence(at: i)
            if r.location < i { r = NSRange(location: i, length: NSMaxRange(r) - i) }
            if solid[i] == nil, let mark = (i + 1..<max(i + 1, NSMaxRange(r))).first(where: { skip[$0] }) { r.length = mark - i }
            pieces.append(Piece(range: r, text: line.substring(with: r), style: style[i], link: link[i]))
            i = NSMaxRange(r)
        }
    }

    /// One of the characters as it's seen, in UTF-16, or nothing in particular for a space's style.
    struct Unit: Hashable { var unit: UInt16, style: Style, isLink: Bool }

    static func seen(_ pieces: [Piece]) -> [Unit] {
        pieces.flatMap { p in
            let text = p.text.utf16.count == 2 && p.text.hasPrefix("\\") ? String(p.text.dropFirst()) : p.text
            return text.utf16.map { Unit(unit: $0, style: p.isSpace ? [] : p.style, isLink: p.link != nil) }
        }
    }

    func touched(by r: NSRange) -> [Int] { pieces.indices.filter { NSIntersectionRange(pieces[$0].range, r).length > 0 } }

    /// The edits, first to last, that give some of the pieces a style or take it off them, and change nothing else. nil if
    /// Markdown can't say that.
    /// - Parameters:
    ///   - whole: what may be written again: the line, or one of a table's cells.
    ///   - first: edits to make if they do just that.
    ///   - read: the styles in the line once it's changed.
    func setting(_ style: Style, _ isOn: Bool, on touched: [Int], in whole: NSRange, first: [TextEdit], read: (String) -> [MarkdownInline.Span]) -> [TextEdit]? {
        guard let a = touched.first, let b = touched.last else { return nil }
        var new = pieces
        for i in touched { if isOn { new[i].style.insert(style) } else { new[i].style.remove(style) } }
        let expected = Self.seen(new)
        func isRight(_ edits: [TextEdit]) -> Bool {
            guard zip(edits, edits.dropFirst()).allSatisfy({ NSMaxRange($0.range) <= $1.range.location }) else { return false }
            let out = NSMutableString(string: line as String)
            for e in edits.reversed() { out.replaceCharacters(in: e.range, with: e.text) }
            // A star that's only itself can't be left to make a list of the line.
            let line = MarkdownLine(out as String)
            return line.kind != .rule && line.prefix == from && Self.seen(StyledLine(out, from: from, spans: read(out as String)).pieces) == expected
        }
        // Beside words that have it already, it's one stretch with them.
        let joins = isOn && (pieces[..<a].last { !$0.isSpace }?.style.contains(style) == true || pieces[(b + 1)...].first { !$0.isSpace }?.style.contains(style) == true)
        if !joins, isRight(first) { return first }
        // Everything the words are in or right beside is written again, or failing that all of it.
        var part = NSUnionRange(pieces[a].range, pieces[b].range), was = NSRange()
        while part != was {
            was = part
            for x in spans {
                let isNear = x.outer.location <= NSMaxRange(part) && NSMaxRange(x.outer) >= part.location
                if Style(x.kind) != nil ? isNear : NSIntersectionRange(x.outer, part).length > 0 { part = NSUnionRange(part, x.outer) }
            }
        }
        for part in [part, whole] {
            for escapes in [false, true] {
                for order in [[Style.bold, .italic, .strike], [.italic, .bold, .strike]] {
                    var choice = 0, choices = 1
                    while choice < choices {
                        var writer = Writer(order: order, choice: choice)
                        writer.write(new.filter { NSIntersectionRange($0.range, part).length > 0 }, spans, escapes: escapes)
                        choices = 1 << min(writer.italics, 4)
                        choice += 1
                        var edits = writer.edits
                        for x in spans where Style(x.kind) != nil && NSIntersectionRange(x.outer, part).length > 0 {
                            edits.append(TextEdit(NSRange(location: x.outer.location, length: x.inner.location - x.outer.location), ""))
                            edits.append(TextEdit(NSRange(location: NSMaxRange(x.inner), length: NSMaxRange(x.outer) - NSMaxRange(x.inner)), ""))
                        }
                        edits = edits.enumerated().sorted { ($0.element.range.location, $0.offset) < ($1.element.range.location, $1.offset) }.map(\.element)
                        if isRight(edits) { return edits }
                    }
                }
            }
        }
        return isRight(first) ? first : nil
    }

    /// Puts marks around words. Each style is opened once for as far as it goes, those that go on longest first.
    private struct Writer {
        var order: [Style]
        /// Which of the italics are written `_`, as two stars that meet can read as something else.
        var choice: Int
        var italics = 0
        var edits: [TextEdit] = []

        private struct Part {
            var start: Int, end: Int, style: Style, isSpace = false, isMark = false, words: [Piece] = []
            init(link: NSRange, _ words: [Piece]) {
                let all = words.filter { !$0.isSpace }.map(\.style)
                (start, end, self.words) = (link.location, NSMaxRange(link), words)
                style = all.dropFirst().reduce(all.first ?? []) { $0.intersection($1) }
            }
            init(_ p: Piece) { (start, end, style, isSpace, isMark) = (p.range.location, NSMaxRange(p.range), p.style, p.isSpace, ["*", "_", "~"].contains(p.text)) }
        }

        mutating func write(_ pieces: [Piece], _ spans: [MarkdownInline.Span], escapes: Bool) {
            var parts: [Part] = [], i = 0
            while i < pieces.count {
                let p = pieces[i]
                if let link = p.link {
                    // A link is one thing, in whatever all of its words are.
                    var words: [Piece] = []
                    while i < pieces.count, pieces[i].link == link { words.append(pieces[i]); i += 1 }
                    parts.append(Part(link: spans[link].outer, words))
                } else {
                    parts.append(Part(p))
                    i += 1
                }
            }
            write(parts, inside: [], escapes: escapes)
        }

        private mutating func write(_ parts: [Part], inside: Style, escapes: Bool) {
            // Marks go against words, so a space only has what's on both sides of it.
            var parts = parts, before: Style = []
            for i in parts.indices { if parts[i].isSpace { parts[i].style = before } else { before = parts[i].style } }
            before = []
            for i in parts.indices.reversed() { if parts[i].isSpace { parts[i].style.formIntersection(before) } else { before = parts[i].style } }
            var open: [(style: Style, mark: String)] = [], end = parts.first?.start ?? 0
            func put(_ at: Int, _ mark: String) { edits.append(TextEdit(NSRange(location: at, length: 0), mark)) }
            for i in parts.indices {
                let p = parts[i], want = p.style.subtracting(inside)
                if let k = open.firstIndex(where: { !want.contains($0.style) }) {
                    for m in open[k...].reversed() { put(end, m.mark) }
                    open.removeSubrange(k...)
                }
                let new = order.filter { s in want.contains(s) && !open.contains { $0.style == s } }
                func length(_ s: Style) -> Int { parts[i...].firstIndex { !$0.style.contains(s) } ?? parts.count }
                for s in new.enumerated().sorted(by: { (length($1.element), $0.offset) < (length($0.element), $1.offset) }).map(\.element) {
                    var mark = s == .bold ? "**" : s == .strike ? "~~" : "*"
                    if s == .italic {
                        if italics < 4, choice >> italics & 1 == 1 { mark = "_" }
                        italics += 1
                    }
                    put(p.start, mark)
                    open.append((s, mark))
                }
                // One of the words themselves.
                if escapes, p.isMark { put(p.start, "\\") }
                if !p.words.isEmpty { write(p.words.map { Part($0) }, inside: inside.union(p.style), escapes: escapes) }
                end = p.end
            }
            for m in open.reversed() { put(end, m.mark) }
        }
    }
}
