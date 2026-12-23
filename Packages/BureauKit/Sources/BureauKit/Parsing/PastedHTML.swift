import Foundation

extension RichText {
    /// What a piece of HTML from another app says, as far as a note can hold it.
    ///
    /// Everything there is on a pasteboard comes this way, from Word's to a page made to do harm, so it reads anything without
    /// failing, once from start to end, and neither fetches nor runs any of it. An image is a link to where it is, if it has a
    /// description, or else left out.
    /// - Returns: nil when the plain text beside it is the better one: it's only words, or it's code from an editor, or a
    ///   note's own.
    public init?(html data: Data) {
        guard data.count < 3 << 20 else { return nil }
        let text = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) ? String(data: data, encoding: .utf16) ?? "" : String(decoding: data, as: UTF8.self)
        guard text.prefix(2000).range(of: Self.generator) == nil else { return nil }
        var reader = HTMLReader(text)
        reader.read()
        guard reader.isProse else { return nil }
        self.init(reader.blocks)
        if isPlain { return nil }
    }
}

private struct HTMLReader {
    private typealias Run = RichText.Run
    private typealias Block = RichText.Block

    /// An element that's still open, and how its words look.
    private struct Open {
        var name: String
        var style = RichText.Style()
        var isHidden = false
        /// Spaces and line breaks count, as in code.
        var isPre = false
        /// In type for code, by its CSS rather than by its tag.
        var isMono = false
        /// Word's own bullet or number.
        var isMarker = false
        var isTight = false
    }

    private struct List { var isNumbered: Bool; var next: Int }
    private struct Table {
        var rows: [[[Block]]] = []
        var isLayout = false
        /// What was going on outside it.
        var outside: [Block]
        var lists: [List]
        var heading: Int?
        var item: (RichText.Mark, Int)?
        var isInCell = false
    }

    private let html: [UInt8]
    private var i = 0
    private var open = [Open(name: "")]
    /// Elements further in than anyone nests them, whose tags are passed over.
    private var tooDeep = 0
    private(set) var blocks: [RichText.Block] = []
    private var runs: [Run] = []
    private var lists: [List] = [], tables: [Table] = []
    private var quote = 0, heading: Int?
    /// The item whose words come next.
    private var item: (mark: RichText.Mark, level: Int)?
    private var isApart = false
    private var code: (text: String, language: String)?
    private var word: (level: Int, sign: String)?, wordCounts: [Int] = []
    private var isCocoa = false
    /// A block of code on a page says it's code; one from an editor is only in its type.
    private var hasProse = false, hasCodeTag = false

    init(_ html: String) { self.html = Array(html.utf8) }

    /// Whether any of it isn't just lines from a code editor.
    var isProse: Bool { hasProse || hasCodeTag }

    mutating func read() {
        while i < html.count {
            if html[i] == 60, tag() { continue }
            let start = i
            i += 1
            while i < html.count, html[i] != 60 { i += 1 }
            words(html[start..<i])
        }
        while !tables.isEmpty { endTable() }
        if code != nil { endCode() }
        flush()
    }

    // MARK: Tags

    private static let skipped: Set<String> = ["head", "script", "style", "title", "template", "noscript", "svg", "math", "iframe", "object", "select", "textarea", "video", "audio", "canvas", "button"]
    /// Whose words aren't HTML, up to their own end.
    private static let raw: Set<String> = ["script", "style", "title", "textarea", "iframe", "noscript"]
    private static let void: Set<String> = ["br", "hr", "img", "input", "meta", "link", "col", "wbr", "area", "base", "embed", "source", "track", "param"]
    private static let block: Set<String> = [
        "p", "div", "section", "article", "header", "footer", "main", "aside", "nav", "figure", "figcaption", "address", "dl", "dt", "dd", "details", "summary", "form", "fieldset", "center",
        "ul", "ol", "li", "table", "thead", "tbody", "tfoot", "tr", "td", "th", "caption", "blockquote", "pre", "h1", "h2", "h3", "h4", "h5", "h6", "body", "html",
    ]

