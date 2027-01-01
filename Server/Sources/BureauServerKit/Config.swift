import Foundation

/// Everything the server reads from its environment.
///
/// - `BUREAU_KEY_FILE`: raw 32-byte X25519 private key (make one with `BureauServer keygen`). Required.
/// - `BUREAU_KEY_ID`: its key id, 0–255. Default 1.
/// - `BUREAU_PREVIOUS_KEY_FILE`, `BUREAU_PREVIOUS_KEY_ID`: an older key still accepted during rotation. Optional.
/// - `BUREAU_DEVICES`: path to the old JSON file `{"devices":[{"name":…,"tokenSHA256":…}]}`, or
///   `BUREAU_DEVICES_JSON` with the same JSON inline. Optional: imported into the database once at start. Devices are
///   added by registration, or `BureauServer admin new-token`, which need no restart.
/// - `BUREAU_TRUSTED_PROXIES`: comma-separated IPs, CIDR ranges or host names whose `CF-Connecting-IP` is believed,
///   such as `tunnel` (the cloudflared service). Empty: rate limits use the connection's own address.
/// - `BUREAU_RATE_IP`, `BUREAU_RATE_CALLER`, `BUREAU_RATE_FAILURES`, `BUREAU_RATE_REGISTER`: see `RateLimits`.
/// - `BUREAU_RELEASES_DIR`: the folder `GET /mac/<file>` serves the Mac update feed and disk images from. Unset: 404.
/// - `BUREAU_TIME_ZONE`: whose day limits and Nightly go by, such as `Europe/London`, until Settings has a time zone
///   (`BureauServer admin time-zone`, or an app). Default UTC.
/// - `BUREAU_DB`: SQLite path. Default `bureau.sqlite`.
/// - `BUREAU_BLOBS`: the folder for encrypted images and files. Default: `blobs`, next to the database.
/// - `BUREAU_BLOBS_MAX_MB`: how much it may hold. Default 5000. Uploads are also refused when the disk is nearly full.
/// - `BUREAU_REMARKABLE`: the folder another job fills with a reMarkable's pages, which become handwritten notes. It's only
///   read. Unset or empty: off. `BUREAU_REMARKABLE_READER` is who's shown as having read the handwriting, and
///   `BUREAU_REMARKABLE_SKIP` the notebooks and folders on the tablet to leave out, such as `Work,Journal/Private`.
/// - `BUREAU_AGENTS_PORT`: a port of its own for agents on the web, which can only call a plain MCP server (`POST /mcp`). Unset or
///   empty: off. It isn't sealed, so whatever ends TLS in front of it can read what agents do. `BUREAU_AGENTS_URL` is the public
///   address that leads there, such as `https://example.com/mcp`, for Settings to show, and `BUREAU_AGENTS_ALSO_URL` another that does.
/// - `PORT` (default 8080), `BUREAU_HOST` (default 0.0.0.0), `BUREAU_WAIT_SECONDS` (default 50).
public struct ServerConfig: Sendable {
    public var keys: KeyRing
    public var devices: DeviceRegistry
    public var databasePath: String?
    public var host: String
    public var port: Int
    public var waitTimeout: Duration
    public var replayWindow: TimeInterval
    public var maxBodyBytes: Int
    public var trustedProxies: TrustedProxies
    public var rateLimits: RateLimits
    public var releasesDirectory: String?
    /// nil: no images or files.
    public var blobsDirectory: String?
    public var maxBlobBytes: Int
    public var timeZone: TimeZone?
    /// nil: no handwritten pages.
    public var remarkable: RemarkableSource?
    /// nil: no pushes to the iPhone and iPad. Read apart (`APNsConfig.fromEnvironment`), so a mistake in it only turns them off.
    public var apns: APNsConfig?
    /// nil: agents on the web can't connect.
    public var webAgents: WebAgentsConfig?

    public init(keys: KeyRing, devices: DeviceRegistry, databasePath: String? = nil, host: String = "0.0.0.0", port: Int = 8080,
                waitTimeout: Duration = .seconds(50), replayWindow: TimeInterval = 300, maxBodyBytes: Int = 8 << 20,
                trustedProxies: TrustedProxies = .none, rateLimits: RateLimits = RateLimits(),
                releasesDirectory: String? = nil, blobsDirectory: String? = nil, maxBlobBytes: Int = 5_000_000_000,
                timeZone: TimeZone? = nil, remarkable: RemarkableSource? = nil,
                webAgents: WebAgentsConfig? = nil) {
        self.keys = keys
        self.devices = devices
        self.databasePath = databasePath
        self.host = host
        self.port = port
        self.waitTimeout = waitTimeout
        self.replayWindow = replayWindow
        self.maxBodyBytes = maxBodyBytes
        self.trustedProxies = trustedProxies
        self.rateLimits = rateLimits
        self.releasesDirectory = releasesDirectory
        self.blobsDirectory = blobsDirectory
        self.maxBlobBytes = maxBlobBytes
        self.timeZone = timeZone
        self.remarkable = remarkable
        self.webAgents = webAgents
    }

