import AsyncHTTPClient
import BureauEngine
import BureauWire
import Crypto
import Foundation
import NIOCore

/// The key that lets this server send through Apple's push service: a `.p8` file from developer.apple.com, and whose it is.
public struct APNsConfig: Sendable {
    /// Not the key itself, which can't be shared between tasks on Linux.
    private let secret: Data
    public var keyID: String
    public var teamID: String
    /// The app's bundle id.
    public var topic: String

    public init(key: P256.Signing.PrivateKey, keyID: String, teamID: String, topic: String) {
        (secret, self.keyID, self.teamID, self.topic) = (key.rawRepresentation, keyID, teamID, topic)
    }

    func key() throws -> P256.Signing.PrivateKey { try .init(rawRepresentation: secret) }

    /// - `BUREAU_APNS_KEY_FILE`: the `.p8` file. Unset or empty: no pushes.
    /// - `BUREAU_APNS_KEY_ID`, `BUREAU_APNS_TEAM_ID`: ten characters each. `BUREAU_APNS_TOPIC`: the app's bundle id.
    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) throws -> APNsConfig? {
        guard let path = env["BUREAU_APNS_KEY_FILE"], !path.isEmpty else { return nil }
        func id(_ name: String) throws -> String {
            guard let v = env[name], v.count == 10, v.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isUppercase) }) else { throw ConfigError("\(name) must be ten letters and digits") }
            return v
        }
        guard let topic = env["BUREAU_APNS_TOPIC"], !topic.isEmpty else { throw ConfigError("BUREAU_APNS_TOPIC is not set") }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw ConfigError("can't read BUREAU_APNS_KEY_FILE") }
        // Never the parser's own error, which could have some of the key in it.
        guard let key = try? P256.Signing.PrivateKey(pemRepresentation: text) else { throw ConfigError("BUREAU_APNS_KEY_FILE isn't a .p8 key") }
        return APNsConfig(key: key, keyID: try id("BUREAU_APNS_KEY_ID"), teamID: try id("BUREAU_APNS_TEAM_ID"), topic: topic)
    }
}

/// One push, as Apple's service takes it.
public struct APNsPush: Sendable, Equatable {
    public enum Kind: String, Sendable { case alert, background }
    public var kind: Kind
    public var payload: Data
    public var collapse: String?
    /// Apple keeps it for a device it can't reach until then. nil: it tries once.
    public var expires: Date?
    /// Sent at once, lighting up the screen, rather than when it suits the battery.
    public var isUrgent: Bool

    /// - Parameter keeps: whether it may wait for a phone that's off. Apple holds one notification per app, normally the
    ///   newest, so one of less weight mustn't take the place of a question.
    ///
    /// The words are what the phone shows if it can't fetch the rest.
    static func notice(_ kind: NoticeKind, todo: UUID, keeps: Bool, now: Date) -> APNsPush {
        var aps: [String: any Encodable & Sendable] = ["mutable-content": 1, "thread-id": "agents", "alert": ["title": "Bureau", "body": kind == .ask ? "Something needs you" : "An agent finished a to-do"]]
        if kind == .ask { aps["sound"] = "default" }
        aps["interruption-level"] = kind == .ask ? "active" : "passive"
        var body: [String: Any] = ["aps": aps, NoticeKey.todo: todo.uuidString]
        if kind == .done { body[NoticeKey.done] = 1 }
        return APNsPush(kind: .alert, payload: json(body), collapse: NoticeKey.identifier(todo), expires: keeps ? now.addingTimeInterval(Notices.lifetime) : nil, isUrgent: kind == .ask)
    }

    /// Wakes the app to sync.
    static let sync = APNsPush(kind: .background, payload: json(["aps": ["content-available": 1]]), collapse: nil, expires: nil, isUrgent: false)

    private static func json(_ value: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: value, options: .sortedKeys)) ?? Data() }
}

/// What became of a push.
public enum APNsAnswer: Sendable, Equatable {
    case sent
    /// The token is no good any more. `since`: when Apple knew, if it said.
    case gone(since: Date?)
    /// Worth sending again, after this long.
    case later(TimeInterval)
    /// Nothing for this environment will get through until someone puts the key or its settings right.
    case refused(String)
    /// This one never will.
    case dropped(String)
}

