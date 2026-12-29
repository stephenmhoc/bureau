import BureauCore
import BureauEngine
import Foundation
import Observation

/// What was searched for, read as the index reads it: runs of letters and digits, whatever their case or accents, the last of
/// each word typed matching the start of a longer one.
public struct SearchWords: Hashable, Sendable {
    /// "won't stop" is [["won", "t"], ["stop"]].
    let terms: [[String]]

    public init(_ query: String) {
        terms = query.split(whereSeparator: \.isWhitespace).map { Self.tokens($0).map(\.word) }.filter { !$0.isEmpty }
    }

    public var isEmpty: Bool { terms.isEmpty }

    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    struct Token { var word: String, range: NSRange }

    /// The words in a line, folded, with where they are in UTF-16.
    static func tokens(_ line: Substring, from start: Int = 0) -> [Token] {
        var out: [Token] = [], at = start, word = String.UnicodeScalarView(), length = 0
        func end() {
            if length > 0 { out.append(Token(word: fold(String(word)), range: NSRange(location: at - length, length: length))) }
            (word, length) = (String.UnicodeScalarView(), 0)
        }
        for c in line.unicodeScalars {
            let n = c.utf16.count
            if c.isASCII ? c.properties.isAlphabetic || (48...57).contains(c.value) : CharacterSet.alphanumerics.contains(c) { word.append(c); length += n } else { end() }
            at += n
        }
        end()
        return out
    }

    /// Where some words stand one after another in a line. The last may be the start of a longer one, of which only what was
    /// typed counts.
    private static func hits(_ run: [String], _ tokens: [Token], in s: NSString) -> [NSRange] {
        guard let last = run.last, tokens.count >= run.count else { return [] }
        return (0...(tokens.count - run.count)).compactMap { i in
            let found = tokens[i..<(i + run.count)]
            guard zip(found.dropLast(), run).allSatisfy({ $0.word == $1 }), let end = found.last, end.word.hasPrefix(last) else { return nil }
            let typed = s.substring(with: end.range).prefix(last.count).utf16.count
            return NSRange(location: found.first!.range.location, length: end.range.location - found.first!.range.location + typed)
        }
    }

    /// Every place any of the words is in a line without Markdown, in order and apart.
    func marks(in line: String) -> [NSRange] {
        let tokens = Self.tokens(line[...]), s = line as NSString
        var out: [NSRange] = []
        for r in terms.flatMap({ Self.hits($0, tokens, in: s) }).sorted(by: { ($0.location, -$0.length) < ($1.location, -$1.length) })
        where out.last.map({ r.location >= NSMaxRange($0) }) ?? true { out.append(r) }
        return out
    }

    /// The place in a note's Markdown that a search leads to: where the words stand together as they were typed, or else the
    /// first line with the most of them. Not the address of a link or an image, which nobody sees.
    public func place(in text: String) -> NSRange? {
        guard !terms.isEmpty else { return nil }
        let s = text as NSString
        if terms.count > 1, let whole = Self.first(terms.flatMap(\.self), in: s) { return whole }
        var best: (count: Int, range: NSRange)?
        // The longest first, as fewer lines have it.
        for (i, term) in terms.sorted(by: { $0.joined().count > $1.joined().count }).enumerated() {
            Self.eachLine(with: term, in: s) { tokens, found in
                let count = terms.count { !Self.hits($0, tokens, in: s).isEmpty }
                if count > best?.count ?? 0 { best = (count, found) }
                return count < terms.count
            }
            // A line with none of the words so far has only the others.
            if let best, best.count >= terms.count - i - 1 { break }
        }
        return best?.range
    }

    private static func first(_ run: [String], in s: NSString) -> NSRange? {
        var out: NSRange?
        eachLine(with: run, in: s) { _, found in out = found; return false }
        return out
    }

