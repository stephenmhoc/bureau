import BureauEngine
import Crypto
import Foundation

/// Device tokens the server accepts. Only SHA-256 hashes are kept; tokens themselves never reach disk or logs.
///
/// Spike only: devices come from a JSON file or an environment variable, and every device sees everything.
/// Registration with setup codes and scopes comes in M1.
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

    let entries: [(name: String, hash: [UInt8])]

    public init(_ entries: [Entry]) throws {
        self.entries = try entries.map { e in
            guard let hash = Self.bytes(hex: e.tokenSHA256), hash.count == 32 else {
                throw ConfigError("device \(e.name): tokenSHA256 must be 64 hex characters")
            }
            return (e.name, hash)
        }
    }

    public init(json: Data) throws {
        try self.init(JSONDecoder().decode(File.self, from: json).devices)
    }

    public var count: Int { entries.count }

    /// Finds the device for a bearer token. Compares against every entry in constant time, so timing doesn't
    /// reveal how much of a hash matched or which entry did.
    public func principal(forToken token: String) -> Principal? {
        let presented = Array(SHA256.hash(data: Data(token.utf8)))
        var match: String?
        for entry in entries {
            var diff: UInt8 = 0
            for i in 0..<32 { diff |= entry.hash[i] ^ presented[i] }
            if diff == 0 && match == nil { match = entry.name }
        }
        return match.map { .device(name: $0, scope: .all) }
    }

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