    private func isName(_ c: UInt8) -> Bool { c >= 97 && c <= 122 || c >= 65 && c <= 90 || c >= 48 && c <= 57 || c == 45 || c == 58 }
    private func isSpace(_ c: UInt8) -> Bool { c == 32 || c >= 9 && c <= 13 }

    /// Reads the tag here. False when it's only a `<`.
    private mutating func tag() -> Bool {
        guard i + 1 < html.count else { return false }
        if html[i + 1] == 33 || html[i + 1] == 63 {
            // A comment, or one of Word's conditions, whose words do show.
            if i + 3 < html.count, html[i + 2] == 45, html[i + 3] == 45 {
                var j = i + 4
                while j + 2 < html.count, !(html[j] == 45 && html[j + 1] == 45 && html[j + 2] == 62) { j += 1 }
                i = min(html.count, j + 3)
            } else {
                while i < html.count, html[i] != 62 { i += 1 }
                i = min(html.count, i + 1)
            }
            return true
        }
        let isEnd = html[i + 1] == 47
        var j = i + (isEnd ? 2 : 1)
        guard j < html.count, isName(html[j]), html[j] > 64 else { return false }
        let from = j
        while j < html.count, isName(html[j]) { j += 1 }
        let name = String(decoding: html[from..<min(j, from + 40)], as: UTF8.self).lowercased()
        var attributes: [String: String] = [:]
        while j < html.count, html[j] != 62 {
            guard !isSpace(html[j]), html[j] != 47 else { j += 1; continue }
            let start = j
            while j < html.count, !isSpace(html[j]), html[j] != 61, html[j] != 62, html[j] != 47 || j == start { j += 1 }
            let key = start..<j
            while j < html.count, isSpace(html[j]) { j += 1 }
            var value = 0..<0
            if j < html.count, html[j] == 61 {
                j += 1
                while j < html.count, isSpace(html[j]) { j += 1 }
                if j < html.count, html[j] == 34 || html[j] == 39 {
                    let quote = html[j], start = j + 1
                    j = start
                    while j < html.count, html[j] != quote { j += 1 }
                    value = start..<j
                    j += 1
                } else {
                    let start = j
                    while j < html.count, !isSpace(html[j]), html[j] != 62 { j += 1 }
                    value = start..<j
                }
            }
            // An image in the page itself can be megabytes, and isn't kept.
            if !isEnd, attributes.count < 40, key.count < 40, value.count < 8000 { attributes[String(decoding: html[key], as: UTF8.self).lowercased()] = Self.decoded(html[value]) }
        }
        i = min(html.count, j + 1)
        if isEnd { end(name) } else { start(name, attributes) }
        return true
    }

