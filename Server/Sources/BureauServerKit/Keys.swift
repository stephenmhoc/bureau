import BureauCore
import Crypto
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The server's X25519 keys by key id: the current one, which `/key-config` announces, and optionally the previous
/// one, still accepted while devices move over. Held as raw bytes because the key type isn't Sendable on Linux.
public struct KeyRing: Sendable {
    public let currentID: UInt8
    let raw: [UInt8: Data]

    public init(current: (id: UInt8, privateKey: Data), previous: (id: UInt8, privateKey: Data)? = nil) throws {
        _ = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: current.privateKey)
        var raw = [current.id: current.privateKey]
        if let previous {
            guard previous.id != current.id else { throw ConfigError("the previous key needs a different key id") }
            _ = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: previous.privateKey)
            raw[previous.id] = previous.privateKey
        }
        self.currentID = current.id
        self.raw = raw
    }

    /// The public configuration devices pin.
    public var config: Envelope.KeyConfig {
        Envelope.KeyConfig(keyID: currentID, publicKey: try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw[currentID]!).publicKey)
    }

    func privateKeys() -> [UInt8: Curve25519.KeyAgreement.PrivateKey] {
        raw.compactMapValues { try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: $0) }
    }

    /// Reads a raw 32-byte X25519 private key.
    public static func readKey(at path: String) throws -> Data {
        guard let data = FileManager.default.contents(atPath: path) else { throw ConfigError("can't read the key file at \(path)") }
        guard data.count == 32 else { throw ConfigError("the key file at \(path) must hold exactly 32 bytes") }
        return data
    }

    /// Makes a new private key and writes it to `path` with mode 0600. Refuses to overwrite an existing file.
    public static func generateKey(at path: String) throws -> Data {
        let key = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw ConfigError("can't create \(path): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        let written = key.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard written == key.count else { throw ConfigError("couldn't write the whole key to \(path)") }
        return key
    }
}

public struct ConfigError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}
