import BureauCore
import Foundation

public extension Library {
    /// How many of a note's edits by agents, and of its versions set aside, I still have to look at: what the server counted, less
    /// what I've decided since and it hasn't heard of.
    func toReview(_ note: Note) -> (edits: Int, conflicts: Int) {
        // Deciding doesn't change the note here, so this is what tells a view to ask again.
        _ = loadedVersion
        guard note.unreviewed > 0 || note.conflicts > 0 else { return (0, 0) }
        var decided: Set<Int64> = []
        for op in (try? store.unconfirmed(for: note.ref)) ?? [] {
            if case .review(let id, _) = op.kind { decided.insert(id) }
        }
        // A copy has a negative number.
        let copies = decided.count { $0 < 0 }
        return (max(0, note.unreviewed - (decided.count - copies)), max(0, note.conflicts - copies))
    }
}

public extension NoteDiff {
    /// What a change did, to follow a name: "changed a line", "added 3 lines".
    var summary: String {
        // Blank lines come and go with the rest.
        let words = lines.filter { $0.kind != .same && !$0.text.allSatisfy(\.isWhitespace) }
        let new = words.count { $0.kind == .added }, old = words.count - new
        func count(_ n: Int, _ only: NoteDiff.Kind) -> String {
            let row = words.filter { $0.kind == only }.allSatisfy { if case .table = MarkdownLine($0.text).kind { true } else { false } }
            return row ? (n == 1 ? "a table row" : "\(n) table rows") : n == 1 ? "a line" : "\(n) lines"
        }
        if words.isEmpty { return isEmpty ? "changed nothing" : "changed the spacing" }
        if old == 0 { return "added \(count(new, .added))" }
        if new == 0 { return "removed \(count(old, .removed))" }
        return "changed \(count(max(new, old), new >= old ? .added : .removed))"
    }
}
