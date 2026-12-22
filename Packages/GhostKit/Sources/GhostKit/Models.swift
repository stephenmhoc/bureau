import Foundation

public struct GhostSiteInfo: Decodable, Sendable, Equatable {
    public let title: String
    public let url: URL
    public let icon: URL?
    public let version: String?
}

public struct GhostUser: Decodable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let email: String?
}

public struct GhostTag: Codable, Sendable, Equatable, Hashable {
    public let id: String?
    public let name: String
    public let slug: String?
    /// How many posts use it, when asked for.
    public let count: Count?

    public struct Count: Codable, Sendable, Equatable, Hashable {
        public let posts: Int
    }

    public init(name: String) {
        self.id = nil
        self.name = name
        self.slug = nil
        self.count = nil
    }

    /// Internal tags start with `#` and are never shown publicly.
    public var isInternal: Bool { name.hasPrefix("#") }
}

public struct GhostPost: Decodable, Sendable, Equatable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case draft, published, scheduled, sent
    }

    public let id: String
    public let title: String
    public let slug: String
    public let status: Status
    public let url: URL?
    /// Opaque server timestamp; must be echoed back on edits for collision detection.
    public let updatedAt: String
    public let createdAt: Date?
    public let publishedAt: Date?
    public let excerpt: String?
    public let tags: [GhostTag]?
    /// Only present when asked for: `post(id:)` includes it, lists don't.
    public let html: String?
    /// Carries the marker of the note that created the post.
    public let codeinjectionFoot: String?

    enum CodingKeys: String, CodingKey {
        case id, title, slug, status, url, excerpt, tags, html
        case codeinjectionFoot = "codeinjection_foot"
        case updatedAt = "updated_at"
        case createdAt = "created_at"
        case publishedAt = "published_at"
    }

    /// `updatedAt` as a date, for showing and sorting.
    public var updatedDate: Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(updatedAt))
            ?? (try? Date(updatedAt, strategy: .iso8601))
    }
}

/// What's sent to Ghost.
public struct OutgoingPost: Sendable, Equatable {
    public var title: String
    public var html: String
    public var status: GhostPost.Status
    public var tags: [String]
    public var publishedAt: Date?
    /// Code injected at the end of the page. An HTML comment here never shows, and identifies a post, so a retry can
    /// find it if the first response was lost.
    public var footer: String?
    /// The end of its address. Nil leaves it to Ghost, which makes one from the title.
    public var slug: String?
    /// Shown in lists. Nil leaves what's there; empty clears it, so Ghost uses the first words.
    public var excerpt: String?

    public init(title: String, html: String, status: GhostPost.Status, tags: [String], publishedAt: Date? = nil) {
        self.title = title
        self.html = html
        self.status = status
        self.tags = tags
        self.publishedAt = publishedAt
    }
}