    /// Lines with some words together, until `body` returns false. Only lines with the first of them are taken apart.
    private static func eachLine(with run: [String], in s: NSString, _ body: ([Token], NSRange) -> Bool) {
        var at = 0
        while at < s.length {
            let r = s.range(of: run[0], options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: at, length: s.length - at))
            guard r.location != NSNotFound else { return }
            let line = s.lineRange(for: r), words = s.substring(with: line), hidden = targets(words, from: line.location)
            let tokens = tokens(words[...], from: line.location).filter { t in !hidden.contains { NSLocationInRange(t.range.location, $0) } }
            if let found = hits(run, tokens, in: s).first, !body(tokens, found) { return }
            at = max(NSMaxRange(line), at + 1)
        }
    }

    private static let target = try! NSRegularExpression(pattern: #"\]\([^)\n]*\)"#)
    private static func targets(_ line: String, from start: Int) -> [NSRange] {
        guard line.contains("](") else { return [] }
        return target.matches(in: line, range: NSRange(location: 0, length: line.utf16.count)).map { NSRange(location: $0.range.location + start, length: $0.range.length) }
    }

    /// Whether a word was found only in the addresses of a note's own images and files, which it can't have been meant for.
    func isOnlyInAttachments(_ note: Note) -> Bool {
        guard note.body.range(of: AttachmentLink.prefix, options: .caseInsensitive) != nil else { return false }
        let title = Self.tokens(note.title[...])
        return terms.contains { term in
            guard term.count == 1, let word = term.first, "bureau".hasPrefix(word) || "attachment".hasPrefix(word) || word.count <= 12 && word.allSatisfy(\.isHexDigit),
                  Self.hits(term, title, in: note.title as NSString).isEmpty else { return false }
            return Self.first(term, in: note.body as NSString) == nil
        }
    }
}

/// Words with some of them picked out.
public struct MarkedText: Hashable, Sendable {
    public struct Piece: Hashable, Sendable { public var text: String, isMatch: Bool }
    public var pieces: [Piece]
    public var text: String { pieces.map(\.text).joined() }

    init(_ text: String, _ marks: [NSRange]) {
        let s = text as NSString
        var out: [Piece] = [], at = 0
        for r in marks where r.location >= at && NSMaxRange(r) <= s.length {
            if r.location > at { out.append(Piece(text: s.substring(with: NSRange(location: at, length: r.location - at)), isMatch: false)) }
            out.append(Piece(text: s.substring(with: r), isMatch: true))
            at = NSMaxRange(r)
        }
        if at < s.length { out.append(Piece(text: s.substring(from: at), isMatch: false)) }
        pieces = out
    }
}

/// A note a search found, with what its row shows.
public struct FoundNote: Identifiable, Hashable, Sendable {
    public var note: Note
    public var title: MarkedText
    /// The words around the match, or how the note starts when it's only the title or a tag that matches.
    public var excerpt: MarkedText
    /// What was looked for is written on its page.
    public var isOnPage: Bool
    public var id: UUID { note.id }

    init(_ note: Note, _ words: SearchWords) {
        self.note = note
        title = MarkedText(note.displayTitle, words.marks(in: note.displayTitle))
        // A page found by its notebook says which that is.
        let place = note.page == nil ? nil : note.scan.map { ($0.place, words.marks(in: $0.place)) }
        excerpt = Self.excerpt(note.body, words) ?? (title.pieces.contains(where: \.isMatch) ? nil : place.flatMap { $0.1.isEmpty ? nil : MarkedText($0.0, $0.1) })
            ?? MarkedText(note.isUnread ? note.scan?.readBy ?? "" : note.preview, [])
        isOnPage = note.page != nil && words.place(in: note.body) != nil
    }

    /// Long enough for the two lines a row has.
    private static let length = 220, before = 28

    static func excerpt(_ body: String, _ words: SearchWords) -> MarkedText? {
        guard let place = words.place(in: body) else { return nil }
        let s = body as NSString
        var line = s.lineRange(for: place)
        // A paragraph as long as a book is only read around the match.
        if line.length > 4000 { line = s.rangeOfComposedCharacterSequences(for: NSIntersectionRange(line, NSRange(location: max(line.location, place.location - 400), length: 2000))) }
        guard var text = Note.plainLine(s.substring(with: line)) else { return nil }
        guard let first = words.place(in: text) ?? words.marks(in: text).first else { return nil }
        // From a little before it, at a word.
        if first.location > before + 12 {
            let t = text as NSString, from = t.range(of: " ", range: NSRange(location: first.location - before, length: before)).location
            text = "…" + t.substring(from: from == NSNotFound ? t.rangeOfComposedCharacterSequence(at: first.location).location : from + 1)
        }
        if text.count < length, NSMaxRange(line) < s.length {
            let rest = s.substring(with: s.rangeOfComposedCharacterSequences(for: NSRange(location: NSMaxRange(line), length: min(600, s.length - NSMaxRange(line)))))
            text = ([text] + Note.plainLines(rest, limit: 4)).joined(separator: " ")
        }
        text = String(text.prefix(length))
        return MarkedText(text, words.marks(in: text))
    }
}

