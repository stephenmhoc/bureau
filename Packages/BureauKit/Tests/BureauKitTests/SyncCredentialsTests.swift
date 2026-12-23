import BureauClient
import BureauCore
import CryptoKit
import Foundation
import Testing
@testable import BureauKit

@Suite struct SyncSetupLink {
    let keyConfig = Envelope.KeyConfig(keyID: 1, publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey).encoded
    let token = "bud_" + Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")

    func link(u: String = "https://bureau.example.com", k: String? = nil, t: String? = nil, d: String = "mac") -> String {
        var parts = URLComponents(string: "bureau://connect")!
        parts.queryItems = [URLQueryItem(name: "u", value: u), URLQueryItem(name: "k", value: k ?? base64URL(keyConfig)),
                            URLQueryItem(name: "t", value: t ?? token), URLQueryItem(name: "d", value: d)]
        return parts.string!
    }

    func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    @Test func roundTrips() throws {
        let original = Connection(serverURL: URL(string: "https://bureau.example.com")!, keyConfig: keyConfig, token: token, deviceName: "iphone-16")
        let parsed = try Connection.parse(setupLink: original.setupLink)
        #expect(parsed.serverURL == original.serverURL && parsed.keyConfig == original.keyConfig)
        #expect(parsed.token == original.token && parsed.deviceName == original.deviceName)
        #expect(parsed.nodeID != original.nodeID, "each install gets its own clock node")
        #expect(parsed.actor == .user(device: "iphone-16"))
        #expect(try parsed.pinnedKeyConfig().encoded == keyConfig)
        #expect(try Connection.parse(setupLink: "  \(link())\n").deviceName == "mac")
    }

    /// Pasted somewhere, nothing in it ends it early.
    @Test func aDevicesNameDoesntEndTheLink() throws {
        let c = Connection(serverURL: URL(string: "https://bureau.example.com")!, keyConfig: keyConfig, token: token, deviceName: "Ada's Mac (2)")
        #expect(!c.setupLink.contains { "'() ".contains($0) })
        #expect(URLComponents(string: c.setupLink)?.queryItems?.last?.value == "Ada's Mac (2)")
        let i = Invitation(serverURL: c.serverURL, keyConfig: keyConfig, code: "ABCDEFGHJKMN", suggestedName: "Ada's Mac (2)")
        #expect(!i.link.contains { "'() ".contains($0) })
    }

    @Test func survivesAShellPrintedLink() throws {
        // deploy.sh builds the link with printf: the key config in base64url, everything else as is.
        let printed = "bureau://connect?u=https://bureau.example.com&k=\(base64URL(keyConfig))&t=\(token)&d=mac"
        let parsed = try Connection.parse(setupLink: printed)
        #expect(parsed.serverURL.absoluteString == "https://bureau.example.com" && parsed.token == token && parsed.keyConfig == keyConfig)
    }

    @Test func invitationLinks() throws {
        let invitation = Invitation(serverURL: URL(string: "https://bureau.example.com")!, keyConfig: keyConfig, code: "ABCDEFGH2345")
        guard case .invitation(let parsed) = try SetupLink.parse(invitation.link) else { Issue.record("not an invitation"); return }
        #expect(parsed == invitation)
        // The server's recovery command prints the key in base64url and the code as is.
        let printed = "bureau://connect?u=https://bureau.example.com&k=\(base64URL(keyConfig))&c=abcd-efgh-2345&d=new-mac"
        guard case .invitation(let typed) = try SetupLink.parse(printed) else { Issue.record("not an invitation"); return }
        #expect(typed.code == "ABCDEFGH2345" && typed.suggestedName == "new-mac")
        // A token link is still a connection, and Connection.parse refuses a code link.
        guard case .connection = try SetupLink.parse(link()) else { Issue.record("not a connection"); return }
        #expect(throws: Connection.SetupLinkError.missing("device token")) { try Connection.parse(setupLink: invitation.link) }
        #expect(throws: Connection.SetupLinkError.badSetupCode) {
            try SetupLink.parse("bureau://connect?u=https://bureau.example.com&k=\(base64URL(keyConfig))&c=short")
        }
        #expect(throws: Connection.SetupLinkError.badDeviceName) {
            try SetupLink.parse("bureau://connect?u=https://bureau.example.com&k=\(base64URL(keyConfig))&c=ABCDEFGH2345&d=Bad%20Name")
        }
    }

    @Test func localhostMayUseHTTP() throws {
        #expect(try Connection.parse(setupLink: link(u: "http://localhost:2380")).serverURL.port == 2380)
        #expect(try Connection.parse(setupLink: link(u: "http://127.0.0.1:2380")).serverURL.host() == "127.0.0.1")
    }

    @Test func rejectsBadLinks() {
        typealias E = Connection.SetupLinkError
        let cases: [(String, E)] = [
            ("https://bureau.example.com/connect?u=x", .notASetupLink),
            ("bureau://other?u=https://a.b", .notASetupLink),
            ("not a link at all", .notASetupLink),
            (link(u: "http://bureau.example.com"), .insecureServer),
            (link(u: "http://localhost.evil.com"), .insecureServer),
            (link(u: "ftp://bureau.example.com"), .insecureServer),
            (link(u: "bureau.example.com"), .insecureServer),
            (link(u: "https://me:secret@bureau.example.com"), .badServerAddress),
            (link(u: "https://bureau.example.com/#x"), .badServerAddress),
            (link(u: "https://bureau.example.com/?a=b"), .badServerAddress),
            (link(k: "not-a-key-config"), .badKeyConfig),
            (link(k: base64URL(Data(repeating: 7, count: 41))), .badKeyConfig),
            (link(t: "bur_agentkey"), .badToken),
            (link(t: "bud_"), .badToken),
            (link(t: "bud_has space"), .badToken),
            (link(d: "Mac Book"), .badDeviceName),
            (link(d: "mac/../x"), .badDeviceName),
            ("bureau://connect?u=https://a.b&k=\(base64URL(keyConfig))&d=mac", .missing("device token")),
        ]
        for (text, expected) in cases {
            #expect(throws: expected, "\(text)") { try Connection.parse(setupLink: text) }
        }
    }
}

