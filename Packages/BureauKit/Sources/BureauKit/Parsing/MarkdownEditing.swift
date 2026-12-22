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

    private static func line(_ s: NSString, at location: Int) -> (range: NSRange, line: MarkdownLine, text: String) {
        var start = 0, end = 0, contents = 0
        s.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: min(location, s.length), length: 0))
        let range = NSRange(location: start, length: contents - start), text = s.substring(with: range)
        return (range, MarkdownLine(text), text)
    }

    /// Every line a selection touches.
    private static func lines(_ s: NSString, in selection: NSRange) -> [(range: NSRange, line: MarkdownLine, text: String)] {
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

    /// Whether a place is inside a fenced code block, where Markdown's marks are only text.
    public static func isInCode(_ text: String, at location: Int) -> Bool {
        let before = (text as NSString).substring(to: min(location, (text as NSString).length))
        return !before.split(separator: "\n", omittingEmptySubsequences: false).dropLast().filter { line in
            let start = line.drop { $0 == " " || $0 == "\t" }
            return start.hasPrefix("```") || start.hasPrefix("~~~")
        }.count.isMultiple(of: 2)
    }

    /// Return in a list starts the next item; on an empty item it ends the list, or steps out one level.
    public static func newline(_ text: String, _ selection: NSRange) -> TextEdit? {
        let s = text as NSString, l = line(s, at: selection.location)
        guard l.line.isList || l.line.kind == .quote, selection.location >= l.range.location + l.line.prefix, !isInCode(text, at: selection.location) else { return nil }
        if l.range.length == l.line.prefix, selection.length == 0 {
            if l.line.indent > 0, l.line.isList { return indent(text, selection, by: -1) }
            return TextEdit(l.range, "", selection: NSRange(location: l.range.location, length: 0))
        }
        let mark: String = switch l.line.kind {
        case .number(let n):
            (l.text as NSString).substring(to: l.line.prefix).replacingOccurrences(of: "\(n)", with: "\(n + 1)")
        case .check: (l.text as NSString).substring(to: l.line.prefix).replacingOccurrences(of: #"\[[xX]\]"#, with: "[ ]", options: .regularExpression)
        default: (l.text as NSString).substring(to: l.line.prefix)
        }
        let new = "\n" + mark
        return TextEdit(selection, new, selection: NSRange(location: selection.location + new.utf16.count, length: 0))
    }

    /// Tab and ⇧Tab move list items in and out, two spaces a level (three under a number, as CommonMark needs).
    public static func indent(_ text: String, _ selection: NSRange, by levels: Int) -> TextEdit? {
        let s = text as NSString, all = lines(s, in: selection)
        guard all.contains(where: { $0.line.isList }) else { return nil }
        return rewrite(s, all, selection) { l in
            guard l.line.isList else { return nil }
            let step = if case .number = l.line.kind { 3 } else { 2 }
            if levels > 0 { return (0, String(repeating: " ", count: step * levels)) }
            let drop = l.text.hasPrefix("\t") ? 1 : min(step, l.line.indent)
            return drop == 0 ? nil : (drop, "")
        }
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
        var n = 0
        return rewrite(s, all, selection) { l in
            guard targets.contains(where: { $0.range == l.range }) else { return nil }
            switch l.line.kind { case .fence, .rule, .table: return nil; default: break }
            n += 1
            let keep = l.line.isList ? l.line.indent : 0
            let mark = switch block {
            case .body: ""
            case .title: "# "
            case .heading: "## "
            case .subheading: "### "
            case .bullet: "- "
            case .number: "\(n). "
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

    /// Bold, italic and the rest: puts `mark` round the selection (or the word at the cursor), or takes it off.
    public static func wrap(_ mark: String, _ text: String, _ selection: NSRange) -> TextEdit? {
        let s = text as NSString, m = mark.utf16.count
        var r = selection
        if r.length == 0 {
            let l = line(s, at: r.location).range
            // Whole characters, or a mark could land inside an accented letter or an emoji.
            func word(_ i: Int) -> NSRange? {
                let c = s.rangeOfComposedCharacterSequence(at: i)
                return s.substring(with: c).first.map { $0.isLetter || $0.isNumber } == true ? c : nil
            }
            var a = r.location, b = r.location
            while a > l.location, let c = word(a - 1) { a = c.location }
            while b < NSMaxRange(l), let c = word(b) { b = NSMaxRange(c) }
            r = NSRange(location: a, length: b - a)
        }
        // Spaces at the ends would stop Markdown seeing the marks.
        while r.length > 0, [32, 10, 9].contains(s.character(at: r.location)) { r.location += 1; r.length -= 1 }
        while r.length > 0, [32, 10, 9].contains(s.character(at: NSMaxRange(r) - 1)) { r.length -= 1 }
        guard !s.substring(with: r).contains("\n") else { return nil }
        func has(_ mark: String, at i: Int) -> Bool { i >= 0 && i + m <= s.length && s.substring(with: NSRange(location: i, length: m)) == mark }
        // `*` round `**bold**` isn't italic yet.
        func runs(before i: Int) -> Int { var n = 0; while i - n - 1 >= 0, s.character(at: i - n - 1) == mark.utf16.first { n += 1 }; return n }
        let wrapped = has(mark, at: r.location - m) && has(mark, at: NSMaxRange(r)) && (m > 1 || mark == "`" || runs(before: r.location) != 2)
        if wrapped {
            let whole = NSRange(location: r.location - m, length: r.length + 2 * m)
            return TextEdit(whole, s.substring(with: r), selection: NSRange(location: r.location - m, length: r.length))
        }
        let inner = s.substring(with: r)
        if r.length >= 2 * m, inner.hasPrefix(mark), inner.hasSuffix(mark), m > 1 || !inner.hasPrefix(mark + mark) {
            let bare = (inner as NSString).substring(with: NSRange(location: m, length: r.length - 2 * m))
            return TextEdit(r, bare, selection: NSRange(location: r.location, length: r.length - 2 * m))
        }
        let caret = selection.length == 0 ? NSRange(location: selection.location + m, length: 0) : NSRange(location: r.location + m, length: r.length)
        return TextEdit(r, mark + inner + mark, selection: caret)
    }

    /// Puts a link round the selection; without an address, the cursor goes where it's typed.
    public static func link(_ text: String, _ selection: NSRange, to url: String = "") -> TextEdit {
        let title = (text as NSString).substring(with: selection), new = "[\(title)](\(url))"
        let caret = selection.location + (title.isEmpty ? 1 : url.isEmpty ? title.utf16.count + 3 : new.utf16.count)
        return TextEdit(selection, new, selection: NSRange(location: caret, length: 0))
    }

    /// Replaces the start of some lines as one edit, moving the selection with the words it's on.
    private static func rewrite(_ s: NSString, _ all: [(range: NSRange, line: MarkdownLine, text: String)], _ selection: NSRange,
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
