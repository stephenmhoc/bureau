import Foundation

/// Formatted text on its way between a note's Markdown and other apps: what a paste of HTML or RTF comes to, and what a copy
/// gives them. Only what a note can hold is in it.
public struct RichText: Hashable, Sendable {
    public struct Style: Hashable, Sendable {
        public var bold = false, italic = false, strike = false, code = false
        public var link: String?
        public init(bold: Bool = false, italic: Bool = false, strike: Bool = false, code: Bool = false, link: String? = nil) {
            (self.bold, self.italic, self.strike, self.code, self.link) = (bold, italic, strike, code, link)
        }
    }

    /// Words in one style. A line break within a paragraph is `lineBreak`.
    public struct Run: Hashable, Sendable {
        public var text: String
        public var style: Style
        public init(_ text: String, _ style: Style = Style()) { (self.text, self.style) = (text, style) }
    }

    public enum Mark: Hashable, Sendable { case bullet, number(Int), check(Bool) }
    public enum Kind: Hashable, Sendable {
        case text, heading(Int), item(Mark, level: Int)
        /// Another paragraph of the item before.
        case more(level: Int)
        case code(language: String), rule, table([[[Run]]])
    }

    public struct Block: Hashable, Sendable {
        public var kind: Kind
        /// Empty for a blank line.
        public var runs: [Run]
        public var quote = 0
        /// Whether there's space between it and text before it, rather than being its next line.
        public var isApart = false
        public init(_ kind: Kind, _ runs: [Run] = [], quote: Int = 0, isApart: Bool = false) { (self.kind, self.runs, self.quote, self.isApart) = (kind, runs, quote, isApart) }
        var isBlank: Bool { kind == .text && runs.allSatisfy { $0.text.allSatisfy(\.isWhitespace) } }
    }

    static let lineBreak: Character = "\u{2028}"
    public var blocks: [Block]
    public init(_ blocks: [Block]) { self.blocks = blocks }

    /// Whether it's only words, which are better as the plain text that came with them.
    public var isPlain: Bool { blocks.allSatisfy { $0.kind == .text && $0.quote == 0 && $0.runs.allSatisfy { $0.style == Style() } } }

    /// Links that may be kept: the ones that open a page, a message or a call, or show something here. Never a file or an app's own.
    public static func safe(_ link: String?) -> String? {
        if let id = link.flatMap(RecordLink.id) { return RecordLink.url(id) }
        guard let link = link?.trimmingCharacters(in: .whitespacesAndNewlines), !link.isEmpty, link.utf8.count < 3000, !link.unicodeScalars.contains(where: { $0.value < 32 }),
              let colon = link.firstIndex(of: ":"), ["http", "https", "mailto", "tel"].contains(link[..<colon].lowercased()), URL(string: link)?.scheme != nil else { return nil }
        return link
    }

    // MARK: To Markdown

