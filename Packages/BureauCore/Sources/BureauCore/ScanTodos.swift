import Crypto
import Foundation

/// The things to do on a handwritten page: the open checkboxes in its transcript.
public struct ScanTodo: Hashable, Sendable {
    public let title: String
    /// Its words in lowercase, without accents and punctuation: what makes two of them the same.
    public let words: String
    /// Made from the words, so it says which line it was without holding it.
    public let hash: String

    /// More than any page has. The rest of a longer one is left alone.
    static let most = 100
    static let longestTitle = 500

    public init?(_ text: some StringProtocol) {
        let title = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        words = Self.words(title)
        // Crossed out isn't to do.
        guard !words.isEmpty, !(title.hasPrefix("~~") && title.hasSuffix("~~")) else { return nil }
        self.title = String(title.prefix(Self.longestTitle))
        hash = String(Blob.hex(SHA256.hash(data: Data(words.utf8))).prefix(16))
    }

    public static func words(_ text: some StringProtocol) -> String {
        String(String(text).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).compactMap { c -> Character? in
            c.isLetter || c.isNumber ? c : "'’".contains(c) ? nil : " "
        }).split(separator: " ").joined(separator: " ")
    }

    /// Those in a transcript, each once.
    public static func open(in transcript: String) -> [ScanTodo] {
        var out: [ScanTodo] = [], seen: Set<String> = []
        for line in transcript.split(whereSeparator: \.isNewline) where out.count < most {
            guard let m = line.prefixMatch(of: /\s*(?:[-*+]|\d{1,4}[.)])\s+\[ \]\s+/), let item = ScanTodo(line[m.range.upperBound...]), seen.insert(item.hash).inserted else { continue }
            out.append(item)
        }
        return out
    }

    /// Whether this could be the other line read again, slightly differently.
    public func isLike(_ other: ScanTodo) -> Bool {
        // Enough to tell, and a page of long ones doesn't take long.
        let a = Array(words.unicodeScalars.prefix(200)), b = Array(other.words.unicodeScalars.prefix(200)), longer = max(a.count, b.count)
        // Many more letters than that apart, there's no need to look.
        guard abs(a.count - b.count) * 10 <= longer * 3 else { return false }
        var row = Array(0...b.count)
        for i in a.indices {
            var diagonal = row[0]
            row[0] = i + 1
            for j in b.indices {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (a[i] == b[j] ? 0 : 1))
                diagonal = above
            }
            // It only gets worse from here.
            guard row.min()! * 10 <= longer * 3 else { return false }
        }
        return row[b.count] * 10 <= longer * 3
    }
}
