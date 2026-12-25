import Foundation

/// Edits a text by naming what to replace. Each `old` must be in the text exactly once, character for character, or
/// nothing is changed: an agent that misremembers a note can't damage it.
public struct TextEdit: Equatable, Sendable {
    public var old: String
    public var new: String
    public init(old: String, new: String) { (self.old, self.new) = (old, new) }

    public enum Failure: Error, Equatable {
        case empty(Int), missing(Int), repeated(Int), overlapping(Int, Int)

        /// Counts edits from 1.
        public var message: String {
            switch self {
            case .empty(let i): "Edit \(i): old_text is empty. Give the exact text to replace; to add text, replace a line with itself plus the addition."
            case .missing(let i): "Edit \(i): old_text isn't in the note. It must match exactly, including spaces and line breaks. Nothing was changed."
            case .repeated(let i): "Edit \(i): old_text is in the note more than once. Include more of the text around it. Nothing was changed."
            case .overlapping(let i, let j): "Edits \(i) and \(j) replace overlapping text. Make them one edit. Nothing was changed."
            }
        }
    }

    /// Every `old` is looked for in the text as it was, not as the edits before it left it.
    public static func apply(_ edits: [TextEdit], to text: String) throws(Failure) -> String {
        let bytes = Data(text.utf8)
        var found: [(range: Range<Int>, edit: Int)] = []
        for (i, e) in edits.enumerated() {
            let old = Data(e.old.utf8)
            guard !old.isEmpty else { throw .empty(i + 1) }
            guard let first = bytes.range(of: old) else { throw .missing(i + 1) }
            if bytes.range(of: old, in: (first.lowerBound + 1)..<bytes.count) != nil { throw .repeated(i + 1) }
            found.append((first, i))
        }
        found.sort { $0.range.lowerBound < $1.range.lowerBound }
        var out = Data(), at = 0
        for (k, f) in found.enumerated() {
            if k > 0, f.range.lowerBound < at { throw .overlapping(min(found[k - 1].edit, f.edit) + 1, max(found[k - 1].edit, f.edit) + 1) }
            out += bytes[at..<f.range.lowerBound]
            out += Data(edits[f.edit].new.utf8)
            at = f.range.upperBound
        }
        out += bytes[at...]
        return String(decoding: out, as: UTF8.self)
    }
}