    private mutating func start(_ name: String, _ a: [String: String]) {
        if Self.raw.contains(name) { return skip(name) }
        if name == "meta", a["name"]?.lowercased() == "generator", a["content"]?.hasPrefix("Cocoa") == true { isCocoa = true }
        guard !(open.last?.isHidden ?? false) || !Self.void.contains(name) else { return }
        switch name {
        case "br": return code != nil ? code!.text += "\n" : add(String(RichText.lineBreak))
        case "hr": flush(); blocks.append(Block(.rule, quote: quote)); return
        case "img": return image(a)
        case "input":
            guard a["type"]?.lowercased() == "checkbox" else { return }
            let done = a["checked"] != nil
            if item != nil { item?.mark = .check(done) } else if runs.allSatisfy({ $0.text.allSatisfy(\.isWhitespace) }) { item = (.check(done), max(0, lists.count - 1)) }
            return
        default: if Self.void.contains(name) { return }
        }

        // Tags that end the one before, which HTML lets go unsaid.
        switch name {
        case "li": close("li", within: ["ul", "ol", "table"])
        case "tr": close("tr", within: ["table"])
        case "td", "th": close("td", within: ["tr", "table"]); close("th", within: ["tr", "table"])
        default: if Self.block.contains(name), open.last?.name == "p" { end("p") }
        }
        guard open.count < 250 else { tooDeep += 1; return }

        var new = open.last ?? Open(name: "")
        (new.name, new.isTight) = (name, false)
        if Self.skipped.contains(name) || a["hidden"] != nil { new.isHidden = true }
        switch name {
        case "b", "strong": new.style.bold = true
        case "i", "em", "cite", "dfn", "var": new.style.italic = true
        case "s", "strike", "del": new.style.strike = true
        case "code", "kbd", "samp", "tt": new.style.code = true; new.isMono = false; hasCodeTag = true
        case "a": if let link = RichText.safe(a["href"]) { new.style.link = link }
        case "p" where isCocoa: new.isTight = true
        default: break
        }
        css(a["style"] ?? "", &new)
        let isBlock = Self.block.contains(name)
        if isBlock, !new.isHidden {
            flush()
            switch name {
            case "p": if !new.isTight { isApart = true }
            case "h1", "h2", "h3", "h4", "h5", "h6": heading = Int(name.suffix(1))
            case "blockquote": quote = min(quote + 1, 20)
            case "ul", "ol": lists.append(List(isNumbered: name == "ol", next: a["start"].flatMap { Int($0) }.map { min(max($0, 0), 999_999) } ?? 1))
            case "li": startItem(a)
            case "pre": if code == nil { code = ("", Self.language(a["class"])) }
            case "table":
                if !tables.isEmpty { tables[tables.count - 1].isLayout = true }
                tables.append(Table(isLayout: a["role"] == "presentation", outside: blocks, lists: lists, heading: heading, item: item))
                (blocks, lists, heading, item) = ([], [], nil, nil)
            case "tr": if !tables.isEmpty { tables[tables.count - 1].rows.append([]) }
            case "td", "th": startCell()
            default: break
            }
            if name == "p", let style = a["style"], let at = style.range(of: "mso-list:"), let level = style[at.upperBound...].firstMatch(of: /level(\d)/) { word = (max(0, (Int(level.output.1) ?? 1) - 1), "") }
        }
        if name == "code", code?.language.isEmpty == true { code?.language = Self.language(a["class"]) }
        open.append(new)
    }

    private mutating func end(_ name: String) {
        // Some write `</br>` for a line break, and `</p>` for an empty paragraph.
        if name == "br" { return start("br", [:]) }
        if tooDeep > 0 { tooDeep -= 1; return }
        let isCell = name == "td" || name == "th"
        guard let at = open.lastIndex(where: { $0.name == name }), at > 0 else { return }
        // A stray end doesn't reach out of the cell it's in.
        if !["table", "tr", "tbody", "thead", "tfoot"].contains(name), !isCell, let cell = open.lastIndex(where: { $0.name == "td" || $0.name == "th" }), cell > at { return }
        while open.count > at { leave(open.removeLast()) }
    }

    private mutating func close(_ name: String, within: Set<String>) {
        for o in open.reversed() {
            if o.name == name { return end(name) }
            if within.contains(o.name) { return }
        }
    }

    private mutating func leave(_ o: Open) {
        guard Self.block.contains(o.name), !o.isHidden else { return }
        if o.name == "pre", !open.contains(where: { $0.name == "pre" }) { return endCode() }
        flush()
        switch o.name {
        case "p": if !o.isTight { isApart = true }
        case "h1", "h2", "h3", "h4", "h5", "h6": heading = nil
        case "blockquote": quote = max(0, quote - 1)
        case "ul", "ol": if !lists.isEmpty { lists.removeLast() }
        case "li": item = nil
        case "td", "th": endCell()
        case "table": endTable()
        default: break
        }
    }