/// A search of the notes as it's typed. It looks off the main thread, and what it found last stays until there's something new.
@MainActor
@Observable
public final class NoteSearch {
    public private(set) var found: [FoundNote] = []
    /// What `found` is for.
    public private(set) var query = ""

    public init() {}

    /// - Parameter list: only what a list of notes holds, or nil for all of them.
    public func update(_ query: String, in list: ListID? = nil, library: Library) async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            // Nothing to say again, which would have every list redrawn.
            if !found.isEmpty || !self.query.isEmpty { (found, self.query) = ([], "") }
            return
        }
        let new = await library.findNotes(q, in: list)
        guard !Task.isCancelled else { return }
        if new != found { found = new }
        self.query = q
    }
}

public extension Library {
    /// Changes whenever something in the library has, for a view to look again.
    var version: String? { loadedVersion }

    /// Notes with every word of a search in their title, text, tags or, for handwritten ones, notebook, best first, with the words around each match. Without
    /// what an agent and I say to each other at night.
    func findNotes(_ query: String, in list: ListID? = nil, limit: Int = 100) async -> [FoundNote] {
        await Self.findNotes(query, in: list, limit: limit, store, snapshot)
    }

    @concurrent private nonisolated static func findNotes(_ query: String, in list: ListID?, limit: Int, _ store: ReplicaStore, _ s: LibrarySnapshot) async -> [FoundNote] {
        let words = SearchWords(query)
        var out: [FoundNote] = []
        for note in matches(query, store, s) where list.map({ note.isIn($0, of: s) }) ?? (note.kind != .nightlyNote) {
            if Task.isCancelled || out.count == limit { break }
            out.append(FoundNote(note, words))
        }
        return out
    }

    /// What the index finds, then what has the words among its tags or in its notebook's name, which the index hasn't.
    /// - Parameter indexed: what the index found, when that's known.
    internal nonisolated static func matches(_ query: String, _ store: ReplicaStore, _ s: LibrarySnapshot, limit: Int = 300, indexed: [RecordRef]? = nil) -> [Note] {
        let words = SearchWords(query)
        var out = (indexed ?? (try? store.search(query, types: [.note], limit: limit)) ?? []).compactMap { s.note($0.id) }.filter { !words.isOnlyInAttachments($0) }
        let typed = query.split(whereSeparator: \.isWhitespace).map(String.init).map { (text: $0, words: SearchWords($0)) }.filter { !$0.words.isEmpty }
        let have = Set(out.map(\.id))
        // The notes with a word in their title or text, looked up once and only if a tag has another.
        var elsewhere: [String: Set<UUID>] = [:]
        func isElsewhere(_ word: String, _ id: UUID) -> Bool {
            if elsewhere[word] == nil { elsewhere[word] = Set(((try? store.search(word, types: [.note], limit: 10_000)) ?? []).map(\.id)) }
            return elsewhere[word]!.contains(id)
        }
        // Many pages share a few notebooks, so which words a name has is worked out once.
        var known: [String: Set<Int>] = [:]
        func matched(in name: String) -> Set<Int> {
            if let known = known[name] { return known }
            let made = Set(typed.indices.filter { !typed[$0].words.marks(in: name).isEmpty })
            known[name] = made
            return made
        }
        for note in s.notes where (!note.tags.isEmpty || note.page != nil) && !have.contains(note.id) {
            if Task.isCancelled { break }
            let has = (note.tags + (note.page == nil ? [] : note.scan?.notebook ?? [])).reduce(into: Set<Int>()) { $0.formUnion(matched(in: $1)) }
            let rest = typed.indices.filter { !has.contains($0) }.map { typed[$0] }
            if rest.count < typed.count, rest.allSatisfy({ isElsewhere($0.text, note.id) && !$0.words.isOnlyInAttachments(note) }) { out.append(note) }
        }
        return out
    }
}
