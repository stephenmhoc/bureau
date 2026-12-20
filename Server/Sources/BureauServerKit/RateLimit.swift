import Foundation
import NIOCore
import Synchronization
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Token buckets by key, such as an IP address or a device. Each key starts full with `capacity` and refills at
/// `perSecond`; a request takes one. Idle keys are forgotten, and the table never holds more than `maxKeys`.
public final class RateLimiter: Sendable {
    public struct Rule: Sendable, Equatable {
        public var capacity: Double
        public var perSecond: Double
        public init(capacity: Double, perSecond: Double) { self.capacity = capacity; self.perSecond = perSecond }

        /// Reads `capacity/per-minute`, such as `120/240`.
        public init?(_ text: String) {
            let parts = text.split(separator: "/")
            guard parts.count == 2, let c = Double(parts[0]), let m = Double(parts[1]), c >= 1, m > 0 else { return nil }
            self.init(capacity: c, perSecond: m / 60)
        }
    }

    public enum Decision: Sendable, Equatable {
        case allowed
        /// Whole seconds until one more request would be allowed.
        case limited(retryAfter: Int)
    }

    struct Bucket { var tokens: Double; var updated: Double }

    public let rule: Rule
    let maxKeys: Int
    private let buckets = Mutex<[String: Bucket]>([:])

    public init(_ rule: Rule, maxKeys: Int = 10_000) {
        self.rule = rule
        self.maxKeys = maxKeys
    }

    /// Takes `cost` from `key`'s bucket if it has that much.
    public func take(_ key: String, cost: Double = 1, now: Double = RateLimiter.now()) -> Decision {
        buckets.withLock { buckets in
            var b = refilled(buckets[key], now: now)
            defer {
                buckets[key] = b
                if buckets.count > maxKeys { prune(&buckets, now: now) }
            }
            guard b.tokens >= cost else { return .limited(retryAfter: retryAfter(b, cost: cost)) }
            b.tokens -= cost
            return .allowed
        }
    }

    /// Whether `key` has at least one left, without taking it.
    public func check(_ key: String, now: Double = RateLimiter.now()) -> Decision {
        buckets.withLock { buckets in
            let b = refilled(buckets[key], now: now)
            return b.tokens >= 1 ? .allowed : .limited(retryAfter: retryAfter(b, cost: 1))
        }
    }

    public var count: Int { buckets.withLock { $0.count } }

    private func refilled(_ bucket: Bucket?, now: Double) -> Bucket {
        guard var b = bucket else { return Bucket(tokens: rule.capacity, updated: now) }
        b.tokens = min(rule.capacity, b.tokens + max(0, now - b.updated) * rule.perSecond)
        b.updated = now
        return b
    }

    private func retryAfter(_ b: Bucket, cost: Double) -> Int {
        max(1, Int(((cost - b.tokens) / rule.perSecond).rounded(.up)))
    }

    /// Drops buckets that have refilled completely (they'd start full anyway), then, if that isn't enough, the
    /// longest idle.
    private func prune(_ buckets: inout [String: Bucket], now: Double) {
        let full = rule.capacity / rule.perSecond
        buckets = buckets.filter { now - $0.value.updated < full }
        if buckets.count > maxKeys {
            let keep = buckets.sorted { $0.value.updated > $1.value.updated }.prefix(maxKeys * 3 / 4)
            buckets = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    public static func now() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
    }
}

/// The server's rate limits. Cloudflare can't see paths, so these are the only ones that know which route is hit.
public struct RateLimits: Sendable {
    /// Every request to `/x` from one address, before the envelope is opened.
    public var perIP = RateLimiter.Rule(capacity: 120, perSecond: 4)
    /// Every sealed request from one device or agent, once authenticated.
    public var perCaller = RateLimiter.Rule(capacity: 240, perSecond: 4)
    /// Wrong tokens, setup codes and claim secrets from one address. Once empty, the address is refused outright.
    public var failuresPerIP = RateLimiter.Rule(capacity: 10, perSecond: 1.0 / 30)
    /// Registrations from one address: each takes a setup code.
    public var registrationsPerIP = RateLimiter.Rule(capacity: 5, perSecond: 1.0 / 60)

    public init() {}

    /// Overrides from `BUREAU_RATE_IP`, `BUREAU_RATE_CALLER`, `BUREAU_RATE_FAILURES`, `BUREAU_RATE_REGISTER`, each
    /// `capacity/per-minute`.
    public static func fromEnvironment(_ env: [String: String]) throws -> RateLimits {
        var limits = RateLimits()
        func rule(_ name: String, _ keyPath: WritableKeyPath<RateLimits, RateLimiter.Rule>) throws {
            guard let text = env[name] else { return }
            guard let r = RateLimiter.Rule(text) else { throw ConfigError("\(name) must look like 120/240 (burst/per minute)") }
            limits[keyPath: keyPath] = r
        }
        try rule("BUREAU_RATE_IP", \.perIP)
        try rule("BUREAU_RATE_CALLER", \.perCaller)
        try rule("BUREAU_RATE_FAILURES", \.failuresPerIP)
        try rule("BUREAU_RATE_REGISTER", \.registrationsPerIP)
        return limits
    }
}

/// The limiters of one running server.
public struct Limiters: Sendable {
    public let perIP: RateLimiter
    public let perCaller: RateLimiter
    public let failures: RateLimiter
    public let registrations: RateLimiter

