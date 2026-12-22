import Crypto
import Foundation

/// Images and files. Each is encrypted on the device with a key of its own, so what travels past Cloudflare, sits on
/// the server's disk and goes to the backup bucket is ciphertext. The key is in the `attachment` record, which only
/// ever travels sealed. See "Images and files" in ARCHITECTURE.md.
public enum Blob {
    /// The largest file, before encryption. Cloudflare's own limit on a request is 100 MB.
    public static let maxPlainBytes = 25 << 20
    /// What encrypting adds: a 12-byte nonce in front and a 16-byte tag behind.
    public static let overhead = 28

    public enum Failure: Error, Equatable {
        case tooLarge
        case badKey
        /// The bytes aren't the ones the id names, or the key doesn't open them.
        case corrupt
    }

    /// A blob's id is the SHA-256 of its ciphertext, in lowercase hex. The key and nonce are random, so nobody can work
    /// an id out without having had the blob or its record; and whoever holds the bytes can check them.
    public static func id(of ciphertext: Data) -> String { hex(SHA256.hash(data: ciphertext)) }

    public static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { b in
            let s = String(b, radix: 16)
            return b < 16 ? "0" + s : s
        }.joined()
    }

    /// Whether this is 64 lowercase hex digits, and so safe as a file name.
    public static func isValidID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    public struct Sealed: Sendable {
        public let id: String
        /// 32 random bytes in base64, used for this blob only.
        public let key: String
        public let ciphertext: Data
    }

    public static func seal(_ data: Data) throws -> Sealed {
        guard data.count <= maxPlainBytes else { throw Failure.tooLarge }
        let key = SymmetricKey(size: .bits256)
        let ciphertext = try AES.GCM.seal(data, using: key).combined!   // there's always one with the standard nonce
        return Sealed(id: id(of: ciphertext), key: key.withUnsafeBytes { Data($0) }.base64EncodedString(), ciphertext: ciphertext)
    }

    public static func open(_ ciphertext: Data, id: String, key: String) throws -> Data {
        guard isValidKey(key), let raw = Data(base64Encoded: key) else { throw Failure.badKey }
        guard Self.id(of: ciphertext) == id else { throw Failure.corrupt }
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: ciphertext), using: SymmetricKey(data: raw))
        } catch { throw Failure.corrupt }
    }

    public static func isValidKey(_ key: String) -> Bool { Data(base64Encoded: key)?.count == 32 }
}

/// How a note's text refers to an attachment: `![alt](bureau://attachment/<id>)`, or without the `!` for a file.
public enum AttachmentLink {
    public static let prefix = "bureau://attachment/"

    public static func url(_ id: UUID) -> String { prefix + id.uuidString.lowercased() }

    public static func markdown(_ id: UUID, alt: String = "", isImage: Bool = true) -> String {
        // Nothing in the words may close the brackets early or start another line.
        let words = String(alt.map { $0.isNewline ? " " : $0 }.filter { !"[]\\".contains($0) })
        return "\(isImage ? "!" : "")[\(words)](\(url(id)))"
    }

    /// The attachments a text refers to, in order, each once.
    public static func ids(in text: String) -> [UUID] {
        var out: [UUID] = [], rest = text[...]
        while let r = rest.range(of: prefix, options: .caseInsensitive) {
            rest = rest[r.upperBound...]
            if let id = UUID(uuidString: String(rest.prefix(36))), !out.contains(id) { out.append(id) }
        }
        return out
    }

    /// The text with some of its attachments swapped for others.
    public static func replacing(_ ids: [UUID: UUID], in text: String) -> String {
        ids.reduce(text) { $0.replacingOccurrences(of: url($1.key), with: url($1.value), options: .caseInsensitive) }
    }
}
