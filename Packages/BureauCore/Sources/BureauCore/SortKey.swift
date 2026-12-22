/// Fractional sort keys: strings that sort between their neighbours, so reordering changes one record.
///
/// A key at the end counts up instead of halving the space left, so a list that only grows keeps short keys: `V`, `V1`,
/// `V2` … `Vz`, `W1` … `z`, `z01`, about 1,900 at two digits and 3,800 more for each digit after that.
///
/// Two devices inserting into the same gap at the same time produce the same key. That's allowed:
/// lists order by `(sortKey, id)`, so ties still sort the same way everywhere.
public enum SortKey {
    static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    static let index: [Character: Int] = Dictionary(uniqueKeysWithValues: digits.enumerated().map { ($1, $0) })

    public enum Failure: Error, Equatable { case notOrdered, invalidKey(String) }

    /// A key strictly between `a` and `b`. `nil` means the start or the end of the list.
    public static func between(_ a: String?, _ b: String?) throws -> String {
        let lo = a ?? ""
        if let a { try validate(a) }
        if let b { try validate(b) }
        if let b, lo >= b { throw Failure.notOrdered }
        if let a, b == nil { return increment(Array(a)) }
        return midpoint(Array(lo), b.map(Array.init))
    }

    /// `count` keys in order, all after `a` and before `b`.
    public static func keys(_ count: Int, after a: String?, before b: String?) throws -> [String] {
        var out: [String] = []
        var previous = a
        for _ in 0..<count {
            let k = try between(previous, b)
            out.append(k)
            previous = k
        }
        return out
    }

    public static func isValid(_ key: String) -> Bool { (try? validate(key)) != nil }

    static func validate(_ key: String) throws {
        guard !key.isEmpty, key.last != "0", key.allSatisfy({ index[$0] != nil }) else {
            throw Failure.invalidKey(key)
        }
    }

    /// A short key after `a`: adds one to the two digits that follow its leading `z`s, and drops the rest.
    private static func increment(_ a: [Character]) -> String {
        let full = a.prefix { $0 == digits.last }
        let rest = a.dropFirst(full.count).prefix(2).map { index[$0]! } + [0, 0]
        let next = rest[1] + 1 < digits.count ? [rest[0], rest[1] + 1] : [rest[0] + 1, 1]   // no key ends in 0
        return String(full) + String(next.map { digits[$0] })
    }

    private static func midpoint(_ a: [Character], _ b: [Character]?) -> String {
        if let b {
            var n = 0
            while n < b.count && (n < a.count ? a[n] : "0") == b[n] { n += 1 }
            if n > 0 {
                return String(b[0..<n]) + midpoint(Array(a.dropFirst(n)), Array(b.dropFirst(n)))
            }
        }
        let digitA = a.first.map { index[$0]! } ?? 0
        let digitB = b?.first.map { index[$0]! } ?? digits.count
        if digitB - digitA > 1 {
            return String(digits[(digitA + digitB + 1) / 2])
        }
        if let b, b.count > 1 {
            return String(b[0])
        }
        return String(digits[digitA]) + midpoint(Array(a.dropFirst()), nil)
    }
}
