import BureauCore
import Foundation

/// How a note's text links to another note, or to a to-do, project or area: `[Its title](bureau://show?id=<id>)`, ordinary
/// Markdown that agents and the CLI write the same way. The words are the writer's: renaming what it goes to doesn't rewrite
/// the notes that link to it.
public enum RecordLink {
    public static let prefix = "bureau://show?id="

    public static func url(_ id: UUID) -> String { prefix + id.uuidString.lowercased() }

    /// What an address goes to, when it's one of these.
    public static func id(_ url: String) -> UUID? {
        url.utf8.count == prefix.utf8.count + 36 && url.lowercased().hasPrefix(prefix) ? UUID(uuidString: String(url.suffix(36))) : nil
    }

    public static func markdown(_ title: String, _ id: UUID) -> String { "[\(words(title))](\(url(id)))" }

    /// For the pasteboard, beside the address: pasted in a note, it's a link with the title for its words.
    public static func html(_ title: String, _ id: UUID) -> String { "<a href=\"\(url(id))\">\(RichText.escaped(title))</a>" }

    /// A title or a name as the words of a link, with nothing in it that would end the link, or a table's cell, early.
    public static func words(_ title: String) -> String {
        let line = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var out = "", escaped = false
        for c in MarkdownInline.literal(String(line.prefix(300))) {
            if escaped {
                // One that kept nothing from being a mark is only a backslash.
                if !"!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".contains(c) { out.append("\\") }
                escaped = false
            } else if "[]|".contains(c) { out.append("\\") }
            else if c == "\\" { escaped = true }
            out.append(c)
        }
        return escaped ? out + "\\" : out
    }

    /// What a text links to, in order. Every note is asked, so one without such links is only looked through once.
    public static func ids(in markdown: String) -> [UUID] {
        guard mayHaveLinks(markdown) else { return [] }
        var out: [UUID] = []
        each(markdown) { _, _, id in if !out.contains(id) { out.append(id) } }
        return out
    }

    /// The text with its links to things in Bureau gone and their words left, for anywhere outside Bureau.
    /// - Parameter address: where something is on the web, if it is, for a link that goes there instead.
    public static func outside(_ markdown: String, address: (UUID) -> URL? = { _ in nil }) -> String {
        guard mayHaveLinks(markdown) else { return markdown }
        var edits: [TextEdit] = []
        each(markdown) { outer, inner, id in
            let end = NSMaxRange(inner) + 2
            if let url = address(id) { edits.append(TextEdit(NSRange(location: end, length: NSMaxRange(outer) - 1 - end), MarkdownInline.destination(url.absoluteString))) } else {
                edits.append(TextEdit(NSRange(location: outer.location, length: 1), ""))
                edits.append(TextEdit(NSRange(location: NSMaxRange(inner), length: NSMaxRange(outer) - NSMaxRange(inner)), ""))
            }
        }
        let out = NSMutableString(string: markdown)
        for e in edits.sorted(by: { $0.range.location > $1.range.location }) { out.replaceCharacters(in: e.range, with: e.text) }
        return out as String
    }

