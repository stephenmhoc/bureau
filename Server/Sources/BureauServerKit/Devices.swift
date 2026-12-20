import Crypto
import Foundation

/// The old `devices.json` (`{"devices":[{"name":…,"tokenSHA256":…}]}`). Devices now live in the database (see
/// `AuthStore`); entries here are imported once at start, so servers set up before registration keep working.
public struct DeviceRegistry: Sendable {
    public struct Entry: Codable, Sendable {
        public var name: String
        /// Lowercase hex SHA-256 of the token's UTF-8 bytes.
        public var tokenSHA256: String
        public init(name: String, tokenSHA256: String) { self.name = name; self.tokenSHA256 = tokenSHA256 }
    }

    public struct File: Codable, Sendable {
        public var devices: [Entry]
        public init(devices: [Entry]) { self.devices = devices }
    }

    public let entries: [Entry]

    public init(_ entries: [Entry] = []) throws {
        for e in entries {
            guard let hash = Self.bytes(hex: e.tokenSHA256), hash.count == 32 else {
                throw ConfigError("device \(e.name): tokenSHA256 must be 64 hex characters")
            }
        }
        self.entries = entries
    }

    public init(json: Data) throws {
        try self.init(JSONDecoder().decode(File.self, from: json).devices)
    }

    public var count: Int { entries.count }

    public static func hash(token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// A new random token: 32 bytes, base64url without padding, with a `bud_` prefix so it's recognisable.
    public static func newToken() -> String {
        var rng = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: 0...255, using: &rng) }
        let b64 = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "bud_" + b64
    }

    static func bytes(hex: String) -> [UInt8]? {
        let chars = Array(hex.lowercased().utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
        }
        return out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): c - UInt8(ascii: "a") + 10
        default: nil
        }
    }
}