    /// To the end of something whose insides aren't HTML.
    private mutating func skip(_ name: String) {
        let end = Array("</\(name)".utf8)
        while i < html.count {
            if html[i] == 60, i + end.count <= html.count, html[i..<(i + end.count)].elementsEqual(end, by: { $0 == $1 || $0 + 32 == $1 && $0 >= 65 && $0 <= 90 }) { break }
            i += 1
        }
        while i < html.count, html[i] != 62 { i += 1 }
        i = min(html.count, i + 1)
    }

    private static func language(_ c: String?) -> String {
        guard let name = c?.split(separator: " ").first(where: { $0.hasPrefix("language-") || $0.hasPrefix("lang-") })?.split(separator: "-", maxSplits: 1).last, name.count < 30,
              name.allSatisfy({ $0.isLetter || $0.isNumber || "+#-_.".contains($0) }) else { return "" }
        return String(name)
    }

    private static let mono = ["mono", "menlo", "consolas", "courier", "monaco", "sfmono", "source code", "fira code", "jetbrains", "cascadia"]

    private func css(_ style: String, _ o: inout Open) {
        guard !style.isEmpty else { return }
        var margins: [String] = []
        for part in style.split(separator: ";") {
            let pair = part.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let value = pair[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch pair[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "font-weight": o.style.bold = value.hasPrefix("bold") || (Int(value.prefix { $0.isNumber }) ?? 0) >= 600
            case "font-style": o.style.italic = value.hasPrefix("italic") || value.hasPrefix("oblique")
            case "text-decoration", "text-decoration-line": if value.contains("line-through") { o.style.strike = true }
            case "font-family":
                // A tag that says it's code stays so, whatever its type.
                let isMono = Self.mono.contains { value.contains($0) }
                if o.name != "code", o.name != "pre", o.isMono != isMono { (o.isMono, o.style.code) = (isMono, isMono || o.style.code && !o.isMono) }
            case "white-space": o.isPre = value.hasPrefix("pre") && value != "pre-line"
            case "display": if value == "none" { o.isHidden = true }
            case "mso-hide": if value == "all" { o.isHidden = true }
            case "mso-list": if value == "ignore" { o.isMarker = true }
            case "margin-top", "margin-bottom": margins.append(value)
            default: break
            }
        }
        if o.name == "p", margins.count == 2, margins.allSatisfy({ ($0.prefix { $0.isNumber || $0 == "." }).allSatisfy { $0 == "0" || $0 == "." } }) { o.isTight = true }
    }

    private mutating func image(_ a: [String: String]) {
        guard code == nil, let alt = a["alt"]?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty, a["aria-roledescription"] != "checkbox" else { return }
        // In a link, it's the link's words. A picture without an address of its own can't be gone to.
        if open.last?.style.link != nil { return add(alt) }
        guard let source = a["src"].flatMap(RichText.safe), source.lowercased().hasPrefix("http"), let last = open.last else { return }
        open[open.count - 1].style.link = source
        add(alt)
        open[open.count - 1] = last
    }

    // MARK: Lists and tables

    private mutating func startItem(_ a: [String: String]) {
        if lists.isEmpty { item = (.bullet, 0) } else {
            let n = lists.count - 1, number = a["value"].flatMap { Int($0) }.map { min(max($0, 0), 999_999) } ?? lists[n].next
            lists[n].next = number + 1
            item = (lists[n].isNumbered ? .number(number) : .bullet, n)
        }
        if a["role"] == "checkbox" || a["data-checked"] != nil || a["aria-checked"] != nil { item?.mark = .check((a["aria-checked"] ?? a["data-checked"]) == "true") }
    }

    private mutating func startCell() {
        guard !tables.isEmpty else { return }
        let n = tables.count - 1
        if tables[n].rows.isEmpty { tables[n].rows.append([]) }
        (tables[n].isInCell, blocks) = (true, [])
        isApart = false
    }

    private mutating func endCell() {
        guard let n = tables.indices.last, tables[n].isInCell else { return }
        tables[n].rows[tables[n].rows.count - 1].append(blocks)
        (tables[n].isInCell, blocks) = (false, [])
    }

    private mutating func endTable() {
        flush()
        endCell()
        guard var t = tables.popLast() else { return }
        // What's between the cells, such as a caption, goes before them. Added on, not copied: a page can have thousands of tables.
        let loose = blocks
        blocks = []
        swap(&blocks, &t.outside)
        blocks += loose
        (lists, heading, item) = (t.lists, t.heading, t.item)
        let rows = t.rows.filter { !$0.isEmpty }, columns = rows.map(\.count).max() ?? 0
        let isTable = !t.isLayout && rows.count > 1 && columns > 1 && rows.count * columns <= 20_000 && rows.allSatisfy { $0.allSatisfy { $0.count <= 8 && $0.allSatisfy { $0.kind == .text } } }
        guard isTable else {
            // Tables only used to lay out a page or a message.
            for cell in rows.joined() {
                blocks += cell
                isApart = true
                if !cell.isEmpty, blocks.last?.isBlank == false { blocks.append(Block(.text)) }
            }
            return
        }
        blocks.append(Block(.table(rows.enumerated().map { n, row in
            row.map { cell in
                Array(cell.map { $0.runs.map { n == 0 ? Run($0.text, RichText.Style(italic: $0.style.italic, strike: $0.style.strike, code: $0.style.code, link: $0.style.link)) : $0 } }.joined(separator: [Run(" ")]))
            }
        }), quote: quote))
    }

    // MARK: Words

    private mutating func words(_ part: ArraySlice<UInt8>) {
        guard let o = open.last, !o.isHidden else { return }
        let text = Self.decoded(part)
        if code != nil {
            code?.text += text
            return
        }
        if o.isMarker { word?.sign += text; return }
        if !o.isMono, text.contains(where: { !$0.isWhitespace }) { hasProse = true }
        if o.isPre { return add(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: String(RichText.lineBreak))) }
        // Spaces and line breaks in a row are one space, and none starts a line.
        var out = "", last = runs.last?.text.last ?? RichText.lineBreak
        for c in text {
            if c == "\u{A0}" { out.append(" "); last = "x" }
            else if c.isWhitespace {
                if last != " ", last != RichText.lineBreak { out.append(" "); last = " " }
            } else { out.append(c); last = c }
        }
        add(out)
    }

