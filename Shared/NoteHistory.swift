import Foundation

/// Undo for one open note. It's the editor's own rather than the text view's, because text also arrives from other
/// devices: Undo takes back only what I did here, and the system's undo, which replays ranges, would put my words in the
/// wrong place once lines above them had moved.
nonisolated struct NoteHistory {
    /// One replacement, in UTF-16 as the text view counts.
    struct Change: Equatable {
        var location: Int
        var removed: String
        var inserted: String

        var reversed: Change { Change(location: location, removed: inserted, inserted: removed) }
        /// Where a place in the text is after this change.
        func moved(_ p: Int) -> Int {
            let end = location + removed.utf16.count, new = inserted.utf16.count
            return p <= location ? p : p >= end ? p + new - removed.utf16.count : location + min(p - location, new)
        }
        var removedRange: NSRange { NSRange(location: location, length: removed.utf16.count) }

        /// The one replacement that turns a text into another, or nil when they're the same.
        init?(from old: String, to new: String) {
            let a = Array(old.utf16), b = Array(new.utf16)
            var start = 0
            let shorter = min(a.count, b.count)
            while start < shorter, a[start] == b[start] { start += 1 }
            guard start < a.count || start < b.count else { return nil }
            var end = 0
            while end < shorter - start, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
            // Not between the halves of one character.
            func isLow(_ c: UInt16) -> Bool { (0xDC00...0xDFFF).contains(c) }
            func isHigh(_ c: UInt16) -> Bool { (0xD800...0xDBFF).contains(c) }
            if start > 0, isHigh(a[start - 1]) { start -= 1 }
            if end > 0, isLow(a[a.count - end]) { end -= 1 }
            location = start
            removed = String(decoding: a[start..<(a.count - end)], as: UTF16.self)
            inserted = String(decoding: b[start..<(b.count - end)], as: UTF16.self)
        }

        init(location: Int, removed: String, inserted: String) {
            (self.location, self.removed, self.inserted) = (location, removed, inserted)
        }
    }

    struct Step: Equatable {
        /// In the order they were made.
        var changes: [Change]
        var name: String
        var before: NSRange
        var after: NSRange
        /// When it was last added to, to tell which came first of this and what the window can undo.
        var at: UInt64 = 0
        /// When it was taken back.
        var undone: UInt64 = 0
    }

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    private(set) var undos: [Step] = []
    private(set) var redos: [Step] = []
    /// Whether the next keystroke may join the last step.
    private var isOpen = false
    static let typing = "Typing"
    /// When the last step was made that can't be taken back any more. Nothing older should be undone in its place.
    private(set) var lost: UInt64 = 0
    /// When something new was last done. What was taken back before that can't be done again.
    private(set) var made: UInt64 = 0

    var canUndo: Bool { !undos.isEmpty }
    var canRedo: Bool { !redos.isEmpty }

    /// The next change is a step of its own: the cursor moved, or typing paused.
    mutating func close() { isOpen = false }

    mutating func record(_ changes: [Change], name: String = typing, before: NSRange, after: NSRange) {
        guard !changes.isEmpty else { return }
        redos = []
        made = Self.now()
        if name == Self.typing, isOpen, changes.count == 1, var last = undos.last, last.name == Self.typing, last.changes.count == 1,
           let joined = Self.join(last.changes[0], changes[0]) {
            // Typed and deleted again: there's nothing to take back.
            guard !joined.removed.isEmpty || !joined.inserted.isEmpty else {
                undos.removeLast()
                isOpen = false
                return
            }
            last.changes[0] = joined
            last.after = after
            last.at = Self.now()
            undos[undos.count - 1] = last
        } else {
            undos.append(Step(changes: changes, name: name, before: before, after: after, at: Self.now()))
            if undos.count > 500 { lost = max(lost, undos.removeFirst().at) }
        }
        // A new line starts a new step, so undoing a page of writing goes a paragraph at a time.
        isOpen = name == Self.typing && !(changes.last?.inserted.contains(where: \.isNewline) ?? false)
    }

    /// Two keystrokes as one change: letters one after another, or characters deleted one after another.
    private static func join(_ a: Change, _ b: Change) -> Change? {
        let end = a.location + a.inserted.utf16.count
        if b.removed.isEmpty, b.location == end { return Change(location: a.location, removed: a.removed, inserted: a.inserted + b.inserted) }
        guard b.inserted.isEmpty, NSMaxRange(b.removedRange) == end else { return nil }
        if a.inserted.hasSuffix(b.removed), !a.inserted.isEmpty {
            return Change(location: a.location, removed: a.removed, inserted: String(a.inserted.dropLast(b.removed.count)))
        }
        return a.inserted.isEmpty ? Change(location: b.location, removed: b.removed + a.removed, inserted: "") : nil
    }

    mutating func takeUndo() -> Step? {
        guard var step = undos.popLast() else { return nil }
        step.undone = Self.now()
        redos.append(step)
        isOpen = false
        return step
    }

    mutating func takeRedo() -> Step? {
        guard let step = redos.popLast() else { return nil }
        undos.append(step)
        isOpen = false
        return step
    }

    /// Text from elsewhere went in: moves every step to where its words are now. A step whose words were changed can't be
    /// taken back any more, nor can those before it, which were made on text that's gone.
    mutating func rebase(over remote: Change) {
        let was = undos
        undos = Self.rebase(undos, over: remote, undoing: true)
        if undos.count < was.count { lost = max(lost, was[was.count - undos.count - 1].at) }
        redos = Self.rebase(redos, over: remote, undoing: false)
        isOpen = false
    }

    private static func rebase(_ steps: [Step], over remote: Change, undoing: Bool) -> [Step] {
        var out = steps, at = remote.location
        let length = remote.removed.utf16.count, delta = remote.inserted.utf16.count - length
        func moved(_ r: NSRange) -> NSRange { at + length <= r.location ? NSRange(location: r.location + delta, length: r.length) : r }
        for i in out.indices.reversed() {
            if undoing { out[i].after = moved(out[i].after) } else { out[i].before = moved(out[i].before) }
            let order = Array(out[i].changes.indices)
            for j in undoing ? order.reversed() : order {
                let c = out[i].changes[j]
                // What's in the text now, and what's there once this change is taken back (or made again).
                let here = (undoing ? c.inserted : c.removed).utf16.count, there = (undoing ? c.removed : c.inserted).utf16.count
                if at + length <= c.location { out[i].changes[j].location += delta }
                else if at >= c.location + here { at += there - here }
                else { return Array(out[(i + 1)...]) }
            }
            if undoing { out[i].before = moved(out[i].before) } else { out[i].after = moved(out[i].after) }
        }
        return out
    }
}
