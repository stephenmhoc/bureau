import Foundation

/// One replacement in a text, in UTF-16 as the text views count, and where the selection goes after it.
public struct TextEdit: Hashable, Sendable {
    public var range: NSRange
    public var text: String
    public var selection: NSRange?

    public init(_ range: NSRange, _ text: String, selection: NSRange? = nil) {
        (self.range, self.text, self.selection) = (range, text, selection)
    }

    /// The small edits that turn one text into another, last first, so applying them in order keeps every range right
    /// and leaves the lines that didn't change alone, selection included.
    public static func edits(from old: String, to new: String) -> [TextEdit] {
        // Compared as UTF-16 throughout: Swift calls an accented letter equal however it's written, but its length differs,
        // and every range after it would be off.
        guard !old.utf16.elementsEqual(new.utf16) else { return [] }
        func lines(_ s: String) -> [String] {
            var out: [String] = []
            (s as NSString).enumerateSubstrings(in: NSRange(location: 0, length: (s as NSString).length), options: [.byLines, .substringNotRequired]) { _, _, full, _ in
                out.append((s as NSString).substring(with: full))
            }
            return out
        }
        let a = lines(old), b = lines(new)
        var starts = [0]
        for line in a { starts.append(starts.last! + line.utf16.count) }
        // Runs of changed lines, as (old lines, new text).
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in b.difference(from: a, by: { $0.utf16.elementsEqual($1.utf16) }) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): inserted.insert(i)
            }
        }
        var out: [TextEdit] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            let i0 = i, j0 = j
            while i < a.count, removed.contains(i) { i += 1 }
            while j < b.count, inserted.contains(j) { j += 1 }
            if i > i0 || j > j0 {
                out.append(trimmed(a[i0..<i].joined(), b[j0..<j].joined(), at: starts[i0]))
            } else {
                i += 1
                j += 1
            }
        }
        return out.reversed()
    }

    /// Leaves out what the two have in common at each end, without splitting a character.
    private static func trimmed(_ old: String, _ new: String, at start: Int) -> TextEdit {
        let prefix = old.commonPrefix(with: new, options: .literal)
        let a = old.dropFirst(prefix.count), b = new.dropFirst(prefix.count)
        guard old.hasPrefix(prefix), new.hasPrefix(prefix), a.utf16.count + prefix.utf16.count == old.utf16.count else {
            return TextEdit(NSRange(location: start, length: old.utf16.count), new)
        }
        var suffix = 0, x = a.endIndex, y = b.endIndex
        while x > a.startIndex, y > b.startIndex, a[a.index(before: x)].utf16.elementsEqual(b[b.index(before: y)].utf16) {
            x = a.index(before: x)
            y = b.index(before: y)
            suffix += a[x].utf16.count
        }
        return TextEdit(NSRange(location: start + prefix.utf16.count, length: a.utf16.count - suffix), String(b[..<y]))
    }
}

/// What one line of a note is, as far as editing and styling it go.
public struct MarkdownLine: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case body, heading(Int), bullet, number(Int), check(Bool), quote, rule, fence, table
    }

    public var kind: Kind
    /// The leading spaces or tabs.
    public var indent: Int
    /// Everything before the words: the indent and the mark, such as "  - [ ] ".
    public var prefix: Int

    public var isList: Bool {
        switch kind { case .bullet, .number, .check: true; default: false }
    }

    private static let list = try! NSRegularExpression(pattern: #"^([ \t]*)(?:([-+*])|(\d{1,9})[.)])[ \t](?:\[([ xX])\][ \t])?"#)

    /// - Parameter line: one line, without its line ending.
    public init(_ line: String) {
        let ns = line as NSString, all = NSRange(location: 0, length: ns.length)
        indent = line.utf16.prefix { $0 == 32 || $0 == 9 }.count
        prefix = indent
        kind = .body
        let rest = line.drop { $0 == " " || $0 == "\t" }
        if rest.hasPrefix("```") || rest.hasPrefix("~~~") { kind = .fence; prefix = ns.length; return }
        let marks = rest.filter { !$0.isWhitespace }
        if marks.count >= 3, let c = marks.first, "-*_".contains(c), marks.allSatisfy({ $0 == c }) { kind = .rule; prefix = ns.length; return }
        if let m = Self.list.firstMatch(in: line, range: all) {
            prefix = m.range.length
            if m.range(at: 4).location != NSNotFound { kind = .check(ns.substring(with: m.range(at: 4)) != " ") }
            else if m.range(at: 3).location != NSNotFound { kind = .number(Int(ns.substring(with: m.range(at: 3))) ?? 1) }
            else { kind = .bullet }
            return
        }
        guard indent < 4 else { return }
        let hashes = rest.prefix { $0 == "#" }.count
        if (1...6).contains(hashes), rest.dropFirst(hashes).first == " " { kind = .heading(hashes); prefix = indent + hashes + 1 }
        else if rest.hasPrefix(">") { kind = .quote; prefix = indent + (rest.dropFirst().first == " " ? 2 : 1) }
        else if rest.hasPrefix("|") { kind = .table; prefix = indent }
    }
}

