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

    @Test func survivesAShellPrintedLink() throws {
        // deploy.sh builds the link with printf: the key config in base64url, everything else as is.
        let printed = "bureau://connect?u=https://bureau.example.com&k=\(base64URL(keyConfig))&t=\(token)&d=mac"
        let parsed = try Connection.parse(setupLink: printed)
        #expect(parsed.serverURL.absoluteString == "https://bureau.example.com" && parsed.token == token && parsed.keyConfig == keyConfig)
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