    /// Any address of Bureau's own, which may hold an id or a key. Not the full stop after it.
    private static let address = #"bureau://[^\s<>()\[\]"'`|\\]*[^\s<>()\[\]"'`|\\.,;:!?*_~]"#
    /// A setup link holds a key, and a device's name may have anything in it, so all of it goes, up to the next space.
    private static let setup = #"bureau[a-z.-]*:/*connect\S*"#
    private static let addresses = try! NSRegularExpression(pattern: "[<`]*" + setup + "|<?" + address + ">?", options: .caseInsensitive)
    /// But for the links to a note's own images and files, which whoever sends it out puts something in place of.
    private static let others = try! NSRegularExpression(pattern: "[<`]*" + setup + #"|(?:(?<!\]\()(?<!\]\(<)(?<!\]: )|(?=<?bureau://(?!attachment/)))<?"# + address + ">?", options: .caseInsensitive)

    /// But for the note's own images and files.
    private static let notOwn = try! NSRegularExpression(pattern: "[<`]*" + setup + "|(?!<?bureau://attachment/[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})<?" + address + ">?", options: .caseInsensitive)

    /// `outside`, without the addresses that are only typed there either: for sharing, exporting and printing.
    public static func shareable(_ markdown: String) -> String {
        guard mayHaveAddress(markdown) else { return markdown }
        return remove(others, from: words(ofLinksIn: outside(markdown)))
    }

    /// Links to other things here, or written wrong, are their words too.
    private static func words(ofLinksIn markdown: String) -> String {
        markdown.replacingOccurrences(of: #"!?\[([^\]\n]*)\]\(<?"# + setup, with: "$1", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\[([^\]\n]*)\]\(<?bureau://(?!attachment/)[^)\s]*\)"#, with: "$1", options: [.regularExpression, .caseInsensitive])
    }

    /// The same for a post on the web, which gets the note's own images wherever the text has them.
    /// - Parameter address: as in `outside`.
    public static func publishable(_ markdown: String, address: (UUID) -> URL? = { _ in nil }) -> String {
        guard mayHaveAddress(markdown) else { return markdown }
        return remove(notOwn, from: words(ofLinksIn: outside(markdown, address: address)))
    }

    /// Whether there's a setup link in it, however it's written.
    public static func hasSetupLink(_ text: String) -> Bool { unescaped(text).range(of: setup, options: [.regularExpression, .caseInsensitive]) != nil }

    /// As it reads once it's on a page: without the entities and escapes, nor the spaces some of those are.
    public static func unescaped(_ text: String) -> String {
        guard text.contains(where: { $0 == "&" || $0 == "\\" }) else { return text }
        var out = text.replacingOccurrences(of: "\\", with: "").replacing(/&#(x[0-9a-f]+|[0-9]+);?/.ignoresCase()) { m in
            let digits = m.output.1.lowercased(), code = digits.hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            return code.flatMap { $0 > 32 ? Unicode.Scalar($0) : nil }.map { String(Character($0)) } ?? ""
        }
        for (name, character) in ["&colon;": ":", "&sol;": "/", "&tab;": "", "&newline;": ""] { out = out.replacingOccurrences(of: name, with: character, options: .caseInsensitive) }
        return out
    }

    public static func hasAddress(_ words: String) -> Bool { !places(of: addresses, in: words).isEmpty }

    /// Words without any address of Bureau's own.
    public static func withoutAddresses(_ words: String) -> String { remove(addresses, from: words) }

    /// The same for a line's runs, as one address may be in several: the server's in a setup link is a link itself.
    static func withoutAddresses(_ runs: [RichText.Run]) -> [RichText.Run] {
        let gone = places(of: addresses, in: runs.map(\.text).joined())
        guard !gone.isEmpty else { return runs }
        var at = 0
        return runs.compactMap { run in
            let text = NSMutableString(string: run.text), here = NSRange(location: at, length: text.length)
            at += here.length
            for r in gone.reversed() {
                let part = NSIntersectionRange(r, here)
                if part.length > 0 { text.deleteCharacters(in: NSRange(location: part.location - here.location, length: part.length)) }
            }
            return text.length > 0 ? RichText.Run(text as String, run.style) : nil
        }
    }

    private static func remove(_ what: NSRegularExpression, from s: String) -> String {
        let out = NSMutableString(string: s)
        for r in places(of: what, in: s).reversed() { out.deleteCharacters(in: r) }
        return out as String
    }

    /// Written with entities or escapes, only a setup link is looked for: the rest is no secret.
    private static func mayHaveAddress(_ s: String) -> Bool { s.range(of: "bureau", options: .caseInsensitive) != nil || hasSetupLink(s) }

    private static func places(of what: NSRegularExpression, in text: String) -> [NSRange] {
        guard mayHaveAddress(text) else { return [] }
        let s = text as NSString, all = NSRange(location: 0, length: s.length)
        var found = what.matches(in: text, range: all).map(\.range)
        if text.contains(where: { $0 == "&" || $0 == "\\" }), hasSetupLink(text) {
            // The whole word it's in, as there's no telling where in it the link starts.
            let words = word.matches(in: text, range: all).map(\.range).filter { hasSetupLink(s.substring(with: $0)) }
            found = (found.filter { r in !words.contains { NSIntersectionRange($0, r).length > 0 } } + words).sorted { $0.location < $1.location }
        }
        return found.map { r in
            // And one of the spaces it was between.
            let end = NSMaxRange(r), isBetween = r.location > 0 && s.character(at: r.location - 1) == 32 && end < s.length && s.character(at: end) == 32
            return NSRange(location: r.location, length: r.length + (isBetween ? 1 : 0))
        }
    }

    private static let word = try! NSRegularExpression(pattern: #"\S+"#)

    private static func each(_ markdown: String, _ body: (_ outer: NSRange, _ inner: NSRange, UUID) -> Void) {
        let s = markdown as NSString, code = MarkdownEditing.codeBlocks(markdown)
        var at = 0
        // Only the lines that have one are read as Markdown.
        while at < s.length {
            let found = s.range(of: prefix, options: .caseInsensitive, range: NSRange(location: at, length: s.length - at))
            guard found.location != NSNotFound else { return }
            let l = MarkdownEditing.line(s, at: found.location), next = NSMaxRange(s.lineRange(for: found))
            if !code.contains(where: { NSLocationInRange(l.range.location, $0) }) {
                for x in MarkdownInline.spans(l.text, from: l.line.prefix) {
                    guard case .link(let url) = x.kind, let id = id(url) else { continue }
                    body(NSRange(location: x.outer.location + l.range.location, length: x.outer.length), NSRange(location: x.inner.location + l.range.location, length: x.inner.length), id)
                }
            }
            at = next
        }
    }

    /// Looks only at the colons, which are few.
    private static func mayHaveLinks(_ s: String) -> Bool {
        var s = s
        return s.withUTF8 { text in
            let rest = Array("//show?id=".utf8CString.dropLast())
            guard let start = text.baseAddress else { return false }
            var i = 0
            while i < text.count, let found = memchr(start + i, 58, text.count - i) {
                let after = UnsafePointer(found.assumingMemoryBound(to: UInt8.self)) - start + 1
                // Upper case works as an address too.
                if text.count - after >= rest.count, strncasecmp(UnsafeRawPointer(start + after).assumingMemoryBound(to: CChar.self), rest, rest.count) == 0 { return true }
                i = after
            }
            return false
        }
    }
}

public extension LibrarySnapshot {
    /// The notes whose text links to something, the last edited first. The journal and notes to Nightly aren't among them.
    func notes(linkingTo id: UUID) -> [Note] { notes.filter { $0.id != id && ($0.kind == .note || $0.kind == .handwritten) && $0.links.contains(id) } }

    /// Notes to link to: the last edited first, those whose title starts with what's typed before those that only have its words.
    func notes(titled typed: String, except: UUID?, limit: Int) -> [Note] {
        let words = typed.split(whereSeparator: \.isWhitespace), all = notes(in: .notes).lazy.filter { $0.id != except && !$0.isBlank }
        guard !words.isEmpty else { return Array(all.prefix(limit)) }
        let start = words.joined(separator: " ")
        var first: [Note] = [], rest: [Note] = []
        for note in all {
            let title = note.displayTitle
            guard words.allSatisfy(title.localizedStandardContains) else { continue }
            if title.range(of: start, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil { first.append(note) } else if rest.count < limit { rest.append(note) }
            if first.count == limit { break }
        }
        return Array((first + rest).prefix(limit))
    }

    /// What a link goes to, as people know it. nil when it isn't here.
    func title(of id: UUID) -> String? {
        if let n = note(id) { return n.displayTitle }
        if let t = todo(id) { return t.title.isEmpty ? "New To-Do" : t.title }
        if let p = project(id) { return p.title.isEmpty ? "New Project" : p.title }
        if let f = folder(id) { return f.title.isEmpty ? "New Folder" : f.title }
        return area(id).map { $0.title.isEmpty ? "New Area" : $0.title }
    }
}

public extension Library {
    /// Why a link has nowhere to go.
    func missing(_ id: UUID) -> String {
        let found = [RecordType.note, .todo, .project, .area].lazy.compactMap { try? self.store.record(RecordRef($0, id)) }.first
        guard let found else { return "What this link goes to isn’t on this device. It may have been deleted, or not have synced yet." }
        let what = switch found.ref.type { case .note: "note"; case .todo: "to-do"; case .project: "project"; default: NoteFolder.isFolder(found) ? "folder" : "area" }
        return found.isInTrash ? "The \(what) this link goes to was deleted. It’s in the Trash." : "The \(what) this link goes to was deleted."
    }
}

/// Typing `>>` in a note, which offers notes to link to.
public enum LinkTyping {
    public struct Query: Hashable, Sendable {
        /// The `>>` and what's been typed after it.
        public var range: NSRange
        public var words: String
        /// Nothing is before it on its line, where it may also be a quote in a quote.
        public var startsLine: Bool
    }

    private static let longest = 80

    /// What's being looked for at the cursor, or nil when it isn't after a `>>`, or that's in code or part of something else.
    public static func query(_ text: String, at caret: Int) -> Query? {
        let s = text as NSString
        guard caret >= 2, caret <= s.length else { return nil }
        let from = max(0, caret - longest - 2), near = s.substring(with: NSRange(location: from, length: caret - from)) as NSString
        let mark = near.range(of: ">>", options: [.backwards, .literal])
        guard mark.location != NSNotFound else { return nil }
        let l = MarkdownEditing.line(s, at: caret), start = from + mark.location
        guard start >= l.range.location else { return nil }
        let words = near.substring(from: NSMaxRange(mark)), before = s.substring(with: NSRange(location: l.range.location, length: start - l.range.location))
        // `a>>b` and `->>` are something else, and `>> ` is a quote.
        guard !words.contains(where: { $0 == ">" || $0.isNewline }), words.first?.isWhitespace != true, !words.hasSuffix("  "),
              before.hasSuffix("<br>") || before.last.map({ !$0.isASCII || $0.isWhitespace || "([{\"'*_|,;:.!?".contains($0) }) ?? true,
              // After one backtick, code is being typed.
              before.count(where: { $0 == "`" }).isMultiple(of: 2), l.line.kind != .fence, !MarkdownEditing.isLiteral(text, at: start) else { return nil }
        // In a table a pipe is written `\|`.
        return Query(range: NSRange(location: start, length: caret - start), words: words.replacing("\\|", with: "|"), startsLine: before.allSatisfy { $0.isWhitespace || $0 == ">" })
    }

    public static func link(_ query: Query, to title: String, _ id: UUID) -> TextEdit {
        let new = RecordLink.markdown(title, id)
        return TextEdit(query.range, new, selection: NSRange(location: query.range.location + new.utf16.count, length: 0))
    }
}

public extension MarkdownEditing {
    /// A link in a note: all of it, its words as they're written, and where it goes.
    struct Link: Hashable, Sendable {
        public var range: NSRange
        public var words: String
        public var url: String
        /// Only an address, with no words of its own.
        public var isBare: Bool
    }

    /// The link the cursor is in, or that a selection is all in. Not one to a file of the note's.
    static func link(in text: String, at selection: NSRange) -> Link? {
        let l = line(text as NSString, at: selection.location), from = selection.location - l.range.location, to = from + selection.length
        guard !isInCode(text, at: selection.location) else { return nil }
        for x in MarkdownInline.spans(l.text, from: l.line.prefix) where x.outer.location <= from && to <= NSMaxRange(x.outer) && (selection.length > 0 || from > x.outer.location) {
            let (url, isBare): (String, Bool)
            switch x.kind { case .link(let u): (url, isBare) = (u, false); case .address(let u): (url, isBare) = (u, true); default: continue }
            guard AttachmentLink.ids(in: url).isEmpty else { return nil }
            return Link(range: NSRange(location: x.outer.location + l.range.location, length: x.outer.length), words: (l.text as NSString).substring(with: x.inner), url: url, isBare: isBare)
        }
        return nil
    }

    /// The part of a selection that would be a link's words: not the space or the line's end that selecting by word or by line
    /// takes in, nor what makes the line a heading or a list's item.
    static func linkable(_ text: String, _ selection: NSRange) -> NSRange {
        let s = text as NSString, blank = CharacterSet.whitespacesAndNewlines
        func isBlank(_ i: Int) -> Bool { Unicode.Scalar(s.character(at: i)).map(blank.contains) ?? false }
        var from = selection.location, to = NSMaxRange(selection)
        while to > from, isBlank(to - 1) { to -= 1 }
        while from < to, isBlank(from) { from += 1 }
        if from < to {
            let l = line(s, at: from)
            from = min(max(from, l.range.location + l.line.prefix), to)
        }
        return NSRange(location: from, length: to - from)
    }

    /// Whether a link can go in place of a selection: on one line, not in code, and not through part of an image or another link.
    static func canLink(_ text: String, _ selection: NSRange) -> Bool {
        guard !isLiteral(text, at: selection.location), !(text as NSString).substring(with: selection).contains(where: \.isNewline) else { return false }
        let l = line(text as NSString, at: selection.location), from = selection.location - l.range.location, to = from + selection.length
        return !MarkdownInline.spans(l.text, from: l.line.prefix).contains { x in
            switch x.kind {
            case .image, .link, .address, .code: from < NSMaxRange(x.outer) && to > x.outer.location && !(from <= x.outer.location && NSMaxRange(x.outer) <= to)
            default: false
            }
        }
    }

    /// A link as it's written in a note.
    /// - Parameters:
    ///   - name: the words to show, or nothing for the address alone.
    ///   - markdown: the same words as they were in the note, kept with their own marks when that makes a link.
    static func link(named name: String, as markdown: String? = nil, to url: String) -> String {
        func made(_ words: String) -> String { "[\(words)](\(MarkdownInline.destination(url)))" }
        func only(_ s: String) -> MarkdownInline.Span? { MarkdownInline.spans(s).first { $0.outer == NSRange(location: 0, length: s.utf16.count) } }
        if let markdown, !markdown.isEmpty, case .link(let to)? = only(made(markdown))?.kind, to == url { return made(markdown) }
        let words = RecordLink.words(name)
        if !words.isEmpty { return made(words) }
        // A pipe in the address would end a table's cell.
        if !url.contains("|"), case .address(let to)? = only(url)?.kind, to == url { return url }
        return made(RecordLink.words(url.hasPrefix("mailto:") ? String(url.dropFirst(7)) : url))
    }

    /// An address pasted over some words, or over a link's, which then goes there. nil where it's only text to paste.
    static func link(_ text: String, pasting url: String, over selection: NSRange) -> TextEdit? {
        let words = (text as NSString).substring(with: selection), old = link(in: text, at: selection)
        if let old { guard !old.isBare, old.range == selection || old.words == words else { return nil } } else if words.allSatisfy(\.isWhitespace) || !canLink(text, selection) { return nil }
        let new = link(named: old?.words ?? words, as: old?.words ?? words, to: url), range = old?.range ?? selection
        return TextEdit(range, new, selection: NSRange(location: range.location + new.utf16.count, length: 0))
    }

    /// The words alone.
    static func unlink(_ link: Link) -> TextEdit { TextEdit(link.range, link.words, selection: NSRange(location: link.range.location + link.words.utf16.count, length: 0)) }
}

/// What's typed as a link's address.
public enum LinkAddress {
    private static let site = try! NSRegularExpression(pattern: #"^[\p{L}\p{N}](?:[\p{L}\p{N}.-]*[\p{L}\p{N}])?\.\p{L}{2,}(?::\d{1,5})?(?:[/?#]\S*)?$"#)
    private static let mail = try! NSRegularExpression(pattern: #"^[^\s@/:]+@[^\s@/:]+\.\p{L}{2,}$"#)

    /// The whole address: `example.com/a` is a web page. nil when it's only words, or goes somewhere a note's links may not.
    public static func read(_ typed: String) -> String? {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines), all = NSRange(location: 0, length: typed.utf16.count)
        guard !typed.isEmpty, !typed.contains(where: \.isWhitespace), typed.utf8.count < 3000 else { return nil }
        if let id = RecordLink.id(typed) { return RecordLink.url(id) }
        if let safe = RichText.safe(typed) { return typed.lowercased().hasPrefix("http") && URL(string: safe)?.host()?.isEmpty != false ? nil : safe }
        if site.firstMatch(in: typed, range: all) != nil { return "https://" + typed }
        return mail.firstMatch(in: typed, range: all) != nil ? "mailto:" + typed : nil
    }
}
