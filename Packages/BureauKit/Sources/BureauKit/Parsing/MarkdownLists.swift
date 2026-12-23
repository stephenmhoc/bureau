import Foundation

/// A line as lists see it: how far in it is, and its mark.
private struct ListLine {
    enum Kind { case blank, text, fence, table, item }
    var kind = Kind.text
    var start = 0
    /// Without its line ending, and with it.
    var contents = 0, end = 0
    /// The leading spaces and tabs, as characters and as columns.
    var lead = 0, width = 0
    /// Where a number's digits are.
    var digits: NSRange?
    var number = 0
    /// Whether it has a box, and it's ticked.
    var done: Bool?
    /// Columns from the mark to the words, which is how far in something under it has to be.
    var step = 2

    var isItem: Bool { kind == .item }
    var isBlank: Bool { kind == .blank }
    /// Ends every list before it.
    var isBarrier: Bool { !isBlank && !isItem && width < 2 }
    var length: Int { end - start }

    init(_ s: NSString, at location: Int) {
        s.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: min(location, s.length), length: 0))
        var i = start
        func at(_ i: Int) -> unichar { i < contents ? s.character(at: i) : 0 }
        func isSpace(_ i: Int) -> Bool { at(i) == 32 || at(i) == 9 }
        while isSpace(i) { width += at(i) == 9 ? 4 : 1; i += 1 }
        lead = i - start
        guard i < contents else { kind = .blank; return }
        switch at(i) {
        case 96 where at(i + 1) == 96 && at(i + 2) == 96, 126 where at(i + 1) == 126 && at(i + 2) == 126: kind = .fence
        case 124: kind = .table
        case 42 where isSpace(i + 1), 43 where isSpace(i + 1), 45 where isSpace(i + 1):
            // `- - -` is a line across, not a list.
            if at(i + 2) == at(i), case .rule = MarkdownLine(s.substring(with: NSRange(location: start, length: contents - start))).kind { break }
            kind = .item
            if at(i + 2) == 91, at(i + 4) == 93, isSpace(i + 5) { done = at(i + 3) == 32 ? false : at(i + 3) == 120 || at(i + 3) == 88 ? true : nil }
        case 48...57:
            var j = i
            while (48...57).contains(at(j)), j - i < 10 { number = number * 10 + Int(at(j)) - 48; j += 1 }
            guard j - i < 10, at(j) == 46 || at(j) == 41, isSpace(j + 1) else { break }
            kind = .item
            digits = NSRange(location: i, length: j - i)
            step = j - i + 2
            if at(j + 2) == 91, at(j + 4) == 93, isSpace(j + 5) { done = at(j + 3) == 32 ? false : at(j + 3) == 120 || at(j + 3) == 88 ? true : nil }
        default: break
        }
    }

    /// Side by side in a list: a stray space doesn't make it another level.
    func isLevel(with other: ListLine) -> Bool { abs(width - other.width) < 2 }
}

/// Lists: their numbers, their levels, and moving their items about.
extension MarkdownEditing {
    /// The lines of whatever lists a place is in or beside, up to unindented text on each side.
    private static func listLines(_ s: NSString, around r: NSRange) -> [ListLine] {
        var first = ListLine(s, at: r.location)
        while first.start > 0 {
            let above = ListLine(s, at: first.start - 1)
            if above.isBarrier { break }
            first = above
        }
        var out = [first]
        while let last = out.last, last.end > last.contents {
            let next = ListLine(s, at: last.end)
            if next.isBarrier, next.start > NSMaxRange(r) { break }
            out.append(next)
            if next.end == next.start { break }
        }
        return out
    }

    // MARK: Numbers

    /// A numbered item and where it stands in its list.
    private struct Numbered {
        var line: ListLine
        var isFirst: Bool
        /// Which list it's in.
        var list: Int
    }

    /// - Parameter goesOn: whether an item after a blank line belongs to the list before it, whose last number is given.
    private static func numbered(_ lines: [ListLine], in s: NSString, goesOn: (ListLine, Int) -> Bool) -> [Numbered] {
        var out: [Numbered] = [], open: [(line: ListLine, list: Int?)] = [], lists = 0, code = lines.first.flatMap { MarkdownFence.open(s, at: $0.start) }, afterBlank = false
        for l in lines {
            if l.kind == .fence { code = MarkdownFence(s.substring(with: NSRange(location: l.start, length: l.contents - l.start)))?.after(code) ?? code }
            if l.isBlank { afterBlank = true; continue }
            defer { afterBlank = false }
            if code != nil || !l.isItem {
                while let last = open.last, last.line.width + 2 > l.width { open.removeLast() }
                continue
            }
            while let last = open.last, last.line.width - l.width >= 2 { open.removeLast() }
            let beside = open.last.flatMap { $0.line.isLevel(with: l) ? $0 : nil }
            if beside != nil { open.removeLast() }
            guard l.digits != nil else { open.append((l, nil)); continue }
            if let beside, let list = beside.list, !afterBlank || goesOn(l, beside.line.number) {
                out.append(Numbered(line: l, isFirst: false, list: list))
                open.append((l, list))
            } else {
                lists += 1
                out.append(Numbered(line: l, isFirst: true, list: lists))
                open.append((l, lists))
            }
        }
        return out
    }

