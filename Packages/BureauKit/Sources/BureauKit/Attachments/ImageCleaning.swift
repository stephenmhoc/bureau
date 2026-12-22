#if canImport(Darwin)
import Foundation

/// Takes everything but the picture out of an image file without compressing it again: camera, owner, serial numbers, times,
/// places, comments, embedded thumbnails, and whatever comes after the end. Only parts known to be needed to show it are
/// kept, among them its colour profile and which way up it is.
enum ImageCleaning {
    /// - Parameter orientation: as in EXIF, 1 to 8. It's said again in the smallest EXIF there can be, unless it's 1.
    /// - Returns: nil if the file isn't one of these or isn't put together as it should be.
    static func jpeg(_ data: Data, orientation: Int) -> Data? {
        let b = [UInt8](data)
        guard b.starts(with: [0xFF, 0xD8]) else { return nil }
        var head: [UInt8] = [], rest: [UInt8] = [], i = 2, hasScan = false, hasEnd = false, profile: [Int: [UInt8]] = [:]
        while i + 1 < b.count {
            guard b[i] == 0xFF else { return nil }
            let marker = b[i + 1]
            // Any number of FFs may come before one.
            if marker == 0xFF { i += 1; continue }
            if marker == 0xD9 { hasEnd = true; break }
            guard i + 3 < b.count else { return nil }
            let end = i + 2 + Int(b[i + 2]) << 8 + Int(b[i + 3])
            guard end >= i + 4, end <= b.count else { return nil }
            let body = b[(i + 4)..<end]
            switch marker {
            case 0xE0:
                // JFIF says how large it prints, and may end in a thumbnail.
                if body.starts(with: Array("JFIF\0".utf8)), body.count >= 14 { head += [0xFF, 0xE0, 0, 16] + body.prefix(12) + [0, 0] }
            // Then which part of the profile it is, and of how many.
            case 0xE2: if body.starts(with: Array("ICC_PROFILE\0".utf8)), body.count > 14 { profile[Int(body[body.startIndex + 12])] = Array(body.dropFirst(14)) }
            // How its colours are stored.
            case 0xEE: if body.starts(with: Array("Adobe".utf8)), body.count >= 12 { rest += [0xFF, 0xEE, 0, 14] + body.prefix(12) }
            case 0xE1, 0xE3...0xED, 0xEF, 0xFE: break
            // Frames, tables and scans.
            case 0xC0...0xCF, 0xDA...0xDF: rest += b[i..<end]
            default: return nil
            }
            i = end
            guard marker == 0xDA else { continue }
            hasScan = true
            let start = i
            // The scan goes on until a marker that isn't a restart or an FF that's part of it.
            while i < b.count, !(b[i] == 0xFF && i + 1 < b.count && b[i + 1] != 0 && b[i + 1] != 0xFF && !(0xD0...0xD7).contains(b[i + 1])) { i += 1 }
            rest += b[start..<i]
        }
        // Without an end, there's no telling the picture from what may come after it.
        guard hasScan, hasEnd else { return nil }
        if orientation != 1 {
            let exif = Array("Exif\0\0".utf8) + turned(orientation)
            head += [0xFF, 0xE1, 0, UInt8(exif.count + 2)] + exif
        }
        let colours = withoutDisplay(profile.sorted { $0.key < $1.key }.flatMap(\.value)), parts = stride(from: 0, to: colours.count, by: 65_519).map { colours[$0..<min($0 + 65_519, colours.count)] }
        guard parts.count < 256 else { return nil }
        for (n, part) in parts.enumerated() {
            head += [0xFF, 0xE2] + bigEndian(part.count + 16).suffix(2) + Array("ICC_PROFILE\0".utf8) + [UInt8(n + 1), UInt8(parts.count)] + part
        }
        return Data([0xFF, 0xD8] + head + rest + [0xFF, 0xD9])
    }

