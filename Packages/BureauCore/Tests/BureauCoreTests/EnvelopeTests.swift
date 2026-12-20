import Crypto
import Foundation
import Testing
@testable import BureauCore

private func hex(_ s: String) -> Data {
    let clean = s.filter { !$0.isWhitespace }
    var d = Data()
    var i = clean.startIndex
    while i < clean.endIndex {
        let j = clean.index(i, offsetBy: 2)
        d.append(UInt8(clean[i..<j], radix: 16)!)
        i = j
    }
    return d
}

/// The worked example in RFC 9458 Appendix A.
@Suite struct RFC9458Vectors {
    let serverSecret = hex("3c168975674b2fa8e465970b79c8dcf09f1c741626480bd4c6162fc5b6a98e1a")
    let keyConfig = hex("01002031e1f05a740102115220e9af918f738674aec95f54db6e04eb705aae8e79815500080001000100010003")
    let bhttpRequest = hex("00034745540568747470730b6578616d706c652e636f6d012f")
    let encapsulatedRequest = hex("""
        010020000100014b28f881333e7c164ffc499ad9796f877f4e1051ee6d31bad1
        9dec96c208b4726374e469135906992e1268c594d2a10c695d858c40a026e796
        5e7d86b83dd440b2c0185204b4d63525
        """)
    let bhttpResponse = hex("0140c8")
    let exportedSecret = hex("62d87a6ba569ee81014c2641f52bea36")
    let responseNonce = hex("c789e7151fcba46158ca84b04464910d")
    let encapsulatedResponse = hex("c789e7151fcba46158ca84b04464910d86f9013e404feea014e7be4a441f234f857fbd")

    @Test func keyConfigRoundTrips() throws {
        let config = try Envelope.KeyConfig(encoded: keyConfig)
        #expect(config.keyID == 1)
        #expect(config.aeads == [.aes128GCM, .chaCha20Poly1305])
        #expect(config.encoded == keyConfig)
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: serverSecret)
        #expect(config.publicKey.rawRepresentation == key.publicKey.rawRepresentation)
    }

    @Test func serverOpensTheExampleRequestAndSealsTheExampleResponse() throws {
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: serverSecret)
        let opened = try Envelope.open(encapsulatedRequest, keys: [1: key])
        #expect(opened.plaintext == bhttpRequest)
        #expect(try opened.exportedSecret() == exportedSecret)
        #expect(try opened.sealResponse(bhttpResponse, responseNonce: responseNonce) == encapsulatedResponse)
    }

    @Test func exampleMessagesDecodeAsBinaryHTTP() throws {
        let request = try BinaryHTTP.decodeRequest(bhttpRequest)
        #expect(request.method == "GET" && request.scheme == "https" && request.authority == "example.com" && request.path == "/")
        #expect(request.headers.isEmpty && request.body.isEmpty)
        let response = try BinaryHTTP.decodeResponse(bhttpResponse)
        #expect(response.status == 200)
    }
}

@Suite struct EnvelopeRoundTrip {
    @Test(arguments: [Envelope.AEAD.chaCha20Poly1305, .aes128GCM, .aes256GCM])
    func clientAndServerTalk(aead: Envelope.AEAD) throws {
        let serverKey = Curve25519.KeyAgreement.PrivateKey()
        let config = Envelope.KeyConfig(keyID: 7, publicKey: serverKey.publicKey, aeads: [aead])

        let request = BinaryHTTP.Request(method: "POST", authority: "bureau.example", path: "/v1/sync/push",
                                         headers: [("authorization", "Bearer secret"), ("content-type", "application/json")],
                                         body: Data(#"{"ops":[]}"#.utf8))
        let sealed = try Envelope.seal(BinaryHTTP.encode(request), to: config)
        // Nothing readable leaks into the sealed bytes.
        #expect(sealed.body.range(of: Data("secret".utf8)) == nil)
        #expect(sealed.body.range(of: Data("/v1/sync".utf8)) == nil)

        let opened = try Envelope.open(sealed.body, keys: [7: serverKey])
        #expect(try BinaryHTTP.decodeRequest(opened.plaintext) == request)

        let response = BinaryHTTP.Response(status: 200, headers: [("content-type", "application/json")], body: Data(#"{"seq":42}"#.utf8))
        let sealedResponse = try opened.sealResponse(BinaryHTTP.encode(response))
        #expect(try BinaryHTTP.decodeResponse(sealed.openResponse(sealedResponse)) == response)
    }

    @Test func tamperingIsDetected() throws {
        let serverKey = Curve25519.KeyAgreement.PrivateKey()
        let config = Envelope.KeyConfig(keyID: 1, publicKey: serverKey.publicKey)
        var body = try Envelope.seal(Data("hello".utf8), to: config).body
        body[body.count - 1] ^= 1
        #expect(throws: Envelope.Failure.openFailed) { try Envelope.open(body, keys: [1: serverKey]) }
    }

    @Test func aResponseOnlyOpensForItsRequest() throws {
        let serverKey = Curve25519.KeyAgreement.PrivateKey()
        let config = Envelope.KeyConfig(keyID: 1, publicKey: serverKey.publicKey)
        let a = try Envelope.seal(Data("a".utf8), to: config)
        let b = try Envelope.seal(Data("b".utf8), to: config)
        let replyToA = try Envelope.open(a.body, keys: [1: serverKey]).sealResponse(Data("for a".utf8))
        #expect(throws: Envelope.Failure.openFailed) { try b.openResponse(replyToA) }
    }

    @Test func unknownKeyIsNamed() throws {
        let config = Envelope.KeyConfig(keyID: 9, publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey)
        let sealed = try Envelope.seal(Data("x".utf8), to: config)
        #expect(throws: Envelope.Failure.unknownKey(9)) { try Envelope.open(sealed.body, keys: [1: Curve25519.KeyAgreement.PrivateKey()]) }
    }
}

@Suite struct VarIntTests {
    @Test(arguments: [UInt64(0), 63, 64, 16_383, 16_384, 1_073_741_823, 1_073_741_824, 4_611_686_018_427_387_903])
    func roundTrips(value: UInt64) {
        var d = Data()
        VarInt.append(value, to: &d)
        let (v, n) = VarInt.read(d, at: 0)!
        #expect(v == value && n == d.count)
    }

    /// RFC 9000 §A.1 examples.
    @Test func matchesRFC9000() {
        for (bytes, value) in [("c2197c5eff14e88c", UInt64(151_288_809_941_952_652)), ("9d7f3e7d", 494_878_333), ("7bbd", 15_293), ("25", 37)] {
            #expect(VarInt.read(hex(bytes), at: 0)?.0 == value)
            var d = Data(); VarInt.append(value, to: &d)
            #expect(d == hex(bytes))
        }
    }
}