/// Answers every sealed request with one inner response, as the server would.
final class SealedStub: URLProtocol {
    static let key = Curve25519.KeyAgreement.PrivateKey()
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [SealedStub.self]
        return URLSession(configuration: c)
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        // A URLProtocol usually gets the body as a stream.
        var body = request.httpBody ?? Data(), buffer = [UInt8](repeating: 0, count: 4096)
        if let stream = request.httpBodyStream {
            stream.open()
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { body.append(contentsOf: buffer[..<n]) }
        }
        let inner = BinaryHTTP.Response(status: 429, headers: request.url!.host() == "busy.example.com" ? [("retry-after", "7")] : [],
                                        body: Data(#"{"error":"too many devices are waiting"}"#.utf8))
        do {
            let sealed = try Envelope.open(body, keys: [1: Self.key]).sealResponse(BinaryHTTP.encode(inner))
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                                                  headerFields: ["Content-Type": Wire.Outer.responseType])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: sealed)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

@Suite struct Registering {
    @Test func tooManyWaitingIsntJustBusy() async throws {
        func register(_ host: String) async throws {
            let invitation = Invitation(serverURL: URL(string: "https://\(host)")!, keyConfig: Envelope.KeyConfig(keyID: 1, publicKey: SealedStub.key.publicKey).encoded,
                                        code: "ABCDEFGH2345")
            _ = try await DeviceRegistration.register(invitation, name: "mac", platform: .mac, session: SealedStub.session)
        }
        await #expect(throws: DeviceRegistration.Failure.tooManyPending) { try await register("full.example.com") }
        await #expect(throws: SealedClient.Failure.rateLimited(retryAfter: 7)) { try await register("busy.example.com") }
    }

    /// Printing any of these, or an error or a struct holding one, gives nothing away.
    @Test func secretsArentPrinted() {
        let url = URL(string: "https://bureau.example.com")!
        let connection = Connection(serverURL: url, keyConfig: Data(), token: "bud_SECRET", deviceName: "mac")
        let invitation = Invitation(serverURL: url, keyConfig: Data(), code: "SECRETSECRET")
        let pending = DeviceRegistration.Pending(invitation: invitation, registration: UUID(), secret: "SECRET", verification: "123456",
                                                 name: "mac", expiresAt: Date(), approved: false)
        for value: Any in [connection, invitation, pending, SetupLink.connection(connection), [invitation], Optional(pending) as Any] {
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!"\(value) \(String(reflecting: value)) \(dumped)".contains("SECRET"))
        }
    }
}

@Suite struct SyncKeychain {
    @Test func savesLoadsAndDeletesOneItem() throws {
        let keychain = ConnectionKeychain(service: "com.merimerimeri.bureau.tests.\(UUID().uuidString).connection")
        let connection = Connection(serverURL: URL(string: "https://bureau.example.com")!,
                                    keyConfig: Envelope.KeyConfig(keyID: 1, publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey).encoded,
                                    token: "bud_test", deviceName: "mac")
        // `swift test` isn't signed with a keychain access group, so on the Mac this goes to the login keychain.
        try keychain.save(connection)
        defer { try? keychain.delete() }
        #expect(try keychain.load() == connection)
        var changed = connection
        changed.token = "bud_other"
        try keychain.save(changed)
        #expect(try keychain.load() == changed)
        try keychain.delete()
        #expect(try keychain.load() == nil)
        try keychain.delete()
    }

    #if os(macOS)
    /// `swift test` has no keychain access group, so the probe must say so; otherwise every read above would look only
    /// in the data protection keychain and find nothing.
    @Test func anUnsignedProcessHasNoDataProtectionKeychain() {
        #expect(!ConnectionKeychain.hasDataProtectionKeychain)
    }
    #endif
}