    private mutating func add(_ text: String) {
        guard !text.isEmpty, let o = open.last, !o.isHidden, !o.isMarker else { return }
        if runs.last?.style == o.style { runs[runs.count - 1].text += text } else { runs.append(Run(text, o.style)) }
    }

    private mutating func endCode() {
        guard var c = code else { return }
        code = nil
        c.text = c.text.replacingOccurrences(of: "\r\n", with: "\n")
        if c.text.hasPrefix("\n") { c.text.removeFirst() }
        while c.text.last?.isWhitespace == true { c.text.removeLast() }
        guard !c.text.isEmpty else { return }
        flush()
        blocks.append(Block(.code(language: c.language), [Run(c.text)], quote: quote))
    }

    /// Ends the paragraph under way.
    private mutating func flush() {
        guard code == nil else { return }
        defer { runs = [] }
        let isEmpty = runs.allSatisfy { $0.text.allSatisfy(\.isWhitespace) }
        guard !isEmpty else {
            // A line with only a break, or a space that holds it open, is a blank one.
            if !runs.isEmpty, item == nil, word == nil, runs.contains(where: { $0.text.contains(RichText.lineBreak) || $0.text == " " }) { blocks.append(Block(.text, quote: quote)); isApart = false }
            word = nil
            return
        }
        var kind = RichText.Kind.text
        if let heading { kind = .heading(heading); item = nil }
        else if let w = word {
            // Word writes lists as paragraphs with their bullets typed in.
            let level = min(w.level, 8), sign = w.sign.trimmingCharacters(in: .whitespacesAndNewlines)
            wordCounts = Array(wordCounts.prefix(level + 1))
            while wordCounts.count <= level { wordCounts.append(0) }
            wordCounts[level] += 1
            let isNumber = sign.count > 1 && (sign.hasSuffix(".") || sign.hasSuffix(")")) && sign.dropLast().allSatisfy { $0.isNumber || $0.isLetter || $0 == "." || $0 == "(" }
            kind = .item(isNumber ? .number(Int(sign.dropLast()) ?? wordCounts[level]) : .bullet, level: level)
        } else if let i = item { kind = .item(i.mark, level: i.level); item = nil }
        else if !lists.isEmpty, open.contains(where: { $0.name == "li" }) { kind = .more(level: lists.count - 1) }
        if word == nil { wordCounts = [] }
        word = nil
        // A box typed as a character.
        var isBox: Bool?
        if let first = runs.firstIndex(where: { !$0.text.allSatisfy(\.isWhitespace) }) {
            let text = runs[first].text.drop(while: \.isWhitespace)
            if let c = text.first, "\u{2610}\u{2611}\u{2612}".contains(c), heading == nil {
                isBox = c != "\u{2610}"
                runs[first].text = String(text.dropFirst().drop(while: \.isWhitespace))
            }
        }
        if let isBox {
            if case .item(_, let level) = kind { kind = .item(.check(isBox), level: level) } else if kind == .text { kind = .item(.check(isBox), level: 0) }
        }
        blocks.append(Block(kind, runs, quote: quote, isApart: isApart))
        isApart = false
    }

