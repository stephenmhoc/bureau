import Foundation

/// Unpacks deflated data (RFC 1951), without a library to install for it. Refuses what isn't, and never makes more than it's
/// told to expect.
struct Inflate {
    private let input: [UInt8]
    private var at: Int, bits = 0, count = 0
    private var out: [UInt8] = [], made = 0
    private let limit: Int

    /// - Returns: whether all of it was sound and `sink`, which gets the output a piece at a time, wanted it all.
    static func run(_ input: [UInt8], from start: Int = 0, limit: Int, _ sink: (ArraySlice<UInt8>) -> Bool) -> Bool {
        var i = Inflate(input: input, at: start, limit: limit)
        return i.blocks(sink)
    }

    private init(input: [UInt8], at: Int, limit: Int) {
        (self.input, self.at, self.limit) = (input, at, limit)
        out.reserveCapacity(1 << 17)
    }

    private mutating func take(_ n: Int) -> Int? {
        while count < n {
            guard at < input.count else { return nil }
            bits |= Int(input[at]) << count
            at += 1
            count += 8
        }
        defer { bits >>= n; count -= n }
        return bits & ((1 << n) - 1)
    }

    /// Codes of each length, and the symbols in the order of their codes.
    private struct Codes {
        var counts = [Int](repeating: 0, count: 16), symbols: [Int]
        init?(_ lengths: ArraySlice<Int>) {
            for l in lengths { counts[l] += 1 }
            var left = 1, starts = [Int](repeating: 0, count: 16)
            for l in 1...15 {
                left = left * 2 - counts[l]
                if left < 0 { return nil }
                if l < 15 { starts[l + 1] = starts[l] + counts[l] }
            }
            symbols = [Int](repeating: 0, count: lengths.count)
            for (s, l) in lengths.enumerated() where l > 0 { symbols[starts[l]] = s; starts[l] += 1 }
        }
    }

    private mutating func symbol(_ codes: Codes) -> Int? {
        var code = 0, first = 0, index = 0
        for l in 1...15 {
            guard let bit = take(1) else { return nil }
            code |= bit
            let n = codes.counts[l]
            if code - n < first { return codes.symbols[index + code - first] }
            index += n
            first = (first + n) << 1
            code <<= 1
        }
        return nil
    }

    private static let lengths = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthBits = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distances = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distanceBits = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
    private static let fixed = (Codes((0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 }[...])!, Codes([Int](repeating: 5, count: 30)[...])!)

    private mutating func blocks(_ sink: (ArraySlice<UInt8>) -> Bool) -> Bool {
        while true {
            guard let last = take(1), let kind = take(2) else { return false }
            switch kind {
            case 0:
                (bits, count) = (0, 0)
                guard at + 4 <= input.count else { return false }
                let n = Int(input[at]) | Int(input[at + 1]) << 8, not = Int(input[at + 2]) | Int(input[at + 3]) << 8
                at += 4
                guard n ^ not == 0xFFFF, at + n <= input.count, made + n <= limit else { return false }
                out += input[at..<at + n]
                (at, made) = (at + n, made + n)
                guard pass(on: sink) else { return false }
            case 1: guard codes(Self.fixed.0, Self.fixed.1, sink) else { return false }
            case 2:
                guard let a = take(5), let b = take(5), let c = take(4), a <= 29, b <= 29 else { return false }
                var lengths = [Int](repeating: 0, count: 19)
                for i in 0..<c + 4 { guard let l = take(3) else { return false }; lengths[Self.order[i]] = l }
                guard let short = Codes(lengths[...]) else { return false }
                var all: [Int] = []
                while all.count < a + 257 + b + 1 {
                    guard let s = symbol(short) else { return false }
                    if s < 16 { all.append(s); continue }
                    guard let extra = take(s == 16 ? 2 : s == 17 ? 3 : 7), s != 16 || !all.isEmpty else { return false }
                    all += [Int](repeating: s == 16 ? all.last! : 0, count: extra + (s == 18 ? 11 : 3))
                }
                guard all.count == a + 257 + b + 1, let l = Codes(all[..<(a + 257)]), let d = Codes(all[(a + 257)...]), codes(l, d, sink) else { return false }
            default: return false
            }
            if last == 1 { return out.isEmpty || sink(out[sent...]) }
        }
    }

    /// How much of `out` has been passed on: the rest of it is kept because what follows may refer to it.
    private var sent = 0

    private mutating func pass(on sink: (ArraySlice<UInt8>) -> Bool) -> Bool {
        guard out.count >= 1 << 16 else { return true }
        guard sink(out[sent...]) else { return false }
        out.removeFirst(out.count - 32768)
        sent = out.count
        return true
    }

    private mutating func codes(_ literals: Codes, _ distances: Codes, _ sink: (ArraySlice<UInt8>) -> Bool) -> Bool {
        while let s = symbol(literals) {
            if s == 256 { return pass(on: sink) }
            if s < 256 {
                guard made < limit else { return false }
                out.append(UInt8(s))
                made += 1
            } else {
                guard s - 257 < 29, let extra = take(Self.lengthBits[s - 257]), let d = symbol(distances), d < 30, let far = take(Self.distanceBits[d]) else { return false }
                let n = Self.lengths[s - 257] + extra, back = Self.distances[d] + far
                guard back <= out.count, made + n <= limit else { return false }
                for _ in 0..<n { out.append(out[out.count - back]) }
                made += n
            }
            if out.count >= 1 << 16 { guard pass(on: sink) else { return false } }
        }
        return false
    }
}
