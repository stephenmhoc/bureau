import BureauClient
import BureauCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(macOS)
import LocalAuthentication
#endif
#if canImport(Security)
import Security
#endif

/// Everything a device needs to talk to its server. Kept whole in one Keychain item, never in a file or a log.
public struct Connection: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Without the token, in case it's ever printed or logged.
    public var description: String { "Connection(\(deviceName) at \(serverURL.host() ?? "?"))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["deviceName": deviceName]) }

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
        case badServerAddress
        case badKeyConfig
        case badToken
        case badDeviceName
        case badSetupCode

        public var description: String {
            switch self {
            case .notASetupLink: "This isn't a Bureau setup link."
            case .missing(let part): "The setup link is missing its \(part)."
            case .insecureServer: "The server address must use https."
            case .badServerAddress: "The setup link's server address isn't valid."
            case .badKeyConfig: "The setup link's server key isn't valid."
            case .badToken: "The setup link's device token isn't valid."
            case .badDeviceName: "The setup link's device name isn't valid."
            case .badSetupCode: "The setup link's setup code isn't valid."
            }
        }
    }

    /// Reads `bureau://connect?u=<server url>&k=<key config, base64url>&t=<token>&d=<device name>`, as copied by
    /// `scripts/deploy.sh new-token`. Makes a fresh node id. A link with a setup code instead of a token is an
    /// `Invitation`; read any link with `SetupLink.parse`.
    public static func parse(setupLink: String) throws -> Connection {
        let link = try SetupLink.parse(setupLink)
        guard case .connection(let connection) = link else { throw SetupLinkError.missing("device token") }
        return connection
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
        return parts.link
    }
}

private extension URLComponents {
    /// URLComponents leaves `:` and `/` alone in queries, which is fine, but `+` must not be read as a space, nor may a quote or
    /// a bracket in a device's name end the link early where it's pasted.
    var link: String {
        var parts = self
        for (c, with) in [("+", "%2B"), ("'", "%27"), ("(", "%28"), (")", "%29")] { parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: c, with: with) }
        return parts.string ?? ""
    }
}

/// What an agent on this person's own computer needs, as one thing to paste into `bureau setup`: `bureau://agent?u=…&k=…&t=…`.
/// It contains the key, so it's shown once and never kept.
public enum AgentSetupLink {
    public static func make(server: Connection, key: String) -> String {
        var parts = URLComponents()
        (parts.scheme, parts.host) = ("bureau", "agent")
        parts.queryItems = [URLQueryItem(name: "u", value: server.serverURL.absoluteString),
                            URLQueryItem(name: "k", value: server.keyConfig.base64URLEncodedString()), URLQueryItem(name: "t", value: key)]
        return parts.link
    }

    public static func isValid(key: String) -> Bool { key.range(of: #"\Abur_[A-Za-z0-9_-]{16,}\z"#, options: .regularExpression) != nil }

    /// Checked as a device's setup link is. The server says whose key it is, so the name is only a stand-in.
    public static func parse(_ text: String) throws -> Connection {
        guard var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), parts.scheme?.lowercased() == "bureau",
              parts.host?.lowercased() == "agent" else { throw Connection.SetupLinkError.notASetupLink }
        let items = parts.queryItems ?? []
        guard let key = items.first(where: { $0.name == "t" })?.value, isValid(key: key) else { throw Connection.SetupLinkError.badToken }
        parts.host = "connect"
        parts.queryItems = items.filter { ["u", "k"].contains($0.name) } + [URLQueryItem(name: "t", value: "bud_x"), URLQueryItem(name: "d", value: "agent")]
        var c = try Connection.parse(setupLink: parts.link)
        c.token = key
        return c
    }
}

/// What a `bureau://connect` link carries: either a finished connection with its token (from `deploy.sh new-token`),
/// or an invitation with a setup code, which the device registers with and waits for approval.
public enum SetupLink: Sendable, Equatable {
    case connection(Connection)
    case invitation(Invitation)

