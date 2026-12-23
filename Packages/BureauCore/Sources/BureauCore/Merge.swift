public extension StringProtocol {
    /// Whether it's written the same, byte for byte. `==` also holds for an accented letter written as one character or as two,
    /// which are different lengths to an editor.
    func isExactly(_ other: some StringProtocol) -> Bool { self == other && utf8.elementsEqual(other.utf8) }
}

/// Line-level three-way merge for note bodies.
///
/// It works on whole lines, never words or characters: merging inside a line breaks Markdown tables, links
/// and attachment references. Where both sides changed the same lines differently, the current side wins
/// in the merged text, and the caller keeps the incoming text whole as a conflict revision, so nothing is lost.
/// Where both sides only inserted lines at the same spot, both insertions are kept, current first.
public enum TextMerge {
    public struct Result: Sendable, Equatable {
        public let text: String
        /// Regions where the sides disagreed. The merged text has the current side there.
        public let conflicts: Int
        public var isClean: Bool { conflicts == 0 }
    }

    /// Merges `incoming` into `current`, both edited from `base`.
    public static func merge(base: String, current: String, incoming: String) -> Result {
        if current.isExactly(incoming) || incoming.isExactly(base) { return Result(text: current, conflicts: 0) }
        if current.isExactly(base) { return Result(text: incoming, conflicts: 0) }

        // Give every last line a newline so a line added after it can't be glued on. Put the final newline back the way
        // whichever side changed it left it.
        // By bytes: "\r\n" is one Character, so `hasSuffix("\n")` is false for it.
        func endsLine(_ s: String) -> Bool { s.utf8.last == UInt8(ascii: "\n") }
        func terminated(_ s: String) -> String { s.isEmpty || endsLine(s) ? s : s + "\n" }
        // Empty text says nothing about how the last line should end.
        func ending(_ s: String) -> Bool? { s.isEmpty ? nil : endsLine(s) }
        let endsO = ending(base), endsA = ending(current), endsB = ending(incoming)
        let finalNewline = if let endsB, let endsO, endsB != endsO { endsB } else { endsA ?? endsB ?? true }
        let o = lines(terminated(base)), a = lines(terminated(current)), b = lines(terminated(incoming))

        // Very large rewrites on both sides aren't worth the memory a line diff needs: keep current, report a conflict.
        guard Self.diffCost(o, a) <= Self.maxDiffCells, Self.diffCost(o, b) <= Self.maxDiffCells else {
            return Result(text: current, conflicts: 1)
        }
        let hunks = (diff(o, a).map { Hunk(side: .current, $0) } + diff(o, b).map { Hunk(side: .incoming, $0) })
            .sorted { ($0.change.oStart, $0.side.rawValue) < ($1.change.oStart, $1.side.rawValue) }

        var out: [Substring] = []
        var conflicts = 0
        var oPos = 0
        var i = 0
        while i < hunks.count {
            // Gather every hunk that overlaps this region of the base.
            var region = [hunks[i]]
            var regionEnd = hunks[i].change.oEnd
            var j = i + 1
            while j < hunks.count, overlaps(hunks[j], start: hunks[i].change.oStart, end: regionEnd, regionHasDeletes: region) {
                region.append(hunks[j])
                regionEnd = max(regionEnd, hunks[j].change.oEnd)
                j += 1
            }
            let regionStart = region.map(\.change.oStart).min()!
            out.append(contentsOf: o[oPos..<regionStart])

            let fromCurrent = region.filter { $0.side == .current }
            let fromIncoming = region.filter { $0.side == .incoming }
            if fromIncoming.isEmpty {
                out.append(contentsOf: apply(fromCurrent, to: o, start: regionStart, end: regionEnd, side: a))
            } else if fromCurrent.isEmpty {
                out.append(contentsOf: apply(fromIncoming, to: o, start: regionStart, end: regionEnd, side: b))
            } else {
                let textA = apply(fromCurrent, to: o, start: regionStart, end: regionEnd, side: a)
                let textB = apply(fromIncoming, to: o, start: regionStart, end: regionEnd, side: b)
                if textA.elementsEqual(textB, by: { $0.isExactly($1) }) {
                    out.append(contentsOf: textA)
                } else if regionStart == regionEnd {
                    // Both sides only inserted lines here. Keep both.
                    out.append(contentsOf: textA)
                    out.append(contentsOf: textB)
                } else {
                    conflicts += 1
                    out.append(contentsOf: textA)
                }
            }
            oPos = regionEnd
            i = j
        }
        out.append(contentsOf: o[oPos...])
        var text = out.joined()
        if !finalNewline, endsLine(text) { text.removeLast() }
        return Result(text: text, conflicts: conflicts)
    }

    static let maxDiffCells = 4_000_000