    // MARK: Characters

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "hellip": "…",
        "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™", "deg": "°", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "sect": "§", "para": "¶", "laquo": "«", "raquo": "»",
        "times": "×", "divide": "÷", "plusmn": "±", "frac12": "½", "frac14": "¼", "frac34": "¾", "eacute": "é", "egrave": "è", "agrave": "à", "aacute": "á", "ccedil": "ç", "uuml": "ü", "ouml": "ö",
        "auml": "ä", "Uuml": "Ü", "Ouml": "Ö", "Auml": "Ä", "szlig": "ß", "ntilde": "ñ", "oacute": "ó", "iacute": "í", "uacute": "ú", "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓",
        "check": "✓", "shy": "", "zwnj": "", "zwj": "\u{200D}", "ensp": " ", "emsp": " ", "thinsp": " ", "acirc": "â", "ecirc": "ê", "ocirc": "ô", "iuml": "ï", "aring": "å", "oslash": "ø", "aelig": "æ",
    ]

    private static func decoded(_ bytes: ArraySlice<UInt8>) -> String {
        guard bytes.contains(38) else { return String(decoding: bytes, as: UTF8.self) }
        var out: [UInt8] = [], i = bytes.startIndex
        out.reserveCapacity(bytes.count)
        while i < bytes.endIndex {
            guard bytes[i] == 38 else { out.append(bytes[i]); i += 1; continue }
            var j = i + 1
            while j < bytes.endIndex, j - i < 12, bytes[j] != 59, bytes[j] == 35 || bytes[j] >= 48 { j += 1 }
            guard j < bytes.endIndex, bytes[j] == 59, let s = character(String(decoding: bytes[(i + 1)..<j], as: UTF8.self)) else { out.append(38); i += 1; continue }
            out += Array(s.utf8)
            i = j + 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func character(_ name: String) -> String? {
        guard name.hasPrefix("#") else { return entities[name] }
        let digits = name.dropFirst(), n = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return n.flatMap(Unicode.Scalar.init).map { $0.value < 32 && $0.value != 9 && $0.value != 10 ? "" : String(Character($0)) }
    }
}
