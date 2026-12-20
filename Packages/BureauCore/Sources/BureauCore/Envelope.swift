import Crypto
import Foundation

/// Oblivious HTTP (RFC 9458) encapsulation. Every client request is sealed to the server's key inside the app,
/// so the Cloudflare Tunnel in between only ever carries ciphertext.
public enum Envelope {
    public enum Failure: Error, Equatable {
        case malformed
        case unknownKey(UInt8)
        case unsupportedSuite
        case openFailed
    }

    public static let kemX25519: UInt16 = 0x0020
    public static let kdfHKDFSHA256: UInt16 = 0x0001

    public enum AEAD: UInt16, Sendable {
        case aes128GCM = 0x0001
        case aes256GCM = 0x0002
        case chaCha20Poly1305 = 0x0003

        var hpke: HPKE.AEAD {
            switch self {
            case .aes128GCM: .AES_GCM_128
            case .aes256GCM: .AES_GCM_256
            case .chaCha20Poly1305: .chaChaPoly
            }
        }

        var keyLength: Int { self == .aes128GCM ? 16 : 32 }
        static let nonceLength = 12

        func seal(_ plaintext: Data, key: SymmetricKey, nonce: Data) throws -> Data {
            switch self {
            case .aes128GCM, .aes256GCM:
                let box = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: nonce))
                return box.ciphertext + box.tag
            case .chaCha20Poly1305:
                let box = try ChaChaPoly.seal(plaintext, using: key, nonce: ChaChaPoly.Nonce(data: nonce))
                return box.ciphertext + box.tag
            }
        }

        func open(_ sealed: Data, key: SymmetricKey, nonce: Data) throws -> Data {
            guard sealed.count >= 16 else { throw Failure.openFailed }
            let ct = sealed.prefix(sealed.count - 16), tag = sealed.suffix(16)
            switch self {
            case .aes128GCM, .aes256GCM:
                return try AES.GCM.open(AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ct, tag: tag), using: key)
            case .chaCha20Poly1305:
                return try ChaChaPoly.open(ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: nonce), ciphertext: ct, tag: tag), using: key)
            }
        }
    }

    /// Bureau's own choice. The RFC's worked example uses AES-128-GCM, which is supported for the tests.
    public static let defaultAEAD = AEAD.chaCha20Poly1305

    /// The server's public key configuration (RFC 9458 §3), which each device pins at setup.
    public struct KeyConfig: Sendable, Equatable {
        public let keyID: UInt8
        /// The X25519 public key's 32 raw bytes. Stored as bytes because the key type isn't Sendable on Linux.
        public let publicKeyBytes: Data
        public let aeads: [AEAD]

        public init(keyID: UInt8, publicKey: Curve25519.KeyAgreement.PublicKey, aeads: [AEAD] = [Envelope.defaultAEAD]) {
            self.keyID = keyID
            self.publicKeyBytes = publicKey.rawRepresentation
            self.aeads = aeads
        }

        /// Valid by construction: every initializer checks the bytes.
        public var publicKey: Curve25519.KeyAgreement.PublicKey {
            try! Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKeyBytes)
        }

        public var encoded: Data {
            var d = Data([keyID])
            d.append(u16: Envelope.kemX25519)
            d.append(publicKeyBytes)
            d.append(u16: UInt16(aeads.count * 4))
            for aead in aeads { d.append(u16: Envelope.kdfHKDFSHA256); d.append(u16: aead.rawValue) }
            return d
        }

        public init(encoded d: Data) throws {
            let b = [UInt8](d)
            guard b.count >= 1 + 2 + 32 + 2, UInt16(b[1]) << 8 | UInt16(b[2]) == Envelope.kemX25519 else { throw Failure.malformed }
            keyID = b[0]
            publicKeyBytes = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(b[3..<35])).rawRepresentation
            let len = Int(UInt16(b[35]) << 8 | UInt16(b[36]))
            guard len % 4 == 0, b.count == 37 + len else { throw Failure.malformed }
            var aeads: [AEAD] = []
            for i in stride(from: 37, to: 37 + len, by: 4) {
                let kdf = UInt16(b[i]) << 8 | UInt16(b[i + 1])
                let aead = UInt16(b[i + 2]) << 8 | UInt16(b[i + 3])
                if kdf == Envelope.kdfHKDFSHA256, let a = AEAD(rawValue: aead) { aeads.append(a) }
            }
            guard !aeads.isEmpty else { throw Failure.unsupportedSuite }
            self.aeads = aeads
        }

        /// A short fingerprint to show people when they compare keys.
        public var fingerprint: String {
            SHA256.hash(data: encoded).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
    }

    static func header(keyID: UInt8, aead: AEAD) -> Data {
        var d = Data([keyID])
        d.append(u16: kemX25519)
        d.append(u16: kdfHKDFSHA256)
        d.append(u16: aead.rawValue)
        return d
    }

    static func info(header: Data) -> Data { Data("message/bhttp request".utf8) + Data([0]) + header }
    static let responseLabel = Data("message/bhttp response".utf8)

    // MARK: Client side

    /// A request sealed for the server, plus what the client needs to open the reply.
    public struct SealedRequest {
        public let body: Data
        let context: HPKE.Sender
        let encapsulatedKey: Data
        let aead: AEAD

        /// Opens the server's encapsulated response.
        public func openResponse(_ data: Data) throws -> Data {
            let nonceLength = max(aead.keyLength, AEAD.nonceLength)
            guard data.count > nonceLength else { throw Failure.malformed }
            let responseNonce = data.prefix(nonceLength)
            let secret = try context.exportSecret(context: Envelope.responseLabel, outputByteCount: nonceLength)
            let (key, nonce) = Envelope.responseKeys(secret: secret, encapsulatedKey: encapsulatedKey, responseNonce: responseNonce, aead: aead)
            do { return try aead.open(data.dropFirst(nonceLength), key: key, nonce: nonce) } catch { throw Failure.openFailed }
        }
    }

    public static func seal(_ plaintext: Data, to config: KeyConfig) throws -> SealedRequest {
        guard let aead = config.aeads.first else { throw Failure.unsupportedSuite }
        let hdr = header(keyID: config.keyID, aead: aead)
        let suite = HPKE.Ciphersuite(kem: .Curve25519_HKDF_SHA256, kdf: .HKDF_SHA256, aead: aead.hpke)
        var sender = try HPKE.Sender(recipientKey: config.publicKey, ciphersuite: suite, info: info(header: hdr))
        let ct = try sender.seal(plaintext)
        return SealedRequest(body: hdr + sender.encapsulatedKey + ct, context: sender, encapsulatedKey: sender.encapsulatedKey, aead: aead)
    }

    // MARK: Server side

    /// An opened request, plus what the server needs to seal its reply to the same client.
    public struct OpenedRequest {
        public let plaintext: Data
        let context: HPKE.Recipient
        let encapsulatedKey: Data
        let aead: AEAD

        /// Seals the response. `responseNonce` is random unless a test fixes it.
        public func sealResponse(_ response: Data, responseNonce fixed: Data? = nil) throws -> Data {
            let nonceLength = max(aead.keyLength, AEAD.nonceLength)
            var responseNonce = fixed ?? Data(count: nonceLength)
            if fixed == nil {
                var rng = SystemRandomNumberGenerator()
                for i in 0..<nonceLength { responseNonce[i] = UInt8.random(in: 0...255, using: &rng) }
            }
            let secret = try context.exportSecret(context: Envelope.responseLabel, outputByteCount: nonceLength)
            let (key, nonce) = Envelope.responseKeys(secret: secret, encapsulatedKey: encapsulatedKey, responseNonce: responseNonce, aead: aead)
            return responseNonce + (try aead.seal(response, key: key, nonce: nonce))
        }

        /// The exported secret, exposed for the RFC test vector.
        func exportedSecret() throws -> Data {
            let n = max(aead.keyLength, AEAD.nonceLength)
            return try context.exportSecret(context: Envelope.responseLabel, outputByteCount: n).withUnsafeBytes { Data($0) }
        }
    }

    /// Opens a client's encapsulated request with whichever of the server's keys it names.
    public static func open(_ data: Data, keys: [UInt8: Curve25519.KeyAgreement.PrivateKey]) throws -> OpenedRequest {
        let b = [UInt8](data)
        guard b.count > 7 + 32 else { throw Failure.malformed }
        let keyID = b[0]
        let kem = UInt16(b[1]) << 8 | UInt16(b[2]), kdf = UInt16(b[3]) << 8 | UInt16(b[4]), aeadID = UInt16(b[5]) << 8 | UInt16(b[6])
        guard kem == kemX25519, kdf == kdfHKDFSHA256, let aead = AEAD(rawValue: aeadID) else { throw Failure.unsupportedSuite }
        guard let key = keys[keyID] else { throw Failure.unknownKey(keyID) }
        let hdr = Data(b[0..<7])
        let enc = Data(b[7..<39])
        let suite = HPKE.Ciphersuite(kem: .Curve25519_HKDF_SHA256, kdf: .HKDF_SHA256, aead: aead.hpke)
        do {
            var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: suite, info: info(header: hdr), encapsulatedKey: enc)
            let pt = try recipient.open(Data(b[39...]))
            return OpenedRequest(plaintext: pt, context: recipient, encapsulatedKey: enc, aead: aead)
        } catch {
            throw Failure.openFailed
        }
    }

    static func responseKeys(secret: SymmetricKey, encapsulatedKey: Data, responseNonce: Data, aead: AEAD) -> (SymmetricKey, Data) {
        let salt = encapsulatedKey + responseNonce
        let prk = HKDF<SHA256>.extract(inputKeyMaterial: secret, salt: salt)
        let key = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: Data("key".utf8), outputByteCount: aead.keyLength)
        let nonce = HKDF<SHA256>.expand(pseudoRandomKey: prk, info: Data("nonce".utf8), outputByteCount: AEAD.nonceLength)
        return (key, nonce.withUnsafeBytes { Data($0) })
    }
}

extension Data {
    mutating func append(u16 v: UInt16) {
        append(UInt8(v >> 8))
        append(UInt8(truncatingIfNeeded: v))
    }
}
