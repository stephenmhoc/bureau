import Foundation

/// A hybrid logical clock timestamp: physical milliseconds, a counter for events in the same millisecond,
/// and the node that made it, which breaks exact ties.
///
/// Field conflicts are decided by comparing these, so an edit made offline on Monday can't overwrite one made on Wednesday,
/// whatever order they reach the server in.
public struct HLC: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    public let millis: UInt64
    public let counter: UInt32
    public let node: String

    public init(millis: UInt64, counter: UInt32, node: String) {
        self.millis = millis
        self.counter = counter
        self.node = node
    }

    public static let zero = HLC(millis: 0, counter: 0, node: "")

    public static func < (a: HLC, b: HLC) -> Bool {
        if a.millis != b.millis { return a.millis < b.millis }
        if a.counter != b.counter { return a.counter < b.counter }
        return a.node < b.node
    }

    /// Fixed-width text that sorts the same way the clock compares, for storage and the wire.
    public var description: String {
        let ms = String(millis, radix: 16)
        let c = String(counter, radix: 16)
        return String(repeating: "0", count: max(0, 12 - ms.count)) + ms + "-"
            + String(repeating: "0", count: max(0, 8 - c.count)) + c + "-" + node
    }

    public init?(_ string: String) {
        let parts = string.split(separator: "-", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let ms = UInt64(parts[0], radix: 16), let c = UInt32(parts[1], radix: 16) else { return nil }
        self.init(millis: ms, counter: c, node: String(parts[2]))
    }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let v = HLC(s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a clock: \(s)"))
        }
        self = v
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// Issues clocks for one node. Not thread-safe on its own; own it from one actor.
public struct HybridClock: Sendable {
    public let node: String
    public private(set) var last: HLC
    private let wallClock: @Sendable () -> UInt64

    public static let systemMillis: @Sendable () -> UInt64 = { UInt64(Date().timeIntervalSince1970 * 1000) }

    public init(node: String, last: HLC = .zero, wallClock: @escaping @Sendable () -> UInt64 = HybridClock.systemMillis) {
        self.node = node
        self.last = last
        self.wallClock = wallClock
    }

    /// A clock for a local event.
    public mutating func now() -> HLC {
        let wall = wallClock()
        if wall > last.millis {
            last = HLC(millis: wall, counter: 0, node: node)
        } else {
            last = Self.next(millis: last.millis, after: last.counter, node: node)
        }
        return last
    }

    /// The next clock after `counter` at `millis`. If the counter is exhausted, moves to the next millisecond rather than overflowing.
    public static func next(millis: UInt64, after counter: UInt32, node: String) -> HLC {
        counter == .max ? HLC(millis: millis + 1, counter: 0, node: node) : HLC(millis: millis, counter: counter + 1, node: node)
    }

    /// Clocks the server accepts: not more than this far ahead of its own time.
    public static let maxSkewMillis: UInt64 = 5 * 60 * 1000
    /// The furthest ahead of this device's time a clock from the server can be: it may be up to the skew ahead of the
    /// server's time, which is itself within the skew of this device's (the server refuses requests otherwise).
    public static let maxRemoteLeadMillis: UInt64 = 2 * maxSkewMillis

    /// Moves this clock past a clock seen from elsewhere, so later local events sort after it.
    public mutating func observe(_ remote: HLC) {
        let wall = wallClock()
        // A clock further ahead would drag this device's clock with it, and the server would refuse every change made
        // here until time caught up. One can only come from a time the server's own clock was wrong: ignore it.
        guard remote.millis <= wall &+ Self.maxRemoteLeadMillis else { return }
        let top = max(wall, last.millis, remote.millis)
        if top == last.millis && top == remote.millis {
            last = Self.next(millis: top, after: max(last.counter, remote.counter), node: node)
        } else if top == last.millis {
            last = Self.next(millis: top, after: last.counter, node: node)
        } else if top == remote.millis {
            last = Self.next(millis: top, after: remote.counter, node: node)
        } else {
            last = HLC(millis: top, counter: 0, node: node)
        }
    }
}