/// Sends pushes over HTTP/2, which AsyncHTTPClient settles on with Apple's servers by itself.
public actor APNsSender {
    private let config: APNsConfig
    private let http: HTTPClient
    private let hosts: [PushEnvironment: String]
    private var token: (text: String, made: Date)?

    public static let apple: [PushEnvironment: String] = [.production: "https://api.push.apple.com", .sandbox: "https://api.sandbox.push.apple.com"]

    /// Apple refuses a token over an hour old, and one renewed more than every 20 minutes.
    static let tokenAge: TimeInterval = 45 * 60, youngestTokenAge: TimeInterval = 20 * 60

    public init(_ config: APNsConfig, hosts: [PushEnvironment: String] = APNsSender.apple, client: HTTPClient? = nil) {
        (self.config, self.hosts) = (config, hosts)
        http = client ?? HTTPClient(configuration: Self.configuration())
    }

    public static func configuration() -> HTTPClient.Configuration {
        var c = HTTPClient.Configuration(redirectConfiguration: .disallow, timeout: .init(connect: .seconds(10)))
        // A few pushes a day don't need a connection kept for hours, which a router may have dropped without a word.
        c.connectionPool.idleTimeout = .minutes(5)
        c.httpVersion = .automatic
        return c
    }

    public func shutdown() async { try? await http.shutdown() }

    public func send(_ push: APNsPush, to device: String, _ environment: PushEnvironment, now: Date = Date()) async -> APNsAnswer {
        let answer = await attempt(push, to: device, environment, now: now)
        // Its clock and ours may differ. Once more with a new one, unless Apple would think that too soon.
        guard case .refused("ExpiredProviderToken") = answer, let made = token?.made, now.timeIntervalSince(made) >= Self.youngestTokenAge else { return answer }
        token = nil
        return await attempt(push, to: device, environment, now: now)
    }

    private func attempt(_ push: APNsPush, to device: String, _ environment: PushEnvironment, now: Date) async -> APNsAnswer {
        do {
            var request = HTTPClientRequest(url: "\(hosts[environment]!)/3/device/\(device)")
            request.method = .POST
            request.headers = [
                "authorization": "bearer \(try bearer(now: now))", "apns-topic": config.topic, "apns-push-type": push.kind.rawValue,
                "apns-priority": push.isUrgent ? "10" : "5", "apns-expiration": String(push.expires.map { Int($0.timeIntervalSince1970) } ?? 0),
                "apns-id": UUID().uuidString.lowercased(), "content-type": "application/json",
            ]
            if let id = push.collapse { request.headers.add(name: "apns-collapse-id", value: id) }
            request.body = .bytes(ByteBuffer(bytes: push.payload))
            let response = try await http.execute(request, timeout: .seconds(20))
            if response.status.code == 200 { return .sent }
            let body = try await response.body.collect(upTo: 4096)
            let why = try? JSONDecoder().decode(Reason.self, from: Data(body.readableBytesView))
            return Self.read(Int(response.status.code), why?.reason ?? "", timestamp: why?.timestamp)
        } catch {
            // Not reached, or cut off on the way.
            return .later(10)
        }
    }

    private struct Reason: Decodable {
        var reason: String
        var timestamp: Double?
    }

    /// developer.apple.com, "Handling notification responses from APNs".
    static func read(_ status: Int, _ reason: String, timestamp: Double? = nil) -> APNsAnswer {
        switch (status, reason) {
        case (410, _): .gone(since: timestamp.map { Date(timeIntervalSince1970: $0 / 1000) })
        case (_, "BadDeviceToken"): .gone(since: nil)
        case (429, "TooManyProviderTokenUpdates"): .later(youngestTokenAge)
        case (429, _): .later(60)
        // "After 15 minutes, you can retry."
        case (500..., _): .later(15 * 60)
        case (403, _), (400, "BadTopic"), (400, "TopicDisallowed"), (400, "MissingTopic"), (400, "DeviceTokenNotForTopic"): .refused(reason)
        default: .dropped(reason.isEmpty ? String(status) : reason)
        }
    }

    private func bearer(now: Date) throws -> String {
        if let token, now.timeIntervalSince(token.made) < Self.tokenAge, token.made <= now { return token.text }
        let text = try Self.jwt(config, now: now)
        token = (text, now)
        return text
    }

    static func jwt(_ config: APNsConfig, now: Date) throws -> String {
        func part(_ json: String) -> String { base64URL(Data(json.utf8)) }
        let signed = part(#"{"alg":"ES256","kid":"\#(config.keyID)"}"#) + "." + part(#"{"iss":"\#(config.teamID)","iat":\#(Int(now.timeIntervalSince1970))}"#)
        return signed + "." + base64URL(try config.key().signature(for: Data(signed.utf8)).rawRepresentation)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
