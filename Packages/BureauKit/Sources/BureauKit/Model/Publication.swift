import BureauCore
import CryptoKit
import Foundation

/// A note's post on one site, from its `published` field. Every device sees it; only one that has the site's key can
/// change the post.
public struct Publication: Hashable, Sendable, Identifiable {
    public enum Status: String, Sendable, Codable { case published, draft, scheduled, gone }

    /// Everything the entry holds, including what a newer version of Bureau put there.
    private var fields: [String: Value]

    /// Which site, the same on every device: `ghost:https://blog.example.com`.
    public var site: String { fields["site"]?.string ?? "" }
    public var id: String { site }

    /// - Parameter post: the post's id on the site.
    public init(site: String, post: String, status: Status, at: Date) {
        fields = ["site": .string(site), "post": .string(post), "status": .string(status.rawValue), "at": .string(ISO.string(at))]
        changed = at
    }

    init?(_ value: Value) {
        guard case .object(let f) = value, f["site"]?.string?.isEmpty == false, f["post"]?.string?.isEmpty == false,
              f["status"]?.string.flatMap(Status.init) != nil else { return nil }
        fields = f
    }

    public var value: Value { .object(fields) }

    private subscript(key: String) -> String? {
        get { fields[key]?.string }
        set { fields[key] = newValue.map { .string($0) } }
    }

    public var post: String { get { self["post"] ?? "" } set { self["post"] = newValue } }
    public var status: Status { get { self["status"].flatMap(Status.init) ?? .gone } set { self["status"] = newValue.rawValue } }
    /// When it was first sent.
    public var at: Date { self["at"].flatMap(ISO.date) ?? .distantPast }
    /// When this entry last changed. Two devices can each write the list; the newer entry for a site is the true one.
    public var changed: Date {
        get { self["changed"].flatMap(ISO.date) ?? .distantPast }
        set { self["changed"] = ISO.fractional.string(from: newValue) }
    }
    /// What the site was called on the device that sent it.
    public var name: String? { get { self["name"] } set { self["name"] = newValue } }
    public var url: URL? {
        get { self["url"].flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil } }
        // The schema takes no other, so one would keep the whole list from syncing.
        set { self["url"] = newValue.flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0.absoluteString : nil } }
    }
    /// The site's own mark of which version of the post this is, to notice changes made there.
    public var version: String? { get { self["version"] } set { self["version"] = newValue } }
    /// `Publication.digest` of what was sent, to notice that the note has changed since.
    public var digest: String? { get { self["digest"] } set { self["digest"] = newValue } }
    public var slug: String? { get { self["slug"] } set { self["slug"] = newValue } }
    public var excerpt: String? { get { self["excerpt"] } set { self["excerpt"] = newValue } }
    /// The random id the note's posts carry, so a device can find one whose answer it never got. It says nothing about the note.
    public var mark: UUID? { get { self["mark"].flatMap(UUID.init(uuidString:)) } set { self["mark"] = newValue?.uuidString.lowercased() } }
    /// The site drops that id from its posts.
    public var isUnmarked: Bool { get { fields["unmarked"] == true } set { fields["unmarked"] = newValue ? true : nil } }
    /// The address it links to, when the post is only a link and the first paragraph.
    public var link: String? { get { self["link"] } set { self["link"] = newValue } }
    public var tags: [String] {
        get { if case .array(let a) = fields["tags"] { a.compactMap(\.string) } else { [] } }
        set { fields["tags"] = .array(newValue.map { .string($0) }) }
    }

    /// Where the note's images are on the site, by attachment, so another device's update needn't put them there again.
    public var images: [UUID: URL] {
        get {
            guard case .object(let o) = fields["images"] else { return [:] }
            return Dictionary(o.compactMap { key, value in
                guard let id = UUID(uuidString: key), let url = value.string.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
                return (id, url)
            }) { a, _ in a }
        }
        set { fields["images"] = newValue.isEmpty ? nil : .object(Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.uuidString.lowercased(), .string($0.value.absoluteString)) })) }
    }

    /// Whether the note no longer says what was sent.
    public func isBehind(_ note: Note) -> Bool { status != .gone && digest != nil && digest != Self.digest(title: note.title, body: note.body) }

    public static func digest(title: String, body: String) -> String {
        SHA256.hash(data: Data((title + "\u{0}" + body).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: The list

    public static func list(_ value: Value?) -> [Publication] {
        guard case .array(let items) = value else { return [] }
        return items.compactMap(Publication.init)
    }

    /// Both lists as one: for a site in both, the entry that changed last.
    public static func merged(_ a: [Publication], _ b: [Publication]) -> [Publication] {
        var out = a
        for p in b {
            if let i = out.firstIndex(where: { $0.site == p.site }) { if p.changed > out[i].changed { out[i] = p } } else { out.append(p) }
        }
        return out
    }
}

public extension Library {
    /// Adds what a device knows about a note's posts to its `published` list. Nothing is written when the list has it all.
    /// Not something to undo: the posts are out there. Returns whether anything was written.
    @discardableResult
    func recordPublished(_ posts: [Publication], on id: UUID) throws -> Bool {
        let ref = RecordRef(.note, id)
        guard let state = try store.record(ref), !state.deleted else { return false }
        let before = Publication.list(state.fields[Schema.published]), after = Publication.merged(before, posts)
        guard after != before else { return false }
        _ = try store.perform(.set([Schema.published: .array(after.map(\.value))]), on: ref)
        reload()
        onLocalChange()
        return true
    }
}