    /// Reads `bureau://connect?u=<server url>&k=<key config, base64url>` plus either `t=<token>&d=<device name>` or
    /// `c=<setup code>` (and optionally `d=<suggested name>`).
    public static func parse(_ text: String) throws -> SetupLink {
        typealias E = Connection.SetupLinkError
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "bureau", parts.host?.lowercased() == "connect"
        else { throw E.notASetupLink }
        func value(_ name: String) -> String? {
            parts.queryItems?.first(where: { $0.name == name })?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        func require(_ name: String, _ label: String) throws -> String {
            guard let v = value(name) else { throw E.missing(label) }
            return v
        }
        let urlText = try require("u", "server address")
        let keyText = try require("k", "server key")

        guard let url = URL(string: urlText), let scheme = url.scheme?.lowercased(), let host = url.host(), !host.isEmpty
        else { throw E.insecureServer }
        // A bare address: anything more would be sent to the server or kept, and none of it means anything here.
        guard url.user() == nil, url.password() == nil, url.query() == nil, url.fragment() == nil else { throw E.badServerAddress }
        let local = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
        guard scheme == "https" || (scheme == "http" && local) else { throw E.insecureServer }
        guard let key = Data(base64URLEncoded: keyText), (try? Envelope.KeyConfig(encoded: key)) != nil else { throw E.badKeyConfig }

        if value("t") == nil, let codeText = value("c") {
            guard let code = SetupCode.normalize(codeText) else { throw E.badSetupCode }
            let suggested = value("d")
            if let suggested, !DeviceName.isValid(suggested) { throw E.badDeviceName }
            return .invitation(Invitation(serverURL: url, keyConfig: key, code: code, suggestedName: suggested))
        }
        let token = try require("t", "device token")
        let device = try require("d", "device name")
        guard token.hasPrefix("bud_"), token.count > 4, token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) })
        else { throw E.badToken }
        guard DeviceName.isValid(device) else { throw E.badDeviceName }
        return .connection(Connection(serverURL: url, keyConfig: key, token: token, deviceName: device))
    }
}