    /// The edits, last first, that put a note's numbered lists back in order after a change to it: each keeps the number it
    /// starts with, and only lines whose number is wrong are touched, with what's under them when it has to move over.
    ///
    /// Typing a number by hand is left alone, as is anything else that adds, removes or moves no line.
    /// - Parameters:
    ///   - change: what was replaced in `old`.
    ///   - length: how long what's there in `new` is.
    ///   - isCommand: whether a command did it, such as Indent, rather than typing or a paste.
    ///   - isPaste: whether it was pasted. A list that comes with it keeps the numbers it came with.
    public static func renumbering(from old: String, to new: String, change: NSRange, length: Int, isCommand: Bool, isPaste: Bool = false) -> [TextEdit] {
        let a = old as NSString, b = new as NSString, delta = b.length - a.length
        guard NSMaxRange(change) <= a.length, change.location + length <= b.length else { return [] }
        func hasBreak(_ s: NSString, _ r: NSRange) -> Bool { s.rangeOfCharacter(from: .newlines, options: .literal, range: r).location != NSNotFound }
        guard isCommand || hasBreak(a, change) || hasBreak(b, NSRange(location: change.location, length: length)) else { return [] }
        // The change as whole lines: `from` up to `oldEnd` became `from` up to `newEnd`.
        let from = min(ListLine(b, at: change.location).start, ListLine(a, at: change.location).start)
        var oldEnd = NSMaxRange(change)
        while oldEnd > from, oldEnd + delta > from, a.character(at: oldEnd - 1) == b.character(at: oldEnd + delta - 1) { oldEnd -= 1 }
        while oldEnd < a.length, !(startsLine(a, oldEnd) && startsLine(b, oldEnd + delta)) { oldEnd += 1 }
        let newEnd = oldEnd + delta

        let lines = listLines(b, around: NSRange(location: from, length: newEnd - from))
        guard lines.contains(where: { $0.digits != nil }) else { return [] }
        let before = listLines(a, around: NSRange(location: from, length: oldEnd - from))
        func isTouched(_ l: ListLine, _ end: Int) -> Bool { l.start >= from && l.start < end }
        let touched = lines.filter { isTouched($0, newEnd) }, replaced = before.filter { isTouched($0, oldEnd) }
        // What changed no marks, such as Bold, isn't about lists.
        if touched.count == replaced.count, zip(touched, replaced).allSatisfy({ $0.kind == $1.kind && $0.width == $1.width && $0.digits?.length == $1.digits?.length && $0.number == $1.number }) { return [] }

        let was = numbered(before, in: a) { $0.number == $1 + 1 }
        let known = Dictionary(uniqueKeysWithValues: was.map { ($0.line.start, $0) })
        /// The same line before the change, if it's one that was left alone.
        func earlier(_ l: ListLine) -> Numbered? { l.start < from ? known[l.start] : l.start >= newEnd ? known[l.start - delta] : nil }
        // Which items went on from the one before, though a blank line is between.
        var wentOn = Set<Int>()
        for n in was where !n.isFirst { wentOn.insert(n.line.start) }
        let now = numbered(lines, in: b) { l, last in
            l.start < from ? wentOn.contains(l.start) : l.start >= newEnd ? wentOn.contains(l.start - delta) : l.number == last + 1
        }

        // A list that has just the items it had is as whoever wrote it wants it, `1. 1. 1.` and all.
        let sizes = Dictionary(grouping: was, by: \.list).mapValues(\.count)
        let same = Set(Dictionary(grouping: now, by: \.list).filter { _, items in
            let old = items.map { earlier($0.line)?.list }
            return old[0].map { list in old.allSatisfy { $0 == list } && sizes[list] == old.count } ?? false
        }.keys)

        var next: [Int: Int] = [:], wrong: [Int: Int] = [:], pasted = Set<Int>()
        for (i, n) in now.enumerated() where !same.contains(n.list) {
            let number: Int
            if isPaste, n.isFirst, isTouched(n.line, newEnd) { pasted.insert(n.list) }
            if pasted.contains(n.list), isTouched(n.line, newEnd) { number = n.line.number }
            else if !n.isFirst { number = next[n.list] ?? n.line.number } else {
                let mine = earlier(n.line)
                let gone = was.first { $0.isFirst && isTouched($0.line, oldEnd) && $0.line.isLevel(with: n.line) }
                let pushed = now[(i + 1)...].lazy.filter { $0.list == n.list }.compactMap { earlier($0.line) }.first { $0.isFirst }
                if let mine { number = mine.isFirst ? mine.line.number : gone?.line.number ?? n.line.number }
                else if isCommand { number = gone?.line.number ?? pushed?.line.number ?? 1 }
                else { number = pushed?.line.number ?? n.line.number }
            }
            next[n.list] = min(number + 1, 999_999_999)
            if number != n.line.number { wrong[n.line.start] = number }
        }
        guard !wrong.isEmpty else { return [] }

        var out: [TextEdit] = [], shifts: [(line: ListLine, by: Int)] = []
        for l in lines where !l.isBlank {
            while let last = shifts.last, l.width < last.line.width + last.line.step { shifts.removeLast() }
            let by = shifts.reduce(0) { $0 + $1.by }
            // Spaces only: a tab is wide enough for any number.
            if by > 0, l.lead == 0 || b.character(at: l.start) != 9 { out.append(TextEdit(NSRange(location: l.start, length: 0), String(repeating: " ", count: by))) }
            else if by < 0 {
                var spaces = 0
                while spaces < min(-by, l.lead), b.character(at: l.start + spaces) == 32 { spaces += 1 }
                if spaces > 0 { out.append(TextEdit(NSRange(location: l.start, length: spaces), "")) }
            }
            if let number = wrong[l.start], let digits = l.digits {
                out.append(TextEdit(digits, "\(number)"))
                shifts.append((l, "\(number)".utf16.count - digits.length))
            }
        }
        return out.reversed()
    }

