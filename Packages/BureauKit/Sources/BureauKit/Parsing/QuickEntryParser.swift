import Foundation

/// What Quick Entry made of a typed line.
public struct QuickEntry: Hashable, Sendable {
    /// The text with the recognised tokens removed and whitespace tidied.
    public var title: String
    public var when: ParsedWhen?
    public var deadline: Day?
    /// The matched project or area name, exactly as passed in `containers`.
    public var container: String?
    /// Existing tags exactly as passed in `tags`; new ones as typed.
    public var tags: [String]
    /// The recognised tokens, for highlighting in the text field, in order.
    public var tokens: [Token]

    public struct Token: Hashable, Sendable {
        /// Offsets in Characters (grapheme clusters) into the original text.
        public var range: Range<Int>
        public var kind: Kind

        public init(range: Range<Int>, kind: Kind) {
            self.range = range
            self.kind = kind
        }
    }

    public enum Kind: Hashable, Sendable { case when, deadline, container, tag }

    public init(title: String, when: ParsedWhen? = nil, deadline: Day? = nil, container: String? = nil,
                tags: [String] = [], tokens: [Token] = []) {
        self.title = title
        self.when = when
        self.deadline = deadline
        self.container = container
        self.tags = tags
        self.tokens = tokens
    }
}

/// Things-style Quick Entry: one line becomes a title plus attributes.
///
/// - `#Name` picks a project or area: case-insensitive, the longest name in `containers` (names may contain spaces).
///   An unmatched `#word` stays in the title, and only the first match counts.
/// - `@tag` adds a tag: the longest existing tag, case-insensitively, else the word as typed.
/// - A deadline anywhere: `!fri`, `!dec 25`, `due fri`, `due by fri`, `deadline fri`.
/// - When: only a trailing date phrase, once the other tokens are removed, that `WhenParser.parse` accepts whole and
///   that leaves a title. The longest such phrase wins. A lone ambiguous word ("sun", "sat", "wed") or a phrase
///   after "the", "a", "my" and the like stays in the title.
/// - `#` and `@` count only at the start or after whitespace, so emails, URLs and "C#" are left alone.
public enum QuickEntryParser {
    /// As `parse`, but the first `literalPrefix` characters are title whatever they say, as they came from another app
    /// rather than being typed: "Meeting #Work tomorrow" stays just that. What follows is read as usual.
    public static func parse(_ text: String, literalPrefix: Int, containers: [String], tags: [String], today: Day, calendar: Calendar) -> QuickEntry {
        // Less any space at its end, which separates it from what follows.
        var literal = String(text.prefix(literalPrefix))
        while literal.last?.isWhitespace ?? false { literal.removeLast() }
        guard !literal.isEmpty else { return parse(text, containers: containers, tags: tags, today: today, calendar: calendar) }
        // One character that means nothing to the parser stands in for it.
        let standIn: Character = "\u{FFFC}"
        var entry = parse(String(standIn) + text.dropFirst(literal.count), containers: containers, tags: tags, today: today, calendar: calendar)
        entry.title = literal + entry.title.dropFirst()
        entry.tokens = entry.tokens.map {
            .init(range: ($0.range.lowerBound + literal.count - 1)..<($0.range.upperBound + literal.count - 1), kind: $0.kind)
        }
        return entry
    }