/// A setup code for this server, from an owner device's "Add a Device" or the server's recovery command. Single use;
/// it lapses after 10 minutes (30 for recovery).
public struct Invitation: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Without the setup code, in case it's ever printed or logged.
    public var description: String { "Invitation(\(serverURL.host() ?? "?"))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public var serverURL: URL
    public var keyConfig: Data
    /// Normalized: 12 characters, no dashes.
    public var code: String
    public var suggestedName: String?

    public init(serverURL: URL, keyConfig: Data, code: String, suggestedName: String? = nil) {
        self.serverURL = serverURL
        self.keyConfig = keyConfig
        self.code = code
        self.suggestedName = suggestedName
    }

    /// `bureau://connect?u=…&k=…&c=…`, to paste on the new device or show as a QR code.
    public var link: String {
        var parts = URLComponents()
        parts.scheme = "bureau"
        parts.host = "connect"
        parts.queryItems = [
            URLQueryItem(name: "u", value: serverURL.absoluteString),
            URLQueryItem(name: "k", value: keyConfig.base64URLEncodedString()),
            URLQueryItem(name: "c", value: code),
        ] + (suggestedName.map { [URLQueryItem(name: "d", value: $0)] } ?? [])
        return parts.link
    }

    /// A client with no token, for registering.
    public func client(session: URLSession = .shared) throws -> SealedClient {
        SealedClient(baseURL: serverURL, keyConfig: try Envelope.KeyConfig(encoded: keyConfig), session: session)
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

#if canImport(Security)
/// Keeps the `Connection` in the Keychain: one generic-password item, readable after first unlock, on this device only.
public struct ConnectionKeychain: Sendable {
    public enum Failure: Error, Equatable {
        case keychain(OSStatus)
        case corrupt
    }

    public let service: String
    public let account: String
    /// Shares the item with the other processes in this access group, such as an iOS app group's extensions.
    public let accessGroup: String?

    public init(service: String = (Bundle.main.bundleIdentifier ?? "com.merimerimeri.bureau") + ".connection", account: String = "default",
                accessGroup: String? = nil) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
    }

    /// The item's identity. On the Mac, the data protection keychain (the iOS-style one) when the process is signed with
    /// a keychain access group. An unsigned or ad-hoc signed process (a dev build, the `bureau` CLI) gets
    /// `errSecMissingEntitlement` there and uses the login keychain instead, still on this Mac only.
    ///
    /// Login-keychain queries never show UI: a read that would need the person's approval fails with
    /// `errSecInteractionNotAllowed` at once instead of waiting on a dialog, which would hang the CLI.
    private func query(dataProtection: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        #if os(macOS)
        if dataProtection {
            q[kSecUseDataProtectionKeychain as String] = true
        } else {
            let context = LAContext()
            context.interactionNotAllowed = true
            q[kSecUseAuthenticationContext as String] = context
        }
        #endif
        return q
    }

    /// Runs `body` against the data protection keychain, or the login keychain where this process isn't entitled to
    /// it. Never on any other failure: a signed build must not trust a login-keychain item that any process of this
    /// user could have planted.
    private func withKeychain(_ body: ([String: Any]) -> OSStatus) -> OSStatus {
        let status = body(query(dataProtection: true))
        #if os(macOS)
        // Writes and deletes in an unentitled process fail with errSecMissingEntitlement, but reads only find nothing,
        // so a miss asks the probe whether this process has the data protection keychain at all.
        if status == errSecMissingEntitlement || (status == errSecItemNotFound && !Self.hasDataProtectionKeychain) {
            return body(query(dataProtection: false))
        }
        #endif
        return status
    }

    #if os(macOS)
    /// Whether this process may use the data protection keychain. Deleting an item that can't exist answers
    /// `errSecItemNotFound` when it may, and `errSecMissingEntitlement` when it isn't entitled. Asked once per process.
    static let hasDataProtectionKeychain: Bool = {
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.merimerimeri.bureau.keychain-probe",
            kSecAttrAccount as String: UUID().uuidString,
            kSecUseDataProtectionKeychain as String: true,
        ]
        return SecItemDelete(probe as CFDictionary) != errSecMissingEntitlement
    }()
    #endif

    public func load() throws -> Connection? {
        guard let data = try loadData() else { return nil }
        guard let connection = try? JSONDecoder().decode(Connection.self, from: data) else { throw Failure.corrupt }
        return connection
    }

    /// Whatever is kept under this service and account.
    public func loadData() throws -> Data? {
        var out: CFTypeRef?
        let status = withKeychain { base in
            var q = base
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            out = nil
            return SecItemCopyMatching(q as CFDictionary, &out)
        }
        if status == errSecItemNotFound { return nil }
        #if targetEnvironment(simulator)
        // An unsigned simulator build has no keychain, so nothing saved either.
        if status == errSecMissingEntitlement { return nil }
        #endif
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = out as? Data else { throw Failure.corrupt }
        return data
    }

    public func save(_ connection: Connection) throws { try save(data: JSONEncoder().encode(connection)) }

    public func save(data: Data) throws {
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

    /// Removes the item from both keychains on the Mac, so a copy left in the login keychain (by a dev build, or a
    /// stale one) can't connect again later.
    public func delete() throws {
        var statuses = [SecItemDelete(query(dataProtection: true) as CFDictionary)]
        #if os(macOS)
        statuses.append(SecItemDelete(query(dataProtection: false) as CFDictionary))
        #endif
        if let failure = statuses.first(where: { ![errSecSuccess, errSecItemNotFound, errSecMissingEntitlement].contains($0) }) {
            throw Failure.keychain(failure)
        }
    }
}
#endif