    private static func startsLine(_ s: NSString, _ i: Int) -> Bool {
        guard i > 0 else { return true }
        let c = s.character(at: i - 1)
        return c == 10 || c == 0x2028 || c == 0x2029 || c == 0x85 || c == 13 && !(i < s.length && s.character(at: i) == 10)
    }

    // MARK: Levels

    /// Tab and ⇧Tab move list items in and out, with what's under them. An item goes in as far as the one above it needs, so it's
    /// really under it, and one with nothing above to go under stays.
    public static func indent(_ text: String, _ selection: NSRange, by levels: Int) -> TextEdit? {
        let s = text as NSString
        guard levels != 0, !isInCode(text, at: selection.location) else { return nil }
        let all = listLines(s, around: selection)
        guard let i = all.lastIndex(where: { $0.start <= selection.location }), let first = all[i...].firstIndex(where: { $0.isItem && ($0.start <= selection.location || $0.start < NSMaxRange(selection)) }) else { return nil }
        let line = all[first], above = all[..<first].reversed().filter(\.isItem)
        var add = "", drop = 0
        if levels > 0 {
            guard let k = above.firstIndex(where: { $0.width < line.width + 2 }), above[k].isLevel(with: line) else { return nil }
            let parent = above[k], own = s.substring(with: NSRange(location: line.start, length: line.lead))
            // Beside what's under it already, or else just far enough.
            if let child = above[..<k].last {
                let lead = s.substring(with: NSRange(location: child.start, length: child.lead))
                add = lead.hasSuffix(own) ? String(lead.dropLast(own.count)) : String(repeating: " ", count: max(1, child.width - line.width))
            } else {
                add = own.contains("\t") ? "\t" : String(repeating: " ", count: max(1, parent.width + parent.step - line.width))
            }
        } else {
            guard line.width > 0 else { return nil }
            drop = line.width - (above.first { $0.width <= line.width - 2 }?.width ?? 0)
        }
        var change: [Int: (Int, String)] = [:], root = line
        for l in all[first...] {
            if l.start > selection.location, l.start >= NSMaxRange(selection) {
                // What's under the last of them comes along.
                if !l.isBlank, l.width < root.width + 2 { break }
            } else if l.isItem, l.width < root.width + 2 { root = l }
            guard l.isItem || !l.isBlank && l.width >= root.width + 2 else { continue }
            if levels > 0 { change[l.start] = (0, add); continue }
            var n = 0, columns = 0
            while n < l.lead, columns < drop { columns += s.character(at: l.start + n) == 9 ? 4 : 1; n += 1 }
            if n > 0 { change[l.start] = (n, "") }
        }
        guard let last = change.keys.max() else { return nil }
        return rewrite(s, lines(s, in: NSRange(location: line.start, length: last - line.start + 1)), selection) { change[$0.range.location].map { (drop: $0.0, add: $0.1) } }
    }