    public func markdown() -> String {
        var out: [String] = [], last: Block?, steps: [Int] = []
        for b in blocks {
            if b.isBlank {
                if out.last?.isEmpty == false { out.append("") }
                last = b
                continue
            }
            var level = 0, isItem = false
            switch b.kind {
            case .item(_, let l): (level, isItem) = (min(max(l, 0), steps.count), true)
            case .more(let l): level = min(max(l, 0) + 1, steps.count)
            default: break
            }
            if let last, !last.isBlank, !(isItem && last.isListed), last.kind != .text || b.kind != .text || b.isApart || last.quote != b.quote {
                out.append(String(repeating: ">", count: min(last.quote, b.quote)))
            }
            let indent = String(repeating: " ", count: steps.prefix(level).reduce(0, +)), quote = String(repeating: "> ", count: b.quote)
            func add(_ lines: [String], first: String = "", rest: String = "") {
                for (i, l) in lines.enumerated() { out.append(l.isEmpty && i > 0 ? quote.trimmingCharacters(in: .whitespaces) : quote + indent + (i == 0 ? first : rest) + l) }
            }
            switch b.kind {
            case .text, .more: add(Self.lines(b.runs))
            case .heading(let n): add([String(repeating: "#", count: min(max(n, 1), 6)) + " " + Self.line(b.runs.map { Run($0.text, Style(italic: $0.style.italic, strike: $0.style.strike, code: $0.style.code, link: $0.style.link)) })])
            case .item(let mark, _):
                let sign = switch mark { case .bullet: "- "; case .number(let n): "\(n). "; case .check(let done): done ? "- [x] " : "- [ ] " }
                let step = if case .number = mark { sign.count } else { 2 }
                steps = Array(steps.prefix(level)) + [step]
                add(Self.lines(b.runs), first: sign, rest: String(repeating: " ", count: step))
            case .code(let language):
                let text = b.runs.map(\.text).joined(), longest = text.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
                // The fence has to be longer than any in the code itself.
                let fence = String(repeating: "`", count: max(3, longest + 1))
                add([fence + language] + text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init) + [fence])
            case .rule: add(["---"])
            case .table(let rows):
                let columns = rows.map(\.count).max() ?? 0
                func row(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
                var lines = rows.map { cells in row((0..<columns).map { $0 < cells.count ? Self.cell(cells[$0]) : "" }) }
                lines.insert(row(Array(repeating: "---", count: columns)), at: min(1, lines.count))
                add(lines)
            }
            if !isItem, case .more = b.kind {} else if !isItem { steps = [] }
            last = b
        }
        while out.last?.isEmpty == true { out.removeLast() }
        while out.first?.isEmpty == true { out.removeFirst() }
        return out.joined(separator: "\n")
    }

    /// All of it as words for the middle of a line, such as a table's cell.
    public func oneLine() -> String {
        Self.cell(blocks.flatMap { b -> [Run] in
            if case .table(let rows) = b.kind { return rows.flatMap { $0.flatMap { $0 + [Run(" ")] } } }
            return b.runs + [Run(" ")]
        })
    }

    /// The rows and columns it is, if a table of more than one cell is all it is, as `MarkdownTable` puts words in cells.
    public var tableCells: [[String]]? {
        let some = blocks.filter { !$0.isBlank }
        guard some.count == 1, case .table(let rows) = some[0].kind, rows.count > 1 || rows.first?.count ?? 0 > 1 else { return nil }
        return rows.map { $0.map { Self.lines($0).joined(separator: "\n") } }
    }

    /// The words for a cell being written in, a line for each paragraph or item. What only a line of a note can be, such as a
    /// heading, is its words.
    public func cellWords() -> String {
        blocks.filter { !$0.isBlank }.flatMap { b -> [String] in
            switch b.kind {
            case .table(let rows): return rows.map { $0.map { Self.line($0) }.joined(separator: " ") }
            case .code: return b.runs.map(\.text).joined().split(whereSeparator: \.isNewline).map { Self.inline([Run(String($0), Style(code: true))]) }
            case .rule: return []
            case .item(let mark, _):
                let sign = switch mark { case .bullet: "• "; case .number(let n): "\(n). "; case .check(let done): done ? "☑ " : "☐ " }
                return [sign + Self.lines(b.runs).joined(separator: "\n")]
            default: return [Self.lines(b.runs).joined(separator: "\n")]
            }
        }.joined(separator: "\n")
    }

    private static func cell(_ runs: [Run]) -> String { escaping("|", in: line(runs)) }

    private static func escaping(_ marks: String, in words: String) -> String {
        var out = "", isEscaped = false
        for c in words {
            if marks.contains(c), !isEscaped { out.append("\\") }
            out.append(c)
            isEscaped = c == "\\" && !isEscaped
        }
        return out
    }

