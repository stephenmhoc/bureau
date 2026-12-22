import BureauCore
import Foundation

/// Two versions of a note's text side by side, line by line, with the words that changed inside a line marked.
public struct NoteDiff: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case same, removed, added }

    /// A run of text within a line. `changed` where it's not in the line it replaced, or was replaced by.
    public struct Span: Hashable, Sendable {
        public var text: String
        public var changed: Bool
    }

    public struct Line: Hashable, Sendable, Identifiable {
        /// Its place in the diff.
        public var id: Int
        public var kind: Kind
        /// Without its line ending.
        public var spans: [Span]
        /// Line numbers from 1, in the version it's in.
        public var oldNumber: Int?
        public var newNumber: Int?
        public var text: String { spans.map(\.text).joined() }
    }

    /// Lines near a change, or a count of the unchanged ones left out.
    public enum Section: Hashable, Sendable {
        case lines([Line])
        case unchanged([Line])
    }

    /// Everything, in order; a changed line is its old version, removed, then its new one, added.
    public private(set) var lines: [Line] = []
    public private(set) var added = 0
    public private(set) var removed = 0
    public var isEmpty: Bool { added == 0 && removed == 0 }

    public init(from old: String, to new: String) {
        let o = TextMerge.lines(old), n = TextMerge.lines(new)
        // Too long to compare: all of one, then all of the other.
        let changes = TextMerge.changes(from: o, to: n) ?? [(0..<o.count, 0..<n.count)]
        var i = 0, j = 0
        func same(until end: Int) {
            while i < end { append(.same, [Span(text: Self.bare(o[i]), changed: false)], i, j); i += 1; j += 1 }
        }
        for change in changes {
            same(until: change.old.lowerBound)
            let (before, after) = Self.words(o[change.old].map(Self.bare), n[change.new].map(Self.bare))
            for spans in before { append(.removed, spans, i, nil); i += 1 }
            for spans in after { append(.added, spans, nil, j); j += 1 }
        }
        same(until: o.count)
    }

    private mutating func append(_ kind: Kind, _ spans: [Span], _ old: Int?, _ new: Int?) {
        if kind == .added { added += 1 } else if kind == .removed { removed += 1 }
        lines.append(Line(id: lines.count, kind: kind, spans: spans, oldNumber: old.map { $0 + 1 }, newNumber: new.map { $0 + 1 }))
    }

    /// The diff with long unchanged stretches set apart, for a view to fold.
    /// - Parameter context: how many unchanged lines stay on each side of a change.
    public func sections(context: Int = 2) -> [Section] {
        var near = Array(repeating: false, count: lines.count)
        for (i, line) in lines.enumerated() where line.kind != .same {
            for k in max(0, i - context)...min(lines.count - 1, i + context) { near[k] = true }
        }
        var out: [Section] = [], i = 0
        while i < lines.count {
            var j = i
            while j < lines.count, near[j] == near[i] { j += 1 }
            out.append(near[i] ? .lines(Array(lines[i..<j])) : .unchanged(Array(lines[i..<j])))
            i = j
        }
        return out
    }

    private static func bare(_ line: Substring) -> String {
        var line = line
        if let last = line.last, last.isNewline { line.removeLast() }
        return String(line)
    }

    /// Marks the words that differ between lines that replaced each other, taking them in pairs from the top.
    private static func words(_ old: [String], _ new: [String]) -> (old: [[Span]], new: [[Span]]) {
        var before = old.map { [Span(text: $0, changed: true)] }, after = new.map { [Span(text: $0, changed: true)] }
        for k in 0..<min(old.count, new.count) {
            let o = tokens(old[k]), n = tokens(new[k])
            guard let changes = TextMerge.changes(from: o, to: n) else { continue }
            // Lines with next to nothing in common read better as one gone and one new.
            func count(_ tokens: some Sequence<Substring>) -> Int { tokens.count { $0.first?.isWhitespace == false } }
            let kept = count(o) - changes.reduce(0) { $0 + count(o[$1.old]) }
            guard kept * 3 >= max(count(o), count(n)) else { continue }
            before[k] = spans(o, changes.map(\.old))
            after[k] = spans(n, changes.map(\.new))
        }
        return (before, after)
    }

    private static func spans(_ tokens: [Substring], _ changed: [Range<Int>]) -> [Span] {
        var out: [Span] = [], i = 0
        func add(_ range: Range<Int>, _ changed: Bool) {
            if !range.isEmpty { out.append(Span(text: tokens[range].joined(), changed: changed)) }
        }
        for r in changed { add(i..<r.lowerBound, false); add(r, true); i = r.upperBound }
        add(i..<tokens.count, false)
        return out.isEmpty ? [Span(text: "", changed: false)] : out
    }

    /// Words, runs of spaces, and each mark on its own.
    private static func tokens(_ line: String) -> [Substring] {
        func sort(_ c: Character) -> Int { c.isLetter || c.isNumber ? 0 : c.isWhitespace ? 1 : 2 }
        var out: [Substring] = [], start = line.startIndex, i = start
        while i < line.endIndex {
            let next = line.index(after: i)
            if next == line.endIndex || sort(line[next]) != sort(line[i]) || sort(line[i]) == 2 {
                out.append(line[start..<next])
                start = next
            }
            i = next
        }
        return out
    }
}