    public init(_ limits: RateLimits) {
        perIP = RateLimiter(limits.perIP)
        perCaller = RateLimiter(limits.perCaller)
        failures = RateLimiter(limits.failuresPerIP)
        registrations = RateLimiter(limits.registrationsPerIP)
    }
}

/// Works out the client's address. Behind the Cloudflare Tunnel every connection comes from `cloudflared`, so the
/// real address is in `CF-Connecting-IP`; that header is believed only when the connection itself comes from a
/// trusted proxy, since anyone else could set it.
///
/// Trusted proxies are IP addresses, CIDR ranges or host names (such as the compose service `tunnel`), from
/// `BUREAU_TRUSTED_PROXIES`. Host names are looked up again every 30 seconds, so a restarted `cloudflared` with a new
/// address is picked up.
public final class TrustedProxies: Sendable {
    struct Network: Sendable, Equatable {
        var address: [UInt8]
        var prefix: Int
        func contains(_ ip: [UInt8]) -> Bool {
            guard ip.count == address.count else { return false }
            var bits = prefix
            for i in address.indices {
                guard bits > 0 else { return true }
                let mask: UInt8 = bits >= 8 ? 0xFF : ~(0xFF >> UInt8(bits))
                if ip[i] & mask != address[i] & mask { return false }
                bits -= 8
            }
            return true
        }
    }

    let networks: [Network]
    let hostnames: [String]
    private let resolved = Mutex<(addresses: Set<[UInt8]>, at: Double)>(([], -.infinity))

    public init(_ entries: [String]) throws {
        var networks: [Network] = [], hostnames: [String] = []
        for raw in entries.map({ $0.trimmingCharacters(in: .whitespaces) }) where !raw.isEmpty {
            let parts = raw.split(separator: "/", maxSplits: 1).map(String.init)
            if let ip = Self.parseIP(parts[0]) {
                let prefix = parts.count == 2 ? Int(parts[1]) : ip.count * 8
                guard let prefix, (0...(ip.count * 8)).contains(prefix) else { throw ConfigError("bad trusted proxy \(raw)") }
                networks.append(Network(address: ip, prefix: prefix))
            } else {
                guard parts.count == 1, raw.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else {
                    throw ConfigError("bad trusted proxy \(raw)")
                }
                hostnames.append(raw)
            }
        }
        self.networks = networks
        self.hostnames = hostnames
    }

    public static let none = try! TrustedProxies([])

    public var isEmpty: Bool { networks.isEmpty && hostnames.isEmpty }

    /// The address to rate-limit: `CF-Connecting-IP` from a trusted proxy, otherwise the peer's own address.
    public func clientAddress(peer: String?, forwarded: String?) -> String {
        guard let peer else { return "unknown" }
        guard let forwarded, let peerIP = Self.parseIP(peer), isTrusted(peerIP) else { return peer }
        let candidate = forwarded.trimmingCharacters(in: .whitespaces)
        return Self.parseIP(candidate) != nil ? candidate : peer
    }

    func isTrusted(_ ip: [UInt8], now: Double = RateLimiter.now()) -> Bool {
        if networks.contains(where: { $0.contains(ip) }) { return true }
        guard !hostnames.isEmpty else { return false }
        return addresses(now: now).contains(ip)
    }

    private func addresses(now: Double) -> Set<[UInt8]> {
        let current = resolved.withLock { $0 }
        if now - current.at < 30 { return current.addresses }
        // getaddrinfo blocks, but only for a name on the compose network's own DNS, and at most every 30 seconds.
        let fresh = Set(hostnames.flatMap(Self.lookup))
        resolved.withLock { $0 = (fresh, now) }
        return fresh
    }

    static func lookup(_ host: String) -> [[UInt8]] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return [] }
        defer { freeaddrinfo(first) }
        var out: [[UInt8]] = []
        var next: UnsafeMutablePointer<addrinfo>? = first
        while let ai = next {
            if let sa = ai.pointee.ai_addr {
                if ai.pointee.ai_family == AF_INET {
                    sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                        withUnsafeBytes(of: sin.pointee.sin_addr) { out.append(Array($0)) }
                    }
                } else if ai.pointee.ai_family == AF_INET6 {
                    sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sin6 in
                        withUnsafeBytes(of: sin6.pointee.sin6_addr) { out.append(Array($0)) }
                    }
                }
            }
            next = ai.pointee.ai_next
        }
        return out
    }

    /// IPv4 as 4 bytes, IPv6 as 16. An IPv4-mapped IPv6 address (`::ffff:a.b.c.d`) is read as its IPv4 address.
    static func parseIP(_ text: String) -> [UInt8]? {
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 { return withUnsafeBytes(of: v4) { Array($0) } }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, text, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF { return Array(bytes[12...]) }
            return bytes
        }
        return nil
    }
}

extension SocketAddress {
    /// The bare address, without the port.
    var bareIP: String? { ipAddress }
}
