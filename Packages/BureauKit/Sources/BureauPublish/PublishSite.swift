import BureauKit
import Foundation
import GhostKit

public enum SiteKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case ghost, microblog

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .ghost: "Ghost"
        case .microblog: "Micro.blog"
        }
    }
}

/// A blog this device can publish to, with its key. Kept whole in this device's Keychain, never synced, and never in a
/// file or a log. Bureau's own server never sees the key.
public struct PublishSite: Codable, Sendable, Hashable, Identifiable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var kind: SiteKind
    public var name: String
    /// The Ghost site's address, or Micro.blog's own id for the blog, which is an address too.
    public var address: URL
    var key: String

    /// The same on every device that has this site, so a note can say where it's published.
    public var id: String { "\(kind.rawValue):\(address.absoluteString)" }
    public var host: String { address.host() ?? address.absoluteString }

    /// Whether this is set up for that blog of a Micro.blog account.
    public func isFor(_ blog: SiteSetup.Blog) -> Bool { URL(string: blog.id).map { PublishSite(kind: kind, name: "", address: $0, key: "").id == id } ?? false }

    /// Without the key, in case it's ever printed or logged.
    public var description: String { "PublishSite(\(kind.rawValue))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["kind": kind]) }

    public init(kind: SiteKind, name: String, address: URL, key: String) {
        self.kind = kind
        self.name = name
        self.key = key
        var parts = URLComponents(url: address, resolvingAgainstBaseURL: false)
        parts?.host = address.host()?.lowercased()
        parts?.user = nil
        parts?.password = nil
        self.address = parts?.url ?? address
    }
}

/// Where the sites are kept: the Keychain, except in tests.
public protocol SiteKeeping: Sendable {
    func load() throws -> [PublishSite]
    func save(_ sites: [PublishSite]) throws
}

/// All of this device's sites in one Keychain item: readable after the first unlock, so the outbox can send in the
/// background, on this device only.
public struct SiteKeychain: SiteKeeping {
    private let item: ConnectionKeychain

    public init(service: String = (Bundle.main.bundleIdentifier ?? "com.merimerimeri.bureau") + ".publishing") {
        item = ConnectionKeychain(service: service, account: "sites")
    }

    public func load() throws -> [PublishSite] { try item.loadData().map { try JSONDecoder().decode([PublishSite].self, from: $0) } ?? [] }

    public func save(_ sites: [PublishSite]) throws {
        if sites.isEmpty { try item.delete() } else { try item.save(data: JSONEncoder().encode(sites)) }
    }
}

/// Checking a key before it's kept.
public enum SiteSetup {
    /// A blog on a Micro.blog account.
    public struct Blog: Sendable, Hashable, Identifiable {
        public var id: String
        public var name: String
    }

    /// Checks a Ghost address and key against the site itself, and names it after the site if `name` is empty.
    public static func ghost(address: String, key: String, name: String = "", session: URLSession = GhostClient.privateSession) async throws -> PublishSite {
        let url = try GhostClient.normalizeSiteURL(address), credentials = try GhostCredentials(apiKey: key)
        let client = GhostClient(baseURL: url, credentials: credentials, session: session)
        // The site's own details are public; listing posts is what proves the key works.
        _ = try await client.recentPosts(limit: 1)
        var name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = try await client.site().title }
        return PublishSite(kind: .ghost, name: name.isEmpty ? url.host() ?? "Ghost" : name, address: url, key: credentials.apiKey)
    }

    /// The blogs a Micro.blog token can post to. Asking is what proves the token works.
    public static func blogs(token: String, session: URLSession = GhostClient.privateSession) async throws -> [Blog] {
        try await MicropubClient(token: token.trimmingCharacters(in: .whitespacesAndNewlines), session: session).destinations()
            .map { Blog(id: $0.uid, name: $0.title.flatMap { $0.isEmpty ? nil : $0 } ?? $0.name) }
    }

    public static func microblog(_ blog: Blog, token: String, name: String = "") throws -> PublishSite {
        guard let url = URL(string: blog.id), url.host() != nil, ["http", "https"].contains(url.scheme?.lowercased()) else { throw GhostError.invalidURL }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return PublishSite(kind: .microblog, name: name.isEmpty ? blog.name : name, address: url,
                           key: token.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether a site that's set up still answers to its key.
    public static func test(_ site: PublishSite, session: URLSession = GhostClient.privateSession) async throws {
        switch site.kind {
        case .ghost:
            _ = try await GhostClient(baseURL: site.address, credentials: GhostCredentials(apiKey: site.key), session: session).recentPosts(limit: 1)
        case .microblog:
            guard try await blogs(token: site.key, session: session).contains(where: { site.isFor($0) }) else { throw GhostError.notFound }
        }
    }
}