    public static func parse(_ text: String, containers: [String], tags: [String], today: Day, calendar: Calendar) -> QuickEntry {
        let chars = Array(text)
        var claimed = [Bool](repeating: false, count: chars.count)
        var tokens: [QuickEntry.Token] = []
        var container: String?
        var foundTags: [String] = []

        func claim(_ range: Range<Int>, _ kind: QuickEntry.Kind) {
            for i in range { claimed[i] = true }
            tokens.append(.init(range: range, kind: kind))
        }

        // # and @.
        var i = 0
        while i < chars.count {
            let c = chars[i]
            guard c == "#" || c == "@", i == 0 || chars[i - 1].isWhitespace, i + 1 < chars.count, !chars[i + 1].isWhitespace else {
                i += 1
                continue
            }
            if c == "#" {
                if container == nil, let (name, length) = longestMatch(chars, from: i + 1, names: containers) {
                    claim(i..<(i + 1 + length), .container)
                    container = name
                    i += 1 + length
                    continue
                }
            } else {
                var tag: String?
                var length = 0
                if let (name, n) = longestMatch(chars, from: i + 1, names: tags) {
                    tag = name
                    length = n
                } else {
                    var end = i + 1
                    while end < chars.count, !chars[end].isWhitespace { end += 1 }
                    while end > i + 1, ",.;:!?)".contains(chars[end - 1]) { end -= 1 }
                    if end > i + 1 {
                        tag = String(chars[(i + 1)..<end])
                        length = end - i - 1
                    }
                }
                if let tag {
                    claim(i..<(i + 1 + length), .tag)
                    if !foundTags.contains(where: { $0.lowercased() == tag.lowercased() }) { foundTags.append(tag) }
                    i += 1 + length
                    continue
                }
            }
            i += 1
        }

        // Words left: runs of unclaimed non-whitespace.
        struct Word { var text: String; var range: Range<Int> }
        var words: [Word] = []
        i = 0
        while i < chars.count {
            if claimed[i] || chars[i].isWhitespace { i += 1; continue }
            var end = i
            while end < chars.count, !claimed[end], !chars[end].isWhitespace { end += 1 }
            words.append(Word(text: String(chars[i..<end]), range: i..<end))
            i = end
        }

        var used = [Bool](repeating: false, count: words.count)
        func deadlineDay(_ phrase: [String]) -> Day? {
            guard let w = WhenParser.parse(phrase.joined(separator: " "), today: today, calendar: calendar),
                  case .day(let d) = w.when, !w.evening, w.reminder == nil else { return nil }
            return d
        }
        // Word by word, as a tag or a list may stand between them.
        func claimDeadline(_ r: Range<Int>) {
            for x in r {
                used[x] = true
                claim(words[x].range, .deadline)
            }
        }

        // Deadline.
        var deadline: Day?
        search: for j in words.indices {
            let w = words[j].text.lowercased()
            if w.hasPrefix("!"), w.count > 1 {
                let first = String(w.dropFirst())
                for k in stride(from: min(4, words.count - j), through: 1, by: -1) {
                    let phrase = [first] + words[(j + 1)..<(j + k)].map { $0.text }
                    if let d = deadlineDay(phrase) {
                        deadline = d
                        claimDeadline(j..<(j + k))
                        break search
                    }
                }
            } else if ["due", "due:", "deadline", "deadline:"].contains(w) {
                var start = j + 1
                if start < words.count, ["by", "on", ":"].contains(words[start].text.lowercased()) { start += 1 }
                guard start < words.count else { continue }
                for k in stride(from: min(4, words.count - start), through: 1, by: -1) {
                    if let d = deadlineDay(words[start..<(start + k)].map { $0.text }) {
                        deadline = d
                        claimDeadline(j..<(start + k))
                        break search
                    }
                }
            }
        }

        // When: the longest trailing phrase.
        let remaining = words.indices.filter { !used[$0] }
        var when: ParsedWhen?
        if remaining.count >= 2 {
            for k in stride(from: min(6, remaining.count - 1), through: 1, by: -1) {
                let indices = Array(remaining.suffix(k))
                let phrase = indices.map { words[$0].text.lowercased() }
                let before = words[remaining[remaining.count - k - 1]].text.lowercased()
                if k == 1, ambiguous.contains(phrase[0]) { continue }
                if determiners.contains(before) { continue }
                // "Plan the weekend", "Take a week"; but "Pay rent the 15th".
                if determiners.contains(phrase[0]), phrase[0] != "this",
                   !(phrase[0] == "the" && phrase.count == 2 && Grammar.dayOfMonth(phrase[1], bare: false) != nil) { continue }
                guard let w = WhenParser.parse(phrase.joined(separator: " "), today: today, calendar: calendar) else { continue }
                when = w
                for x in indices {
                    used[x] = true
                    claim(words[x].range, .when)
                }
                break
            }
        }

        // Title.
        var title = words.indices.filter { !used[$0] }.map { words[$0].text }.joined(separator: " ")
        if !tokens.isEmpty {
            while let last = title.last, ",;:-–—".contains(last) || last.isWhitespace { title.removeLast() }
        }

        return QuickEntry(title: title, when: when, deadline: deadline, container: container, tags: foundTags,
                          tokens: merged(tokens, in: chars))
    }

    /// Single words that are dates but more often English.
    private static let ambiguous: Set = ["sun", "sat", "wed", "mar", "may", "tod", "evening", "weekend"]
    /// Words after which a date-like phrase belongs to the title: "Plan the weekend", "Enjoy my sunday".
    private static let determiners: Set = ["the", "a", "an", "my", "our", "your", "his", "her", "their", "its", "this", "that"]

    /// The longest of `names` starting at `start`, compared case-insensitively and ending at the end of the text,
    /// whitespace or punctuation. Returns the name as given and its length in characters.
    private static func longestMatch(_ chars: [Character], from start: Int, names: [String]) -> (String, Int)? {
        var best: (String, Int)?
        for name in names {
            let n = Array(name)
            guard !n.isEmpty, start + n.count <= chars.count, n.count > (best?.1 ?? 0) else { continue }
            var matches = true
            for k in n.indices where chars[start + k] != n[k] && String(chars[start + k]).lowercased() != String(n[k]).lowercased() {
                matches = false
                break
            }
            guard matches else { continue }
            let end = start + n.count
            guard end == chars.count || chars[end].isWhitespace || ",.;:!?)".contains(chars[end]) else { continue }
            best = (name, n.count)
        }
        return best
    }

    /// Sorts tokens and joins neighbouring ones of the same kind separated only by whitespace ("tomorrow 6pm").
    private static func merged(_ tokens: [QuickEntry.Token], in chars: [Character]) -> [QuickEntry.Token] {
        var out: [QuickEntry.Token] = []
        for t in tokens.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            if let last = out.last, last.kind == t.kind, last.kind == .when || last.kind == .deadline,
               chars[last.range.upperBound..<t.range.lowerBound].allSatisfy(\.isWhitespace) {
                out[out.count - 1].range = last.range.lowerBound..<t.range.upperBound
            } else {
                out.append(t)
            }
        }
        return out
    }
}
