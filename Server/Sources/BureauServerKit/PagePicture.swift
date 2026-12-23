import BureauEngine
import Foundation

/// What needs knowing of a page's picture, which is a PNG.
enum PagePicture {
    /// The size of a whole PNG, or nil for anything else.
    static func size(_ data: Data) -> (width: Int, height: Int)? {
        let b = [UInt8](data.prefix(24)), end: [UInt8] = [0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]
        guard data.count > 57, b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]), data.suffix(12).elementsEqual(end) else { return nil }
        let size = (width: number(b, 16), height: number(b, 20))
        // A device has to unpack it. A page that scrolls is long.
        guard (1...8192).contains(size.width), (1...40_000).contains(size.height), size.width * size.height <= 100_000_000 else { return nil }
        return size
    }

    private static func number(_ b: [UInt8], _ i: Int) -> Int { b[i..<i + 4].reduce(0) { $0 << 8 | Int($1) } }

    /// Where it isn't white. nil for a kind of PNG the job doesn't make. A row at a time, since unpacked it's large.
    static func ink(_ data: Data) -> ScanInk? {
        guard let (width, height) = size(data) else { return nil }
        let b = [UInt8](data)
        guard b[24] == 8, let channels = [0: 1, 2: 3, 4: 2, 6: 4][b[25]], b[28] == 0 else { return nil }
        var packed: [UInt8] = [], i = 8
        while i + 12 <= b.count {
            let n = number(b, i)
            guard n <= b.count - i - 12 else { return nil }
            if b[i + 4..<i + 8].elementsEqual("IDAT".utf8) { packed += b[i + 8..<i + 8 + n] }
            i += 12 + n
        }
        guard packed.count > 2, packed[0] & 0x0F == 8, packed[1] & 0x20 == 0 else { return nil }
        let side = ScanInk.square, colours = channels < 3 ? 1 : 3, line = width * channels
        var ink = ScanInk(width: (width + side - 1) / side, height: (height + side - 1) / side)
        var last = [UInt8](repeating: 0, count: line), row = last, filter: UInt8 = 0, x = -1, y = 0, isSound = true
        let isWhole = Inflate.run(packed, from: 2, limit: (line + 1) * height) { piece in
            for byte in piece {
                if x < 0 { filter = byte; x = 0; if filter > 4 { isSound = false; return false }; continue }
                let a = x >= channels ? Int(row[x - channels]) : 0, up = Int(last[x]), c = x >= channels ? Int(last[x - channels]) : 0
                let guess: Int = switch filter {
                case 1: a
                case 2: up
                case 3: (a + up) / 2
                case 4:
                    { let p = a + up - c, pa = abs(p - a), pb = abs(p - up), pc = abs(p - c); return pa <= pb && pa <= pc ? a : pb <= pc ? up : c }()
                default: 0
                }
                let value = byte &+ UInt8(truncatingIfNeeded: guess)
                row[x] = value
                if value < 200, x % channels < colours { ink.mark(x / channels / side, y / side) }
                x += 1
                if x == line { swap(&row, &last); (x, y) = (-1, y + 1) }
            }
            return true
        }
        return isWhole && isSound && y == height ? ink : nil
    }
}