    public static func timeZone(_ env: [String: String]) throws -> TimeZone? {
        guard let name = env["BUREAU_TIME_ZONE"], !name.isEmpty else { return nil }
        guard let zone = TimeZone(identifier: name) else { throw ConfigError("BUREAU_TIME_ZONE must be a name like Europe/London") }
        return zone
    }

    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) throws -> ServerConfig {
        func keyID(_ name: String, default d: UInt8) throws -> UInt8 {
            guard let s = env[name] else { return d }
            guard let v = UInt8(s) else { throw ConfigError("\(name) must be 0–255") }
            return v
        }
        guard let keyFile = env["BUREAU_KEY_FILE"] else { throw ConfigError("BUREAU_KEY_FILE is not set (make a key with `BureauServer keygen <path>`)") }
        let current = (id: try keyID("BUREAU_KEY_ID", default: 1), privateKey: try KeyRing.readKey(at: keyFile))
        var previous: (id: UInt8, privateKey: Data)?
        if let prev = env["BUREAU_PREVIOUS_KEY_FILE"] {
            previous = (try keyID("BUREAU_PREVIOUS_KEY_ID", default: current.id &- 1), try KeyRing.readKey(at: prev))
        }

        let devices: DeviceRegistry
        if let path = env["BUREAU_DEVICES"] {
            guard let data = FileManager.default.contents(atPath: path) else { throw ConfigError("can't read BUREAU_DEVICES at \(path)") }
            devices = try DeviceRegistry(json: data)
        } else if let json = env["BUREAU_DEVICES_JSON"] {
            devices = try DeviceRegistry(json: Data(json.utf8))
        } else {
            devices = try DeviceRegistry()
        }

        var port = 8080
        if let p = env["PORT"] {
            guard let v = Int(p), (1...65535).contains(v) else { throw ConfigError("PORT must be 1–65535") }
            port = v
        }
        var wait = Duration.seconds(50)
        if let w = env["BUREAU_WAIT_SECONDS"] {
            guard let v = Double(w), v > 0, v <= 90 else { throw ConfigError("BUREAU_WAIT_SECONDS must be between 0 and 90") }
            wait = .milliseconds(Int(v * 1000))
        }
        var maxBlobs = 5000
        if let m = env["BUREAU_BLOBS_MAX_MB"] {
            guard let v = Int(m), (1...10_000_000).contains(v) else { throw ConfigError("BUREAU_BLOBS_MAX_MB must be a number of megabytes") }
            maxBlobs = v
        }
        let remarkable = env["BUREAU_REMARKABLE"].flatMap { $0.isEmpty ? nil : $0 }.map {
            RemarkableSource(directory: $0, reader: env["BUREAU_REMARKABLE_READER"], skip: (env["BUREAU_REMARKABLE_SKIP"] ?? "").split(separator: ",").map(String.init))
        }
        let database = env["BUREAU_DB"] ?? "bureau.sqlite"
        let blobs = env["BUREAU_BLOBS"] ?? URL(fileURLWithPath: database).deletingLastPathComponent().appendingPathComponent("blobs").path
        return ServerConfig(keys: try KeyRing(current: current, previous: previous), devices: devices,
                            databasePath: database, host: env["BUREAU_HOST"] ?? "0.0.0.0",
                            port: port, waitTimeout: wait,
                            trustedProxies: try TrustedProxies((env["BUREAU_TRUSTED_PROXIES"] ?? "").split(separator: ",").map(String.init)),
                            rateLimits: try RateLimits.fromEnvironment(env),
                            releasesDirectory: env["BUREAU_RELEASES_DIR"].flatMap { $0.isEmpty ? nil : $0 },
                            blobsDirectory: blobs, maxBlobBytes: maxBlobs * 1_000_000, timeZone: try timeZone(env),
                            remarkable: remarkable, webAgents: try WebAgentsConfig.fromEnvironment(env, sealedPort: port))
    }
}