    // MARK: Ticking

    /// The items in the list a selection is in, or in all of those it touches. A blank line is between two lists.
    private static func list(_ s: NSString, _ selection: NSRange) -> [ListLine] {
        let all = listLines(s, around: selection)
        func isIn(_ l: ListLine) -> Bool { l.start <= NSMaxRange(selection) && l.contents >= selection.location }
        guard var from = all.firstIndex(where: isIn), var to = all.lastIndex(where: isIn) else { return [] }
        while from > 0, !all[from].isBlank, !all[from - 1].isBlank, !all[from - 1].isBarrier { from -= 1 }
        while to + 1 < all.count, !all[to].isBlank, !all[to + 1].isBlank, !all[to + 1].isBarrier { to += 1 }
        return Array(all[from...to])
    }

    private static func box(_ s: NSString, _ l: ListLine) -> NSRange {
        NSRange(location: s.range(of: "[", range: NSRange(location: l.start, length: l.contents - l.start)).location + 1, length: 1)
    }

    /// Several replacements in different places as one, first to last.
    static func joined(_ edits: [TextEdit], in s: NSString, selection: NSRange?) -> TextEdit? {
        let edits = edits.filter { s.substring(with: $0.range) != $0.text }
        guard let first = edits.first, let last = edits.last else { return nil }
        let whole = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        var out = "", at = whole.location
        for e in edits {
            out += s.substring(with: NSRange(location: at, length: e.range.location - at)) + e.text
            at = NSMaxRange(e.range)
        }
        return TextEdit(whole, out, selection: selection)
    }

    private static func setDone(_ done: Bool, _ items: [ListLine], _ s: NSString, _ selection: NSRange) -> TextEdit? {
        joined(items.filter { $0.done == !done }.map { TextEdit(box(s, $0), done ? "x" : " ") }, in: s, selection: selection)
    }

    /// ⇧⌘U: ticks the selected items, or unticks them when they all are.
    public static func tick(_ text: String, _ selection: NSRange) -> TextEdit? {
        guard !isInCode(text, at: selection.location) else { return nil }
        let s = text as NSString, items = lines(s, in: selection).map { ListLine(s, at: $0.range.location) }.filter { $0.done != nil }
        return setDone(items.contains { $0.done == false }, items, s, selection)
    }

    /// Ticks or unticks everything in the list.
    public static func tickAll(_ done: Bool, _ text: String, _ selection: NSRange) -> TextEdit? {
        guard !isInCode(text, at: selection.location) else { return nil }
        let s = text as NSString
        return setDone(done, list(s, selection), s, selection)
    }

    /// Puts the ticked items after the others, each with what's under it, and otherwise in the order they were. Items under
    /// another stay under it.
    public static func moveTickedDown(_ text: String, _ selection: NSRange) -> TextEdit? {
        guard !isInCode(text, at: selection.location) else { return nil }
        let s = text as NSString, all = list(s, selection)
        guard all.contains(where: { $0.done == true }) else { return nil }
        func sorted(_ part: ArraySlice<ListLine>) -> [ListLine] {
            guard let first = part.first(where: \.isItem), let start = part.firstIndex(where: \.isItem) else { return Array(part) }
            var out = Array(part[..<start]), open: [[ListLine]] = [], done: [[ListLine]] = [], i = start
            while i < part.endIndex {
                var end = i + 1
                while end < part.endIndex, !part[end].isItem || part[end].width >= first.width + 2 { end += 1 }
                let item = [part[i]] + sorted(part[(i + 1)..<end])
                if part[i].done == true { done.append(item) } else { open.append(item) }
                i = end
            }
            out += (open + done).flatMap(\.self)
            return out
        }
        return reordered(s, all, sorted(all[...]), selection)
    }

    // MARK: Moving

