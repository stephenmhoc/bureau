import Foundation

/// The row of backticks or tildes that starts a block of code, or ends one: that has to be the same character, at least as
/// long, with nothing after it. Anything less is a line of the code.
public struct MarkdownFence: Hashable, Sendable {
    var mark: unichar
    var count: Int
    var isBare: Bool

    /// - Parameter line: one line, without its line ending.
    init?(_ line: String) {
        self.init(Array(line.utf16)[...])
    }

    init?(_ line: ArraySlice<unichar>) {
        let words = line.drop { $0 == 32 || $0 == 9 }
        guard let mark = words.first, mark == 96 || mark == 126, case let rest = words.drop(while: { $0 == mark }), words.count - rest.count >= 3 else { return nil }
        (self.mark, count, isBare) = (mark, words.count - rest.count, rest.allSatisfy { $0 == 32 || $0 == 9 })
    }

    func ends(_ open: MarkdownFence) -> Bool { mark == open.mark && count >= open.count && isBare }

    /// Goes past a line with a fence on it: what's open after it, given what was before.
    func after(_ open: MarkdownFence?) -> MarkdownFence? { open.map { ends($0) ? nil : $0 } ?? self }

    /// A block of code with its fences. One left open goes on to the end.
    public struct Block: Hashable, Sendable {
        public var range: NSRange
        public var fence: MarkdownFence
        public var isClosed: Bool
    }

    /// The blocks that start before a place. This reads the whole text at every keystroke, so it goes over the characters once,
    /// looking only at how each line starts.
    public static func blocks(_ s: NSString, before end: Int? = nil) -> [Block] {
        let end = min(end ?? s.length, s.length)
        guard ["```", "~~~"].contains(where: { s.range(of: $0, options: .literal, range: NSRange(location: 0, length: end)).location != NSNotFound }) else { return [] }
        var text = [unichar](repeating: 0, count: s.length)
        s.getCharacters(&text, range: NSRange(location: 0, length: s.length))
        func isEnd(_ c: unichar) -> Bool { c == 10 || c == 13 || c == 0x2028 || c == 0x2029 || c == 0x85 }
        var out: [Block] = [], open: (start: Int, fence: MarkdownFence)?, found: [(line: Range<Int>, end: Int)] = []
        text.withUnsafeBufferPointer { t in
            var i = 0
            while i < t.count {
                let start = i
                while i < t.count, t[i] == 32 || t[i] == 9 { i += 1 }
                let isFence = i + 2 < t.count && (t[i] == 96 || t[i] == 126) && t[i + 1] == t[i] && t[i + 2] == t[i]
                while i < t.count, !isEnd(t[i]) { i += 1 }
                let contents = i
                if i + 1 < t.count, t[i] == 13, t[i + 1] == 10 { i += 1 }
                i = min(i + 1, t.count)
                if isFence { found.append((start..<contents, i)) }
            }
        }
        for f in found {
            guard let fence = MarkdownFence(text[f.line]) else { continue }
            if let o = open {
                guard fence.ends(o.fence) else { continue }
                out.append(Block(range: NSRange(location: o.start, length: f.end - o.start), fence: o.fence, isClosed: true))
                open = nil
            } else {
                guard f.line.lowerBound < end else { break }
                open = (f.line.lowerBound, fence)
            }
        }
        if let o = open { out.append(Block(range: NSRange(location: o.start, length: text.count - o.start), fence: o.fence, isClosed: false)) }
        return out
    }

    /// What's open where a line starts.
    static func open(_ s: NSString, at line: Int) -> MarkdownFence? {
        blocks(s, before: line).last.flatMap { $0.range.location < line && line < NSMaxRange($0.range) || $0.range.location < line && !$0.isClosed ? $0.fence : nil }
    }
}