    /// Cells the diff table needs once the common prefix and suffix are trimmed.
    static func diffCost(_ o: [Substring], _ s: [Substring]) -> Int {
        var prefix = 0
        while prefix < o.count, prefix < s.count, o[prefix].isExactly(s[prefix]) { prefix += 1 }
        var suffix = 0
        while suffix < o.count - prefix, suffix < s.count - prefix, o[o.count - 1 - suffix].isExactly(s[s.count - 1 - suffix]) { suffix += 1 }
        return (o.count - prefix - suffix) * (s.count - prefix - suffix)
    }

    // MARK: - Diffing

    /// Runs of `old` and `new` that differ, in order; what's between them is the same. nil when they're too long to
    /// compare.
    public static func changes(from old: [Substring], to new: [Substring]) -> [(old: Range<Int>, new: Range<Int>)]? {
        guard diffCost(old, new) <= maxDiffCells else { return nil }
        return diff(old, new).map { ($0.oStart..<$0.oEnd, $0.sStart..<$0.sEnd) }
    }

    /// A change in base coordinates: base lines `oStart..<oEnd` became side lines `sStart..<sEnd`.
    struct Change: Equatable {
        let oStart: Int, oEnd: Int, sStart: Int, sEnd: Int
    }

    enum Side: Int { case current = 0, incoming = 1 }

    struct Hunk {
        let side: Side
        let change: Change
        init(side: Side, _ change: Change) { self.side = side; self.change = change }
    }

    /// Hunks overlap when their base ranges intersect. Two pure insertions at the same point also belong together,
    /// as does an insertion that touches the edge of a deletion.
    static func overlaps(_ h: Hunk, start: Int, end: Int, regionHasDeletes region: [Hunk]) -> Bool {
        let c = h.change
        if c.oStart < end { return true }
        if c.oStart == end {
            // Touching: join only if one of them is an insertion at this exact point.
            let isInsertion = c.oStart == c.oEnd
            let regionInsertsHere = region.contains { $0.change.oStart == end && $0.change.oEnd == end }
            return isInsertion && (regionInsertsHere || start == end) || (!isInsertion && regionInsertsHere)
        }
        return false
    }

    /// Applies one side's hunks to the base region `start..<end`, giving that side's text for the region.
    static func apply(_ hunks: [Hunk], to o: [Substring], start: Int, end: Int, side: [Substring]) -> [Substring] {
        var result: [Substring] = []
        var pos = start
        for h in hunks.sorted(by: { $0.change.oStart < $1.change.oStart }) {
            result.append(contentsOf: o[pos..<h.change.oStart])
            result.append(contentsOf: side[h.change.sStart..<h.change.sEnd])
            pos = h.change.oEnd
        }
        result.append(contentsOf: o[pos..<end])
        return result
    }

    /// Splits text into lines that keep their line endings, so joining them gives back the text exactly.
    public static func lines(_ s: String) -> [Substring] {
        var out: [Substring] = []
        var start = s.startIndex
        var i = s.startIndex
        while i < s.endIndex {
            let next = s.index(after: i)
            if s[i] == "\n" || s[i] == "\r\n" {
                out.append(s[start..<next])
                start = next
            }
            i = next
        }
        if start < s.endIndex { out.append(s[start...]) }
        return out
    }

    /// The changes from `o` to `s`, from a longest common subsequence of lines.
    static func diff(_ o: [Substring], _ s: [Substring]) -> [Change] {
        // Trim the common prefix and suffix; most edits are small.
        var prefix = 0
        while prefix < o.count, prefix < s.count, o[prefix].isExactly(s[prefix]) { prefix += 1 }
        var suffix = 0
        while suffix < o.count - prefix, suffix < s.count - prefix, o[o.count - 1 - suffix].isExactly(s[s.count - 1 - suffix]) { suffix += 1 }
        let oMid = Array(o[prefix..<(o.count - suffix)])
        let sMid = Array(s[prefix..<(s.count - suffix)])
        if oMid.isEmpty && sMid.isEmpty { return [] }

        let n = oMid.count, m = sMid.count
        // lcs[i][j] = length of the LCS of oMid[i...] and sMid[j...]
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lcs[i][j] = oMid[i].isExactly(sMid[j]) ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
                }
            }
        }
        var changes: [Change] = []
        var i = 0, j = 0
        var open: (Int, Int)? = nil
        func close() {
            if let (oi, sj) = open {
                changes.append(Change(oStart: prefix + oi, oEnd: prefix + i, sStart: prefix + sj, sEnd: prefix + j))
                open = nil
            }
        }
        while i < n || j < m {
            if i < n, j < m, oMid[i].isExactly(sMid[j]) {
                close()
                i += 1; j += 1
            } else {
                if open == nil { open = (i, j) }
                if j < m && (i == n || lcs[i][j + 1] >= lcs[i + 1][j]) { j += 1 } else { i += 1 }
            }
        }
        close()
        return changes
    }
}
