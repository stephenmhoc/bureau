import Foundation

/// Where there's ink on a page, coarsely: what tells whether two pictures are the same page, written on in between, when its
/// own id isn't known.
public struct ScanInk: Codable, Sendable, Equatable {
    /// Pixels to a square.
    public static let square = 16
    /// Squares in a row, and a bit for each square, row by row.
    public let width: Int
    public private(set) var bits: Data

    public init(width: Int, height: Int) { (self.width, bits) = (width, Data(count: (width * height + 7) / 8)) }
    public mutating func mark(_ x: Int, _ y: Int) { let i = y * width + x; bits[i / 8] |= 1 << (i % 8) }

    public var count: Int { bits.reduce(0) { $0 + $1.nonzeroBitCount } }
    public var isBlank: Bool { bits.allSatisfy { $0 == 0 } }

    /// How alike two pages are, from 0 to 1, or nil when they're different pages. Writing adds ink where there was none, so
    /// one of them has nearly all of the other's, and far more than any two pages with so much ink would share: one that's
    /// inked all over has every other's, and is like none.
    func likeness(_ other: ScanInk) -> Double? {
        guard width == other.width else { return nil }
        let a = count, b = other.count, both = zip(bits, other.bits).reduce(0) { $0 + ($1.0 & $1.1).nonzeroBitCount }
        // A dot or two could be on any page.
        guard min(a, b) >= 8, both * 4 >= min(a, b) * 3, both * min(bits.count, other.bits.count) * 8 >= 2 * a * b else { return nil }
        return Double(both) / Double(a + b - both)
    }
}