    private static func line(_ runs: [Run]) -> String {
        inline(runs.map { Run(String($0.text.map { $0.isNewline ? " " : $0 }), $0.style) }).trimmingCharacters(in: .whitespaces)
    }

    /// Marks don't reach over a line break in a note, so each line has its own.
    private static func lines(_ runs: [Run]) -> [String] {
        var all: [[Run]] = [[]]
        for r in runs {
            for (i, part) in r.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                if i > 0 { all.append([]) }
                if !part.isEmpty { all[all.count - 1].append(Run(String(part), r.style)) }
            }
        }
        var out = all.map { inline($0).trimmingCharacters(in: .whitespaces) }
        while out.count > 1, out.last?.isEmpty == true { out.removeLast() }
        while out.count > 1, out.first?.isEmpty == true { out.removeFirst() }
        return out
    }

    private static let wraps: [(WritableKeyPath<Style, Bool> & Sendable, String)] = [(\.bold, "**"), (\.italic, "*"), (\.strike, "~~")]

    private static func inline(_ runs: [Run]) -> String {
        var joined: [Run] = []
        for r in runs where !r.text.isEmpty {
            if joined.last?.style == r.style { joined[joined.count - 1].text += r.text } else { joined.append(r) }
        }
        return linked(joined[...])
    }

    /// Splits runs where a part of their style changes, and puts each stretch together.
    private static func grouped<V: Equatable>(_ runs: ArraySlice<Run>, by value: (Style) -> V, _ body: (V, ArraySlice<Run>, _ before: Character?, _ after: Character?) -> String) -> String {
        var out = "", i = runs.startIndex
        while i < runs.endIndex {
            let v = value(runs[i].style)
            var j = i + 1
            while j < runs.endIndex, value(runs[j].style) == v { j += 1 }
            out += body(v, runs[i..<j], out.last, j < runs.endIndex ? runs[j].text.first : nil)
            i = j
        }
        return out
    }

    private static func linked(_ runs: ArraySlice<Run>) -> String {
        grouped(runs, by: \.link) { link, part, _, _ in
            guard let link else { return styled(part, 0) }
            let words = part.map(\.text).joined(), bare = words.trimmingCharacters(in: .whitespaces)
            guard !bare.isEmpty else { return words }
            // An address that's its own words needs nothing round it.
            if bare == link, MarkdownInline.spans(link).map(\.outer) == [NSRange(location: 0, length: link.utf16.count)] { return words }
            return around(styled(part, 0), "[", "](" + MarkdownInline.destination(link) + ")")
        }
    }

    private static func styled(_ runs: ArraySlice<Run>, _ depth: Int) -> String {
        guard depth < wraps.count else {
            return grouped(runs, by: \.code) { isCode, part, _, _ in
                let words = part.map(\.text).joined()
                if isCode { return codeSpan(words) }
                // Brackets of its own, as a footnote's `[1]` has, would end a link's words early.
                let literal = MarkdownInline.literal(words)
                return part.first?.style.link == nil ? literal : escaping("[]", in: literal)
            }
        }
        let (key, mark) = wraps[depth]
        return grouped(runs, by: { $0[keyPath: key] }) { isOn, part, before, after in
            let words = styled(part, depth + 1)
            func joins(_ c: Character?) -> Bool { c.map { $0.isLetter || $0.isNumber || $0 == "*" || $0 == "_" } ?? false }
            // Part of a word can be bold, but italic there would only show its stars.
            let isInWord = joins(before) && words.first?.isWhitespace == false || joins(after) && words.last?.isWhitespace == false
            guard isOn, mark == "**" ? before != "*" || words.first?.isWhitespace == true : mark == "*" ? !isInWord : true else { return words }
            return around(words, mark, mark)
        }
    }

    /// Marks go against the words, with any spaces outside.
    private static func around(_ words: String, _ open: String, _ close: String) -> String {
        let lead = words.prefix { $0.isWhitespace }, rest = words.dropFirst(lead.count)
        guard !rest.isEmpty else { return words }
        let tail = rest.reversed().prefix { $0.isWhitespace }.count
        return lead + open + rest.dropLast(tail) + close + rest.suffix(tail)
    }

    private static func codeSpan(_ words: String) -> String {
        let longest = words.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0, fence = String(repeating: "`", count: longest + 1)
        let pad = words.hasPrefix("`") || words.hasSuffix("`") ? " " : ""
        return around(words, fence + pad, pad + fence)
    }

    /// The edit that puts it in a note in place of a selection. A few words go in the line; what can't, such as a heading or a
    /// table, gets lines of its own.
    public func insertion(into text: String, at selection: NSRange) -> TextEdit {
        let s = text as NSString, first = MarkdownEditing.line(s, at: selection.location), last = MarkdownEditing.line(s, at: NSMaxRange(selection)), ending = MarkdownEditing.lineEnding(s, at: selection.location)
        func edit(_ r: NSRange, _ new: String, _ after: String = "") -> TextEdit {
            let new = ending == "\n" ? new : new.replacingOccurrences(of: "\n", with: ending)
            return TextEdit(r, new + after, selection: NSRange(location: r.location + new.utf16.count, length: 0))
        }
        if first.line.kind == .table, first.range.location < selection.location { return edit(selection, oneLine()) }
        let some = blocks.filter { !$0.isBlank }, new = markdown()
        func isWords(_ b: Block?) -> Bool { b.map { $0.kind == .text && $0.quote == 0 } ?? true }
        func isItem(_ b: Block?) -> Bool { b?.isListed ?? false }
        let before = s.substring(with: NSRange(location: first.range.location, length: selection.location - first.range.location))
        let after = s.substring(with: NSRange(location: NSMaxRange(selection), length: max(0, NSMaxRange(last.range) - NSMaxRange(selection)))).trimmingCharacters(in: .whitespaces)
        let tail = after.isEmpty || isWords(some.last) ? "" : isItem(some.last) ? ending : ending + ending
        if isWords(some.first) { return edit(selection, new, tail) }
        if before.allSatisfy(\.isWhitespace) { return edit(selection, new, tail) }
        // Items pasted on an empty one take its place, at its level.
        if isItem(some.first), first.line.isList, before.utf16.count == first.line.prefix, after.isEmpty {
            let lead = String(before.prefix { $0 == " " || $0 == "\t" })
            return edit(NSRange(location: first.range.location, length: NSMaxRange(selection) - first.range.location), new.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : lead + $0 }.joined(separator: "\n"))
        }
        return edit(selection, (isItem(some.first) && first.line.isList ? "\n" : "\n\n") + new, tail)
    }

    // MARK: From Markdown

    /// A note's own text, as the page shows it: every line its own.
    public init(markdown: String) {
        blocks = []
        var code: (fence: MarkdownFence, language: String, lines: [String], quote: Int)?, table: [[[Run]]] = [], levels: [Int] = []
        func endTable(_ blocks: inout [Block]) {
            if !table.isEmpty { blocks.append(Block(.table(table))) }
            table = []
        }
        for whole in markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var text = String(whole), line = MarkdownLine(text), quote = 0
            if let open = code {
                if MarkdownFence(text)?.ends(open.fence) == true {
                    blocks.append(Block(.code(language: open.language), [Run(open.lines.joined(separator: "\n"))], quote: open.quote))
                    code = nil
                } else { code?.lines.append(text) }
                continue
            }
            while line.kind == .quote, quote < 20 {
                quote += 1
                text = (text as NSString).substring(from: line.prefix)
                line = MarkdownLine(text)
            }
            if line.kind != .table { endTable(&blocks) }
            let runs = Self.runs(text, from: line.prefix)
            switch line.kind {
            case .fence:
                code = MarkdownFence(text).map { ($0, text.drop { $0 == " " || $0 == "\t" || $0 == "`" || $0 == "~" }.trimmingCharacters(in: .whitespaces), [], quote) }
            case .rule: blocks.append(Block(.rule, quote: quote))
            case .heading(let n): blocks.append(Block(.heading(n), runs, quote: quote))
            case .table:
                if text.contains("-"), text.allSatisfy({ "|-:".contains($0) || $0.isWhitespace }) { continue }
                table.append(Self.cells(text))
            case .bullet, .number, .check:
                let width = text.utf16.prefix(line.indent).reduce(0) { $0 + ($1 == 9 ? 4 : 1) }
                while let last = levels.last, last - width >= 2 { levels.removeLast() }
                if let last = levels.last, width - last < 2 { levels.removeLast() }
                levels.append(width)
                let mark: Mark = switch line.kind { case .number(let n): .number(n); case .check(let done): .check(done); default: .bullet }
                blocks.append(Block(.item(mark, level: levels.count - 1), runs, quote: quote))
                continue
            case .body, .quote:
                if line.indent >= 2, !levels.isEmpty, !text.allSatisfy(\.isWhitespace) { blocks.append(Block(.more(level: levels.count - 1), runs, quote: quote)); continue }
                blocks.append(Block(.text, runs, quote: quote))
                if text.allSatisfy(\.isWhitespace) { continue }
            }
            levels = []
        }
        if let code { blocks.append(Block(.code(language: code.language), [Run(code.lines.joined(separator: "\n"))], quote: code.quote)) }
        endTable(&blocks)
    }

    private static func cells(_ row: String) -> [[Run]] {
        var cells = [""], isEscaped = false
        for c in row.trimmingCharacters(in: .whitespaces).dropFirst() {
            if c == "|", !isEscaped { cells.append("") } else { cells[cells.count - 1].append(c) }
            isEscaped = c == "\\" && !isEscaped
        }
        if cells.count > 1, cells.last?.allSatisfy(\.isWhitespace) == true { cells.removeLast() }
        return cells.map { runs($0.trimmingCharacters(in: .whitespaces), from: 0) }
    }

    /// One line's words, without its marks. Images and links within Bureau have only their words, which are all that means
    /// something elsewhere.
    private static func runs(_ line: String, from: Int) -> [Run] {
        let s = line as NSString, spans = MarkdownInline.spans(line, from: from)
        guard from < s.length else { return [] }
        var hidden = IndexSet(), styles: [(NSRange, (inout Style) -> Void)] = [], edges: Set<Int> = [from, s.length]
        for x in spans {
            hidden.insert(integersIn: x.outer.location..<x.inner.location)
            hidden.insert(integersIn: NSMaxRange(x.inner)..<NSMaxRange(x.outer))
            edges.formUnion([x.outer.location, x.inner.location, NSMaxRange(x.inner), NSMaxRange(x.outer)])
            switch x.kind {
            case .strong: styles.append((x.inner, { $0.bold = true }))
            case .emphasis: styles.append((x.inner, { $0.italic = true }))
            case .strike: styles.append((x.inner, { $0.strike = true }))
            case .code: styles.append((x.inner, { $0.code = true }))
            case .link(let url), .address(let url), .image(let url):
                if let url = safe(url) { styles.append((x.inner, { $0.link = url })) }
            case .escape: break
            }
        }
        let sorted = edges.sorted()
        var out: [Run] = []
        for (a, b) in zip(sorted, sorted.dropFirst()) where a >= from && b > a && !hidden.contains(a) {
            var style = Style()
            for (r, set) in styles where NSLocationInRange(a, r) { set(&style) }
            out.append(Run(s.substring(with: NSRange(location: a, length: b - a)), style))
        }
        return out
    }

    // MARK: To HTML

    /// Says a page is a note's own, whose Markdown is beside it and has everything.
    static let generator = "<meta name=\"generator\" content=\"Bureau\">"

    public func html() -> String {
        var out = "", lists: [String] = [], quote = 0, i = 0
        let some = blocks.drop { $0.isBlank }
        func closeLists(to level: Int) {
            while lists.count > level { out += "</li></\(lists.removeLast())>" }
        }
        func setQuote(_ n: Int) {
            guard n != quote else { return }
            closeLists(to: 0)
            while quote < n { out += "<blockquote>"; quote += 1 }
            while quote > n { out += "</blockquote>"; quote -= 1 }
        }
        let all = Array(some)
        if all.filter({ !$0.isBlank }).count == 1, let only = all.first, only.kind == .text, only.quote == 0 { out = Self.html(only.runs); i = all.count }
        while i < all.count {
            let b = all[i]
            i += 1
            if b.isBlank { continue }
            setQuote(b.quote)
            switch b.kind {
            case .item(let mark, let l):
                let level = min(l, lists.count), tag = if case .number = mark { "ol" } else { "ul" }
                closeLists(to: level + 1)
                if lists.count == level + 1 {
                    if lists[level] == tag { out += "</li>" } else { closeLists(to: level) }
                }
                if lists.count == level {
                    let opening = switch mark { case .number(let n): n == 1 ? "<ol>" : "<ol start=\"\(n)\">"; case .check: "<ul style=\"list-style-type:none\">"; case .bullet: "<ul>" }
                    out += opening
                    lists.append(tag)
                }
                out += "<li>"
                if case .check(let done) = mark { out += done ? "\u{2611} " : "\u{2610} " }
                out += Self.html(b.runs)
                continue
            case .more:
                out += "<br>" + Self.html(b.runs)
                continue
            default: closeLists(to: 0)
            }
            switch b.kind {
            case .heading(let n): out += "<h\(n)>\(Self.html(b.runs))</h\(n)>"
            case .code: out += "<pre><code>\(Self.escaped(Self.withoutAddresses(b.runs).map(\.text).joined()))</code></pre>"
            case .rule: out += "<hr>"
            case .table(let rows):
                out += "<table border=\"1\" cellspacing=\"0\" cellpadding=\"4\" style=\"border-collapse:collapse\">"
                for (n, row) in rows.enumerated() {
                    let tag = n == 0 ? "th" : "td"
                    out += "<tr>" + row.map { "<\(tag)>\(Self.html($0))</\(tag)>" }.joined() + "</tr>"
                }
                out += "</table>"
            default:
                // Lines one after another are one paragraph.
                out += "<p>" + Self.html(b.runs)
                while i < all.count, all[i].kind == .text, !all[i].isBlank, all[i].quote == b.quote { out += "<br>" + Self.html(all[i].runs); i += 1 }
                out += "</p>"
            }
        }
        closeLists(to: 0)
        setQuote(0)
        return "<html><head><meta charset=\"utf-8\">\(Self.generator)</head><body>\(out)</body></html>"
    }

    /// Taking one away can bring the ends of another together.
    private static func withoutAddresses(_ runs: [Run]) -> [Run] {
        var out = runs
        while case let less = RecordLink.withoutAddresses(out), less != out { out = less }
        return out
    }

    private static func html(_ runs: [Run]) -> String {
        withoutAddresses(runs).map { r in
            var s = escaped(r.text)
            if r.style.code { s = "<code>\(s)</code>" }
            if r.style.strike { s = "<s>\(s)</s>" }
            if r.style.italic { s = "<i>\(s)</i>" }
            if r.style.bold { s = "<b>\(s)</b>" }
            // Outside Bureau, a link into it is only its words.
            if let link = r.style.link, !RecordLink.hasAddress(link), !RecordLink.hasSetupLink(link) { s = "<a href=\"\(escaped(link))\">\(s)</a>" }
            return s
        }.joined()
    }

    static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

private extension RichText.Block {
    var isListed: Bool { switch kind { case .item, .more: true; default: false } }
}