    /// ⌃⌘↑ and ⌃⌘↓: the selected lines go past the one above or below. A list item takes what's under it and goes past a whole
    /// item, and a table or a code block moves, and is passed, in one piece.
    public static func move(_ text: String, _ selection: NSRange, up: Bool) -> TextEdit? {
        let s = text as NSString
        guard s.length > 0 else { return nil }
        let touched = lines(s, in: selection)
        guard let top = touched.first, let bottom = touched.last else { return nil }
        let blocks = MarkdownFence.blocks(s), code = blocks.map(\.range)
        /// Everything that goes with a line, looking up from it or down.
        func piece(_ at: Int, up: Bool, beside: ListLine?) -> NSRange {
            if let c = code.first(where: { NSLocationInRange(at, $0) }) { return c }
            let l = ListLine(s, at: at)
            var from = l, to = l
            if l.kind == .table {
                while from.start > 0, case let p = ListLine(s, at: from.start - 1), p.kind == .table { from = p }
                while to.end > to.contents, to.end < s.length, case let n = ListLine(s, at: to.end), n.kind == .table { to = n }
            } else if up, let beside, beside.isItem, l.width >= beside.width + 2 {
                // From the end of what's under an item up to the item.
                while from.start > 0, from.width >= beside.width + 2, case let p = ListLine(s, at: from.start - 1), !p.isBlank, !p.isBarrier { from = p }
            } else if !up, l.isItem {
                while to.end > to.contents, to.end < s.length, case let n = ListLine(s, at: to.end), !n.isBlank, n.width >= l.width + 2 { to = n }
            }
            // A code block under an item goes whole, wherever it ends.
            let lines = NSRange(location: from.start, length: to.end - from.start)
            return code.reduce(lines) { NSIntersectionRange(lines, $1).length > 0 ? NSUnionRange($0, $1) : $0 }
        }
        // Lines inside a code block move within it.
        let inside = blocks.first { top.range.location > $0.range.location && NSLocationInRange(bottom.range.location, $0.range) && !($0.isClosed && NSMaxRange(s.lineRange(for: bottom.range)) == NSMaxRange($0.range)) }
        var mine: NSRange, other: NSRange
        if let inside {
            mine = s.lineRange(for: NSUnionRange(top.range, bottom.range))
            guard up ? mine.location > inside.range.location : NSMaxRange(mine) < NSMaxRange(inside.range) else { return nil }
            other = s.lineRange(for: NSRange(location: up ? mine.location - 1 : NSMaxRange(mine), length: 0))
            guard other.location != inside.range.location, !(inside.isClosed && NSMaxRange(other) == NSMaxRange(inside.range)) else { return nil }
        } else {
            mine = NSUnionRange(piece(top.range.location, up: false, beside: nil), piece(bottom.range.location, up: false, beside: nil))
            let first = ListLine(s, at: mine.location)
            if up {
                guard mine.location > 0 else { return nil }
                other = piece(mine.location - 1, up: true, beside: first)
            } else {
                guard NSMaxRange(mine) < s.length else { return nil }
                other = piece(NSMaxRange(mine), up: false, beside: nil)
            }
            guard NSIntersectionRange(mine, other).length == 0 else { return nil }
        }
        func split(_ r: NSRange) -> [ListLine] {
            var out: [ListLine] = [], at = r.location
            while at < NSMaxRange(r) { let l = ListLine(s, at: at); out.append(l); at = l.end }
            return out
        }
        let a = split(up ? other : mine), b = split(up ? mine : other)
        return reordered(s, a + b, b + a, selection)
    }

    /// The same lines in another order, the selection staying on its words. The last keeps being without an ending, if it was.
    private static func reordered(_ s: NSString, _ old: [ListLine], _ new: [ListLine], _ selection: NSRange) -> TextEdit? {
        guard let first = old.first, let last = old.last, old.map(\.start) != new.map(\.start) else { return nil }
        let ending = old.first { $0.end > $0.contents }.map { s.substring(with: NSRange(location: $0.contents, length: $0.end - $0.contents)) } ?? "\n"
        // A selection of whole lines ends at the start of the next, which may go somewhere else.
        var to = NSMaxRange(selection)
        if to > selection.location, let l = old.first(where: { $0.end == to && $0.end > $0.contents }) { to = max(selection.location, l.contents) }
        var out = "", start: Int?, end: Int?
        for (i, l) in new.enumerated() {
            let at = first.start + out.utf16.count
            if (l.start...l.contents).contains(selection.location) { start = at + selection.location - l.start }
            if (l.start...l.contents).contains(to) { end = at + to - l.start }
            out += s.substring(with: NSRange(location: l.start, length: l.contents - l.start))
            if i < new.count - 1 || last.end > last.contents { out += l.end > l.contents ? s.substring(with: NSRange(location: l.contents, length: l.end - l.contents)) : ending }
        }
        let whole = NSRange(location: first.start, length: last.end - first.start), a = start ?? whole.location, b = end ?? a
        return TextEdit(whole, out, selection: NSRange(location: min(a, b), length: abs(b - a)))
    }
}
