import BureauClient
import BureauCore
import Foundation
import Security

/// Everything a device needs to talk to its server. Kept whole in one Keychain item, never in a file or a log.
public struct Connection: Codable, Sendable, Equatable {
    public var serverURL: URL
    /// The server's key config (RFC 9458 §3), pinned at setup. Never fetched from the server afterwards.
    public var keyConfig: Data
    /// The device token, `bud_…`. Sent only inside sealed requests.
    public var token: String
    /// The name the server knows this device by; its ops are signed `user/<deviceName>`.
    public var deviceName: String
    /// Random, made once per install: the node of this replica's hybrid logical clock.
    public var nodeID: String

    public init(serverURL: URL, keyConfig: Data, token: String, deviceName: String, nodeID: String = Connection.newNodeID()) {
        self.serverURL = serverURL
        self.keyConfig = keyConfig
        self.token = token
        self.deviceName = deviceName
        self.nodeID = nodeID
    }

    /// The actor this device's ops must carry: the server accepts only `user/<the token's device name>`.
    public var actor: Actor { .user(device: deviceName) }

    public func pinnedKeyConfig() throws -> Envelope.KeyConfig { try Envelope.KeyConfig(encoded: keyConfig) }

    public func client(session: URLSession = .shared) throws -> SealedClient {
        SealedClient(baseURL: serverURL, keyConfig: try pinnedKeyConfig(), token: token, session: session)
    }

    public static func newNodeID() -> String {
        (0..<12).map { _ in String(UInt8.random(in: 0..<16), radix: 16) }.joined()
    }

    // MARK: Setup link

    public enum SetupLinkError: Error, Equatable, CustomStringConvertible {
        case notASetupLink
        case missing(String)
        /// Plain `http` is allowed only for a server on this machine.
        case insecureServer
        case badKeyConfig
        case badToken
        case badDeviceName

        public var description: String {
            switch self {
            case .notASetupLink: "This isn't a Bureau setup link."
            case .missing(let part): "The setup link is missing its \(part)."
            case .insecureServer: "The server address must use https."
            case .badKeyConfig: "The setup link's server key isn't valid."
            case .badToken: "The setup link's device token isn't valid."
            case .badDeviceName: "The setup link's device name isn't valid."
            }
        }
    }

    /// Reads `bureau://connect?u=<server url>&k=<key config, base64url>&t=<token>&d=<device name>`, as printed by
    /// `scripts/deploy.sh new-token`. Makes a fresh node id.
    public static func parse(setupLink: String) throws -> Connection {
        guard let parts = URLComponents(string: setupLink.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "bureau", parts.host?.lowercased() == "connect"
        else { throw SetupLinkError.notASetupLink }
        func value(_ name: String, _ label: String) throws -> String {
            guard let v = parts.queryItems?.first(where: { $0.name == name })?.value, !v.isEmpty else { throw SetupLinkError.missing(label) }
            return v
        }
        let urlText = try value("u", "server address")
        let keyText = try value("k", "server key")
        let token = try value("t", "device token")
        let device = try value("d", "device name")

        guard let url = URL(string: urlText), let scheme = url.scheme?.lowercased(), let host = url.host(), !host.isEmpty
        else { throw SetupLinkError.insecureServer }
        let local = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
        guard scheme == "https" || (scheme == "http" && local) else { throw SetupLinkError.insecureServer }

        guard let key = Data(base64URLEncoded: keyText), (try? Envelope.KeyConfig(encoded: key)) != nil else { throw SetupLinkError.badKeyConfig }
        guard token.hasPrefix("bud_"), token.count > 4, token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) })
        else { throw SetupLinkError.badToken }
        guard device.range(of: "^[a-z0-9-]{1,40}$", options: .regularExpression) != nil else { throw SetupLinkError.badDeviceName }
        return Connection(serverURL: url, keyConfig: key, token: token, deviceName: device)
    }

    /// The setup link for this connection. It contains the token: show it only to the person setting up a device.
    public var setupLink: String {
        var parts = URLComponents()
        parts.scheme = "bureau"
        parts.host = "connect"
        parts.queryItems = [
            URLQueryItem(name: "u", value: serverURL.absoluteString),
            URLQueryItem(name: "k", value: keyConfig.base64URLEncodedString()),
            URLQueryItem(name: "t", value: token),
            URLQueryItem(name: "d", value: deviceName),
        ]
        // URLComponents leaves `:` and `/` alone in queries, which is fine, but `+` must not be read as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.string ?? ""
    }
}

fileprivate extension Data {
    init?(base64URLEncoded text: String) {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        self.init(base64Encoded: s)
    }

    func base64URLEncodedString() -> String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Keeps the `Connection` in the Keychain: one generic-password item, readable after first unlock, on this device only.
public struct ConnectionKeychain: Sendable {
    public enum Failure: Error, Equatable {
        case keychain(OSStatus)
        case corrupt
    }

    public let service: String
    public let account: String

    public init(service: String = (Bundle.main.bundleIdentifier ?? "com.merimerimeri.bureau") + ".connection", account: String = "default") {
        self.service = service
        self.account = account
    }

    /// The item's identity. On the Mac, the data protection keychain (the iOS-style one) when the process is signed with
    /// a keychain access group; an unsigned or ad-hoc signed build gets `errSecMissingEntitlement` there and falls
    /// back to the login keychain, still on this Mac only.
    private func query(dataProtection: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
        #if os(macOS)
        if dataProtection { q[kSecUseDataProtectionKeychain as String] = true }
        #endif
        return q
    }

    /// Runs `body` against the data protection keychain, or the login keychain where that's not available.
    private func withKeychain(_ body: ([String: Any]) -> OSStatus) -> OSStatus {
        let status = body(query(dataProtection: true))
        #if os(macOS)
        // Reads in an unentitled process find nothing rather than failing, so look in the login keychain then too.
        if status == errSecMissingEntitlement || status == errSecItemNotFound { return body(query(dataProtection: false)) }
        #endif
        return status
    }

    public func load() throws -> Connection? {
        var out: CFTypeRef?
        let status = withKeychain { base in
            var q = base
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            out = nil
            return SecItemCopyMatching(q as CFDictionary, &out)
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = out as? Data, let connection = try? JSONDecoder().decode(Connection.self, from: data) else { throw Failure.corrupt }
        return connection
    }

    public func save(_ connection: Connection) throws {
        let data = try JSONEncoder().encode(connection)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = withKeychain { q in
            let updated = SecItemUpdate(q as CFDictionary, attributes as CFDictionary)
            guard updated == errSecItemNotFound else { return updated }
            return SecItemAdd(q.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    public func delete() throws {
        let status = withKeychain { SecItemDelete($0 as CFDictionary) }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
    }
}