/// What the editor's keys and buttons do to a note's Markdown, the same on every device. Each returns the edit to
/// make, or nil when there's nothing to do (or, for Return and Tab, when the key should do what it always does).
public enum MarkdownEditing {
    public enum Block: Hashable, Sendable { case body, title, heading, subheading, bullet, number, check, quote }

    static func line(_ s: NSString, at location: Int) -> (range: NSRange, line: MarkdownLine, text: String) {
        var start = 0, end = 0, contents = 0
        s.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: min(location, s.length), length: 0))
        let range = NSRange(location: start, length: contents - start), text = s.substring(with: range)
        return (range, MarkdownLine(text), text)
    }

    /// The end of the line before one that starts at a place, before its ending, which on Windows is two characters.
    public static func endOfLine(before start: Int, in text: String) -> Int {
        var end = 0
        (text as NSString).getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: max(0, start - 1), length: 0))
        return end
    }

    /// Every line a selection touches.
    static func lines(_ s: NSString, in selection: NSRange) -> [(range: NSRange, line: MarkdownLine, text: String)] {
        var out: [(range: NSRange, line: MarkdownLine, text: String)] = [], at = selection.location
        repeat {
            let l = line(s, at: at)
            out.append(l)
            let next = NSMaxRange(s.lineRange(for: NSRange(location: l.range.location, length: 0)))
            guard next > at else { break }
            at = next
        } while at < NSMaxRange(selection)
        return out
    }

    /// The lines that open or close a code block, among those that start before a place.
    private static func fences(_ s: NSString, before end: Int) -> [NSRange] {
        var text = [unichar](repeating: 0, count: s.length)
        s.getCharacters(&text, range: NSRange(location: 0, length: s.length))
        func isEnd(_ c: unichar) -> Bool { c == 10 || c == 13 || c == 0x2028 || c == 0x2029 || c == 0x85 }
        var out: [NSRange] = []
        text.withUnsafeBufferPointer { t in
            var i = 0
            while i < end {
                let start = i
                while i < t.count, t[i] == 32 || t[i] == 9 { i += 1 }
                let isFence = i + 2 < t.count && (t[i] == 96 || t[i] == 126) && t[i + 1] == t[i] && t[i + 2] == t[i]
                while i < t.count, !isEnd(t[i]) { i += 1 }
                if i + 1 < t.count, t[i] == 13, t[i + 1] == 10 { i += 1 }
                i = min(i + 1, t.count)
                if isFence { out.append(NSRange(location: start, length: i - start)) }
            }
        }
        return out
    }

    /// Whether a place is inside a fenced code block, where Markdown's marks are only text.
    public static func isInCode(_ text: String, at location: Int) -> Bool {
        let s = text as NSString
        return !fences(s, before: line(s, at: location).range.location).count.isMultiple(of: 2)
    }

    /// Whether a place is in a code block or between backticks, where what's pasted stays as it is.
    public static func isLiteral(_ text: String, at location: Int) -> Bool {
        let l = line(text as NSString, at: location), at = location - l.range.location
        return isInCode(text, at: location) || MarkdownInline.spans(l.text, from: l.line.prefix).contains { $0.kind == .code && $0.inner.location <= at && at <= NSMaxRange($0.inner) }
            // Between two that have nothing in them yet, as Code leaves them.
            || { let s = l.text as NSString; return at > 0 && at < s.length && s.character(at: at - 1) == 96 && s.character(at: at) == 96 }()
    }

    /// The styles in a line. One can't reach from one of a table's cells into another.
    private static func spans(_ l: (range: NSRange, line: MarkdownLine, text: String), _ text: String? = nil) -> [MarkdownInline.Span] {
        let text = text ?? l.text, all = MarkdownInline.spans(text, from: l.line.prefix)
        guard l.line.kind == .table else { return all }
        return all.filter { !(text as NSString).substring(with: $0.outer).contains(/(?:^|[^\\])\|/) }
    }

    /// The fenced code blocks, with their fences. One left open goes on to the end.
    static func codeBlocks(_ text: String) -> [NSRange] {
        let s = text as NSString, all = fences(s, before: s.length)
        return stride(from: 0, to: all.count, by: 2).map { i in
            NSRange(location: all[i].location, length: (i + 1 < all.count ? NSMaxRange(all[i + 1]) : s.length) - all[i].location)
        }
    }

    /// How the lines around a place end: a note from Windows keeps doing it its way.
    static func lineEnding(_ s: NSString, at location: Int) -> String {
        var end = 0, contents = 0
        s.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: min(location, s.length), length: 0))
        if end == contents, contents > 0 {
            // The last line has none, so it's the one before's.
            var start = 0
            s.getLineStart(&start, end: nil, contentsEnd: nil, for: NSRange(location: contents, length: 0))
            guard start > 1 else { return "\n" }
            return s.substring(with: NSRange(location: start - 2, length: 2)) == "\r\n" ? "\r\n" : "\n"
        }
        return end - contents == 2 ? "\r\n" : "\n"
    }

    /// Return in a list starts the next item; on an empty item it ends the list, or steps out one level. At the start of a
    /// ticked item, a new one goes above it, and the ticked one stays as it is.
    public static func newline(_ text: String, _ selection: NSRange) -> TextEdit? {
        let s = text as NSString, l = line(s, at: selection.location)
        guard l.line.isList || l.line.kind == .quote, selection.location >= l.range.location + l.line.prefix, !isInCode(text, at: selection.location) else { return nil }
        if l.range.length == l.line.prefix, selection.length == 0 {
            if l.line.indent > 0, l.line.isList, let out = indent(text, selection, by: -1) { return out }
            return TextEdit(l.range, "", selection: NSRange(location: l.range.location, length: 0))
        }
        let mark: String = switch l.line.kind {
        case .number(let n):
            (l.text as NSString).substring(to: l.line.prefix).replacingOccurrences(of: "\(n)", with: "\(n + 1)")
        case .check: (l.text as NSString).substring(to: l.line.prefix).replacingOccurrences(of: #"\[[xX]\]"#, with: "[ ]", options: .regularExpression)
        default: (l.text as NSString).substring(to: l.line.prefix)
        }
        if l.line.kind == .check(true), selection.length == 0, selection.location == l.range.location + l.line.prefix {
            let above = mark + lineEnding(s, at: selection.location)
            return TextEdit(NSRange(location: l.range.location, length: 0), above, selection: NSRange(location: selection.location + above.utf16.count, length: 0))
        }
        let new = lineEnding(s, at: selection.location) + mark
        return TextEdit(selection, new, selection: NSRange(location: selection.location + new.utf16.count, length: 0))
    }

    /// Makes the selected lines a kind of block, or back into body text when they all are already.
    public static func toggle(_ block: Block, _ text: String, _ selection: NSRange) -> TextEdit? {
        let s = text as NSString, all = lines(s, in: selection)
        // Blank lines between paragraphs stay blank, unless that's all there is.
        let filled = all.filter { $0.range.length > 0 }, targets = filled.isEmpty ? all : filled
        func matches(_ l: MarkdownLine) -> Bool {
            switch (block, l.kind) {
            case (.body, .body), (.title, .heading(1)), (.heading, .heading(2)), (.subheading, .heading(3)), (.bullet, .bullet),
                 (.number, .number), (.check, .check), (.quote, .quote): true
            default: false
            }
        }
        let back = block == .body || targets.allSatisfy { matches($0.line) }
        var n: [Int: Int] = [:]
        return rewrite(s, all, selection) { l in
            guard targets.contains(where: { $0.range == l.range }) else { return nil }
            switch l.line.kind { case .fence, .rule, .table: return nil; default: break }
            let keep = l.line.isList ? l.line.indent : 0
            // Each level counts for itself, and starts again under another item.
            n = n.filter { $0.key <= keep }
            n[keep, default: 0] += 1
            let mark = switch block {
            case .body: ""
            case .title: "# "
            case .heading: "## "
            case .subheading: "### "
            case .bullet: "- "
            case .number: "\(n[keep] ?? 1). "
            case .check: "- [ ] "
            case .quote: "> "
            }
            if back { return (l.line.prefix, "") }
            let isList = [.bullet, .number, .check].contains(block)
            return (l.line.prefix, isList ? String(repeating: " ", count: keep) + mark : mark)
        }
    }

    /// Ticks or unticks the item on the line at a place.
    public static func toggleCheck(_ text: String, at location: Int) -> TextEdit? {
        let l = line(text as NSString, at: location)
        guard case .check(let done) = l.line.kind, let box = l.text.range(of: "[") else { return nil }
        let offset = l.text[..<box.upperBound].utf16.count
        return TextEdit(NSRange(location: l.range.location + offset, length: 1), done ? " " : "x")
    }

    /// Bold, italic and the rest, as a switch on words: on when any of the selection isn't yet, otherwise off. With only a
    /// cursor it's the word it's in, or all of the styled words it's in, and the cursor stays where it was with nothing
    /// selected. Where styled words end it goes past their mark, so what's typed next is plain.
    public static func wrap(_ mark: String, _ text: String, _ selection: NSRange) -> TextEdit? {
        let s = text as NSString
        let kind: MarkdownInline.Kind = switch mark { case "**": .strong; case "*": .emphasis; case "~~": .strike; default: .code }
        guard !isInCode(text, at: selection.location) else { return nil }
        guard selection.length > 0 else { return wrapAtCursor(s, selection.location, mark, kind) }

        /// Some words of one line: where they are in it, whether they're styled, and what's in the way of saying so.
        struct Part { var line: (range: NSRange, line: MarkdownLine, text: String); var words: NSRange; var spans: [MarkdownInline.Span]; var isOn: Bool; var styled: StyledLine?; var touched: [Int] = [] }
        let style = StyledLine.Style(kind)
        var parts: [Part] = [], code = false
        for l in lines(s, in: selection) {
            if l.line.kind == .fence { code.toggle(); continue }
            guard !code, l.line.kind != .rule else { continue }
            let from = max(selection.location - l.range.location, l.line.prefix), to = min(NSMaxRange(selection) - l.range.location, l.range.length)
            guard from < to else { continue }
            let spans = spans(l), ns = l.text as NSString
            // In a table, each cell on its own.
            for r in l.line.kind == .table ? cells(ns, from, to) : [NSRange(location: from, length: to - from)] {
                let r = trimmed(ns, r)
                guard r.length > 0 else { continue }
                if let style {
                    let styled = StyledLine(ns, from: l.line.prefix, spans: spans), touched = styled.touched(by: r).filter { !styled.pieces[$0].isSpace }
                    guard !touched.isEmpty else { continue }
                    parts.append(Part(line: l, words: r, spans: spans, isOn: touched.allSatisfy { styled.pieces[$0].style.contains(style) }, styled: styled, touched: touched))
                    continue
                }
                var marks = IndexSet(), on = IndexSet()
                for x in spans {
                    marks.insert(integersIn: x.outer.location..<x.inner.location)
                    marks.insert(integersIn: NSMaxRange(x.inner)..<NSMaxRange(x.outer))
                    if x.kind == kind { on.insert(integersIn: x.inner.location..<NSMaxRange(x.inner)) }
                }
                let words = (r.location..<NSMaxRange(r)).filter { !marks.contains($0) && !isSpace(ns.character(at: $0)) }
                parts.append(Part(line: l, words: r, spans: spans, isOn: !words.isEmpty && words.allSatisfy(on.contains)))
            }
        }
        guard !parts.isEmpty else { return nil }
        let isOff = parts.allSatisfy(\.isOn)
        var edits: [TextEdit] = [], start: Int?, end = 0, moved = 0
        for p in parts where isOff || !p.isOn {
            let ns = p.line.text as NSString, at = p.line.range.location
            var r = p.words, mine: [TextEdit] = []
            func put(_ i: Int, _ length: Int = 0, _ new: String = "") { mine.append(TextEdit(NSRange(location: i, length: length), new)) }
            if isOff {
                for x in p.spans where x.kind == kind && NSIntersectionRange(x.outer, r).length > 0 {
                    let open = x.inner.location - x.outer.location, close = NSMaxRange(x.outer) - NSMaxRange(x.inner)
                    let left = trimmed(ns, NSRange(location: x.inner.location, length: max(0, r.location - x.inner.location)))
                    let right = trimmed(ns, NSRange(location: min(NSMaxRange(r), NSMaxRange(x.inner)), length: max(0, NSMaxRange(x.inner) - NSMaxRange(r))))
                    // Words of it that aren't selected keep the style.
                    if left.length > 0 { put(NSMaxRange(left), 0, ns.substring(with: NSRange(location: NSMaxRange(x.inner), length: close))) } else { put(x.outer.location, open) }
                    if right.length > 0 { put(right.location, 0, ns.substring(with: NSRange(location: x.outer.location, length: open))) } else { put(NSMaxRange(x.inner), close) }
                }
            } else {
                r = whole(r, p.spans)
                put(r.location, 0, mark)
                if kind != .code {
                    for x in p.spans where x.kind == kind && NSIntersectionRange(x.outer, r).length == x.outer.length {
                        put(x.outer.location, x.inner.location - x.outer.location)
                        put(NSMaxRange(x.inner), NSMaxRange(x.outer) - NSMaxRange(x.inner))
                    }
                }
                put(NSMaxRange(r), 0, mark)
            }
            mine = mine.enumerated().sorted { ($0.element.range.location, $0.offset) < ($1.element.range.location, $1.offset) }.map(\.element)
            var words = p.words
            if let style, let styled = p.styled {
                guard let right = styled.setting(style, !isOff, on: p.touched, first: mine, read: { spans(p.line, $0) }) else { continue }
                // Written another way, what stays selected is the words themselves.
                if right != mine { words = NSUnionRange(styled.pieces[p.touched[0]].range, styled.pieces[p.touched[p.touched.count - 1]].range) }
                mine = right
            }
            // The words stay selected, without the marks around them.
            func place(_ i: Int, isEnd: Bool) -> Int {
                var by = 0
                for e in mine {
                    if e.range.length > 0 { by -= max(0, min(i, NSMaxRange(e.range)) - e.range.location) } else if e.range.location < i || e.range.location == i && !isEnd { by += e.text.utf16.count }
                }
                return at + i + by + moved
            }
            if start == nil { start = place(words.location, isEnd: false) }
            end = place(NSMaxRange(words), isEnd: true)
            moved += mine.reduce(0) { $0 + $1.text.utf16.count - $1.range.length }
            edits += mine.map { TextEdit(NSRange(location: at + $0.range.location, length: $0.range.length), $0.text) }
        }
        return joined(edits, in: s, selection: start.map { NSRange(location: $0, length: max(0, end - $0)) })
    }

    private static func wrapAtCursor(_ s: NSString, _ caret: Int, _ mark: String, _ kind: MarkdownInline.Kind) -> TextEdit? {
        let l = line(s, at: caret), at = l.range.location, ns = l.text as NSString, m = mark.utf16.count
        guard l.line.kind != .rule else { return nil }
        let c = min(max(caret - at, l.line.prefix), ns.length), spans = spans(l)
        func edit(_ r: NSRange, _ new: String, _ caret: Int) -> TextEdit { TextEdit(NSRange(location: at + r.location, length: r.length), new, selection: NSRange(location: at + caret, length: 0)) }
        /// The edit if it does what's asked to some words, or else another that does.
        func checked(_ e: TextEdit, _ words: NSRange, _ isOn: Bool) -> TextEdit? {
            guard let style = StyledLine.Style(kind) else { return e }
            let styled = StyledLine(ns, from: l.line.prefix, spans: spans)
            var touched = styled.touched(by: words)
            // In a link's address, it's the link.
            if touched.isEmpty { touched = styled.touched(by: NSRange(location: e.range.location - at, length: e.range.length)) }
            touched.removeAll { styled.pieces[$0].isSpace }
            guard !touched.isEmpty else { return e }
            let first = [TextEdit(NSRange(location: e.range.location - at, length: e.range.length), e.text)]
            guard let right = styled.setting(style, isOn, on: touched, first: first, read: { self.spans(l, $0) }) else { return nil }
            if right == first { return e }
            // The cursor keeps its place among the words.
            var caret = c
            for x in right { if x.range.length > 0 { caret -= max(0, min(c, NSMaxRange(x.range)) - x.range.location) } else if x.range.location < c || x.range.location == c && c < NSMaxRange(words) { caret += x.text.utf16.count } }
            return joined(right.map { TextEdit(NSRange(location: at + $0.range.location, length: $0.range.length), $0.text) }, in: s, selection: NSRange(location: at + caret, length: 0))
        }
        if let x = spans.last(where: { $0.kind == kind && $0.outer.location <= c && c <= NSMaxRange($0.outer) }) {
            let words = ns.substring(with: x.inner), last = NSMaxRange(x.inner)
            // Only other marks between here and the end, such as bold's inside italic's.
            if c >= x.inner.location, c <= last, ns.substring(with: NSRange(location: c, length: last - c)).allSatisfy({ "*_~`".contains($0) }) { return edit(NSRange(location: c, length: 0), "", NSMaxRange(x.outer)) }
            if c == NSMaxRange(x.outer) { return edit(NSRange(location: c, length: 0), "", last) }
            return checked(edit(x.outer, words, x.outer.location + min(max(0, c - x.inner.location), x.inner.length)), x.inner, false)
        }
        // Between marks with nothing in them yet, which would take it off again.
        let sign = (mark as NSString).character(at: 0)
        var before = 0, after = 0
        while c - before - 1 >= l.line.prefix, ns.character(at: c - before - 1) == sign { before += 1 }
        while c + after < ns.length, ns.character(at: c + after) == sign { after += 1 }
        let around = min(before, after), has = mark == "*" ? around == 1 || around == 3 : around >= m
        if around > 0, has { return edit(NSRange(location: c - m, length: 2 * m), "", c - m) }
        // Whole characters, or a mark could land inside an accented letter or an emoji.
        func word(_ i: Int) -> NSRange? {
            let r = ns.rangeOfComposedCharacterSequence(at: i)
            return ns.substring(with: r).first.map { $0.isLetter || $0.isNumber } == true ? r : nil
        }
        var a = c, b = c
        while a > l.line.prefix, let r = word(a - 1), r.location >= l.line.prefix { a = r.location }
        while b < ns.length, let r = word(b) { b = NSMaxRange(r) }
        guard b > a else { return edit(NSRange(location: c, length: 0), mark + mark, c + m) }
        let r = whole(NSRange(location: a, length: b - a), spans)
        return checked(edit(r, mark + ns.substring(with: r) + mark, c + m), NSRange(location: a, length: b - a), true)
    }

    private static func isSpace(_ c: unichar) -> Bool { c == 32 || c == 9 || c == 0xA0 }

    /// Without the spaces at its ends, which would stop Markdown seeing the marks.
    private static func trimmed(_ s: NSString, _ r: NSRange) -> NSRange {
        var r = r
        while r.length > 0, isSpace(s.character(at: r.location)) { r.location += 1; r.length -= 1 }
        while r.length > 0, isSpace(s.character(at: NSMaxRange(r) - 1)) { r.length -= 1 }
        return r
    }

    /// Some words, and all of whatever they're only partly in: marks can't cross each other, or go inside code or an address.
    private static func whole(_ r: NSRange, _ spans: [MarkdownInline.Span]) -> NSRange {
        var r = r, was = NSRange()
        while was != r {
            was = r
            for x in spans where NSIntersectionRange(x.outer, r).length > 0 && NSIntersectionRange(x.outer, r) != x.outer {
                let isSolid = switch x.kind { case .code, .address, .image, .escape: true; default: false }
                if isSolid || NSIntersectionRange(x.inner, r) != r { r = NSUnionRange(r, x.outer) }
            }
        }
        return r
    }

    private static func cells(_ s: NSString, _ from: Int, _ to: Int) -> [NSRange] {
        var out: [NSRange] = [], start = from, i = from
        while i < to {
            if s.character(at: i) == 92 { i += 2; continue }
            if s.character(at: i) == 124 { out.append(NSRange(location: start, length: i - start)); start = i + 1 }
            i += 1
        }
        if start < to { out.append(NSRange(location: start, length: to - start)) }
        return out
    }

    /// What a copy takes for a selection. Several lines from the first one's words are taken with its mark, such as a box, since
    /// the cursor can't go before it.
    public static func copied(_ text: String, _ selection: NSRange) -> NSRange {
        let s = text as NSString, l = line(s, at: selection.location)
        guard NSMaxRange(selection) > NSMaxRange(l.range), l.line.prefix > 0, selection.location == l.range.location + l.line.prefix, !isInCode(text, at: selection.location) else { return selection }
        return NSRange(location: l.range.location, length: NSMaxRange(selection) - l.range.location)
    }

    /// Part of a note as HTML, for other apps. Words from the middle of something bold are bold.
    public static func formatted(_ text: String, _ range: NSRange) -> String {
        let s = text as NSString, words = s.substring(with: range)
        if isInCode(text, at: range.location) { return RichText([.init(.code(language: ""), [.init(words)])]).html() }
        func cut(_ at: Int) -> [MarkdownInline.Span] {
            let l = line(s, at: at), at = at - l.range.location
            return MarkdownInline.spans(l.text, from: l.line.prefix).filter { x in
                switch x.kind { case .escape, .address, .image: false; default: x.inner.location <= at && at <= NSMaxRange(x.inner) }
            }
        }
        func mark(_ x: MarkdownInline.Span, _ at: Int, open: Bool) -> String {
            let l = line(s, at: at).text as NSString, from = open ? x.outer.location : NSMaxRange(x.inner)
            return l.substring(with: NSRange(location: from, length: (open ? x.inner.location : NSMaxRange(x.outer)) - from))
        }
        // Only what starts before the selection, or ends after it.
        let open = cut(range.location).filter { NSMaxRange($0.inner) + line(s, at: range.location).range.location > range.location }.sorted { $0.outer.location < $1.outer.location }
        let close = cut(NSMaxRange(range)).filter { $0.inner.location + line(s, at: NSMaxRange(range)).range.location < NSMaxRange(range) }.sorted { $0.outer.location > $1.outer.location }
        // Marks go against the words, with any spaces outside, or they'd only be stars.
        let lead = range.location > line(s, at: range.location).range.location ? String(words.prefix { $0 == " " }) : "", rest = words.dropFirst(lead.count)
        let tail = close.isEmpty ? 0 : rest.reversed().prefix { $0 == " " }.count
        guard !rest.isEmpty else { return RichText(markdown: words).html() }
        var rich = RichText(markdown: open.map { mark($0, range.location, open: true) }.joined() + rest.dropLast(tail)
            + close.map { mark($0, NSMaxRange(range), open: false) }.joined() + rest.suffix(tail))
        if !lead.isEmpty, !rich.blocks.isEmpty { rich.blocks[0].runs.insert(.init(lead), at: 0) }
        return rich.html()
    }

    /// Puts a link round the selection; without an address, the cursor goes where it's typed.
    public static func link(_ text: String, _ selection: NSRange, to url: String = "") -> TextEdit {
        let url = MarkdownInline.destination(url)
        let title = (text as NSString).substring(with: selection), new = "[\(title)](\(url))"
        let caret = selection.location + (title.isEmpty ? 1 : url.isEmpty ? title.utf16.count + 3 : new.utf16.count)
        return TextEdit(selection, new, selection: NSRange(location: caret, length: 0))
    }

    /// Replaces the start of some lines as one edit, moving the selection with the words it's on.
    static func rewrite(_ s: NSString, _ all: [(range: NSRange, line: MarkdownLine, text: String)], _ selection: NSRange,
                                _ change: ((range: NSRange, line: MarkdownLine, text: String)) -> (drop: Int, add: String)?) -> TextEdit? {
        guard let first = all.first, let last = all.last else { return nil }
        let whole = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        var out = "", at = whole.location, start = selection.location, end = NSMaxRange(selection), changed = false
        for l in all {
            out += s.substring(with: NSRange(location: at, length: l.range.location - at))
            at = l.range.location
            guard let c = change(l) else { continue }
            let old = (l.text as NSString).substring(to: c.drop)
            if old != c.add { changed = true }
            func moved(_ p: Int, _ original: Int) -> Int {
                original < l.range.location ? p : p + c.add.utf16.count - min(c.drop, original - l.range.location)
            }
            (start, end) = (moved(start, selection.location), moved(end, NSMaxRange(selection)))
            out += c.add
            at += c.drop
        }
        out += s.substring(with: NSRange(location: at, length: NSMaxRange(whole) - at))
        return changed ? TextEdit(whole, out, selection: NSRange(location: start, length: max(0, end - start))) : nil
    }
}