    static func png(_ data: Data, orientation: Int) -> Data? {
        let b = [UInt8](data), signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard b.starts(with: signature) else { return nil }
        let kept: Set<String> = ["IHDR", "PLTE", "IDAT", "IEND", "tRNS", "iCCP", "sRGB", "gAMA", "cHRM", "cICP", "mDCV", "cLLI", "sBIT", "bKGD", "pHYs", "acTL", "fcTL", "fdAT"]
        var out = signature, i = 8
        while i + 12 <= b.count {
            let length = b[i..<(i + 4)].reduce(0) { $0 << 8 + Int($1) }, end = i + 12 + length
            guard end <= b.count else { return nil }
            let name = String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self)
            if name == "IEND", length > 0 { return nil }
            if name == "iCCP" {
                guard let profile = profile(Array(b[(i + 8)..<(end - 4)])) else { return nil }
                out += profile
            }
            else if kept.contains(name) { out += b[i..<end] }
            // It can't be shown without one that starts with a capital, so what's this?
            else if b[i + 4] & 0x20 == 0 { return nil }
            if name == "IEND" { return Data(out) }
            if name == "IHDR", orientation != 1 {
                let exif = Array("eXIf".utf8) + turned(orientation)
                out += bigEndian(exif.count - 4) + exif + bigEndian(Int(crc(exif)))
            }
            i = end
        }
        return nil
    }

    static func gif(_ data: Data) -> Data? {
        let b = [UInt8](data)
        guard b.count > 13, b.starts(with: Array("GIF8".utf8)) else { return nil }
        func table(_ flags: UInt8) -> Int { flags & 0x80 == 0 ? 0 : 3 << (Int(flags & 7) + 1) }
        /// The end of the run of blocks that starts here.
        func blocks(_ start: Int) -> Int? {
            var i = start
            while i < b.count { if b[i] == 0 { return i + 1 }; i += Int(b[i]) + 1 }
            return nil
        }
        var i = 13 + table(b[10])
        guard i <= b.count else { return nil }
        var out = Array(b[..<i]), control: [UInt8] = [], hasImage = false
        while i < b.count, b[i] != 0x3B {
            // Some files have a stray empty block.
            if b[i] == 0 { i += 1 }
            else if b[i] == 0x2C {
                guard i + 10 < b.count, let end = blocks(i + 10 + table(b[i + 9]) + 1) else { return nil }
                out += control + b[i..<end]
                (control, hasImage, i) = ([], true, end)
            } else if b[i] == 0x21, i + 2 < b.count, let end = blocks(i + 2) {
                switch b[i + 1] {
                // How the next image is shown, and for how long.
                case 0xF9: control = b[i + 2] == 4 && i + 8 <= end ? b[i..<(i + 7)] + [0] : []
                case 0xFF where b[i + 2] == 11 && i + 14 < b.count:
                    let name = String(decoding: b[(i + 3)..<(i + 14)], as: UTF8.self)
                    // How many times it plays, and its colour profile.
                    if ["NETSCAPE2.0", "ANIMEXTS1.0"].contains(name), i + 18 <= end, b[i + 14] == 3, b[i + 15] == 1 { out += b[i..<(i + 18)] + [0] }
                    else if name == "ICCRGBG1012" {
                        var profile: [UInt8] = [], at = i + 14
                        while b[at] != 0 { profile += b[(at + 1)...(at + Int(b[at]))]; at += Int(b[at]) + 1 }
                        profile = withoutDisplay(profile)
                        out += b[i..<(i + 14)] + stride(from: 0, to: profile.count, by: 255).flatMap { [UInt8(min(255, profile.count - $0))] + profile[$0..<min($0 + 255, profile.count)] } + [0]
                    }
                // Words drawn over the picture, which no browser shows. The control before them is theirs.
                case 0x01: control = []
                default: break
                }
                i = end
            } else { return nil }
        }
        return hasImage ? Data(out + [0x3B]) : nil
    }

    static func webP(_ data: Data, orientation: Int) -> Data? {
        let b = [UInt8](data)
        guard b.count >= 12, b.starts(with: Array("RIFF".utf8)), b[8..<12].elementsEqual("WEBP".utf8) else { return nil }
        /// The chunks in a range that are among `kept`, each with an even length.
        func chunks(_ range: Range<Int>, _ kept: Set<String>) -> [(name: String, body: [UInt8])]? {
            var out: [(String, [UInt8])] = [], i = range.lowerBound
            while i + 8 <= range.upperBound {
                let length = b[(i + 4)..<(i + 8)].reversed().reduce(0) { $0 << 8 + Int($1) }, end = i + 8 + length
                guard end <= range.upperBound else { return nil }
                let name = String(decoding: b[i..<(i + 4)], as: UTF8.self)
                if name == "ANMF" {
                    // A frame: where it goes, then chunks of its own.
                    guard kept.contains(name), length >= 16, let inner = chunks((i + 24)..<end, ["ALPH", "VP8 ", "VP8L"]) else { return nil }
                    out.append((name, b[(i + 8)..<(i + 24)] + inner.flatMap(chunk)))
                } else if kept.contains(name) { out.append((name, name == "ICCP" ? withoutDisplay(Array(b[(i + 8)..<end])) : Array(b[(i + 8)..<end]))) }
                i = end + length % 2
            }
            return out
        }
        func chunk(_ name: String, _ body: [UInt8]) -> [UInt8] { Array(name.utf8) + bigEndian(body.count).reversed() + body + (body.count % 2 == 0 ? [] : [0]) }
        let size = b[4..<8].reversed().reduce(0) { $0 << 8 + Int($1) }
        guard size >= 4, var parts = chunks(12..<min(b.count, size + 8), ["VP8 ", "VP8L", "VP8X", "ALPH", "ANIM", "ANMF", "ICCP"]), !parts.isEmpty,
              parts.allSatisfy({ $0.name != "VP8X" || $0.body.count == 10 }), parts.allSatisfy({ $0.name != "ANIM" || $0.body.count == 6 }) else { return nil }
        if parts[0].name == "VP8X" {
            // It says which other parts there are: no EXIF (8) or XMP (4) now.
            parts[0].body[0] &= ~0x0C
            if orientation != 1 {
                parts[0].body[0] |= 0x08
                parts.append(("EXIF", turned(orientation)))
            }
        }
        let body = Array("WEBP".utf8) + parts.flatMap(chunk)
        return Data(Array("RIFF".utf8) + bigEndian(body.count).reversed() + body)
    }

    /// A colour profile without the make, model and serial number of the display it's for, which a Mac's screenshots have.
    /// Nothing, if it isn't one.
    static func withoutDisplay(_ profile: [UInt8]) -> [UInt8] {
        func number(_ i: Int) -> Int { profile[i..<(i + 4)].reduce(0) { $0 << 8 + Int($1) } }
        guard profile.count >= 132, profile[36..<40].elementsEqual("acsp".utf8) else { return [] }
        var out = profile
        for tag in 0..<min(number(128), (profile.count - 132) / 12) {
            let i = 132 + tag * 12, start = number(i + 4), end = start + number(i + 8)
            guard profile[i..<(i + 4)].elementsEqual("mmod".utf8), start >= 132, start + 8 <= end, end <= profile.count else { continue }
            out.replaceSubrange((start + 8)..<end, with: repeatElement(0, count: end - start - 8))
            // The profile's own checksum, which may be left out.
            out.replaceSubrange(84..<100, with: repeatElement(0, count: 16))
        }
        return out
    }

    /// The same for a PNG's, which is compressed. Nil if it can't be read. Its name, which can be a display's, isn't kept.
    private static func profile(_ body: [UInt8]) -> [UInt8]? {
        // A name, how it's compressed, and a zlib stream: two bytes, the data and a checksum.
        guard let name = body.firstIndex(of: 0), body.count > name + 8,
              let plain = try? NSData(data: Data(body[(name + 4)..<(body.count - 4)])).decompressed(using: .zlib) else { return nil }
        let new = withoutDisplay([UInt8](plain as Data))
        guard !new.isEmpty, let packed = try? NSData(data: Data(new)).compressed(using: .zlib) else { return nil }
        var (a, b) = (1, 0)
        for byte in new { a = (a + Int(byte)) % 65521; b = (b + a) % 65521 }
        let chunk = Array("iCCP".utf8) + Array("ICC\0\0".utf8) + [0x78, 0x9C] + [UInt8](packed as Data) + bigEndian(b << 16 | a)
        return bigEndian(chunk.count - 4) + chunk + bigEndian(Int(crc(chunk)))
    }

    /// EXIF with nothing but which way up the picture is.
    private static func turned(_ orientation: Int) -> [UInt8] {
        Array("MM\0*".utf8) + [0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, UInt8(clamping: orientation), 0, 0, 0, 0, 0, 0]
    }

    private static func bigEndian(_ n: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: n >> $0) } }

    /// As PNG has it.
    private static func crc(_ bytes: [UInt8]) -> UInt32 {
        ~bytes.reduce(~UInt32(0)) { crc, byte in (0..<8).reduce(crc ^ UInt32(byte)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }
    }
}
#endif
