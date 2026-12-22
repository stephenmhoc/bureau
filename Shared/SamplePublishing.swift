import BureauKit
import BureauPublish
import Foundation

/// Sites kept only in memory, for a library that isn't real.
nonisolated private final class NoSites: SiteKeeping, @unchecked Sendable {
    private let lock = NSLock()
    private var sites: [PublishSite] = []
    func load() throws -> [PublishSite] { lock.withLock { sites } }
    func save(_ new: [PublishSite]) throws { lock.withLock { sites = new } }
}

/// Answers every request as if there were no network, so nothing leaves the device.
nonisolated private final class NoNetwork: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

extension Publishing {
    /// For sample data and tests: no Keychain and no network.
    static func unconnected() -> Publishing {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoNetwork.self]
        return Publishing(keeper: NoSites(), session: URLSession(configuration: config), watchesNetwork: false)
    }
}

#if DEBUG
/// Two made-up blogs for the sample library. `-BureauSamplePublished YES` has the sample post published and changed since,
/// `-BureauSampleOutbox YES` has it waiting, and `-BureauSampleNoBlogs YES` has no blogs.
@MainActor
enum SamplePublishing {
    static func fill(_ publishing: Publishing, _ library: Library) {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "BureauSampleNoBlogs") else { return }
        let ghost = PublishSite(kind: .ghost, name: "My Site", address: URL(string: "https://blog.example.com")!, key: "sample:" + String(repeating: "ab", count: 32))
        let micro = PublishSite(kind: .microblog, name: "Micro.blog", address: URL(string: "https://example.micro.blog/")!, key: "sample")
        try? publishing.add(ghost)
        try? publishing.add(micro)
        guard let note = library.snapshot.notes.first(where: { $0.title == "Why I switched tools" }) else { return }
        if d.bool(forKey: "BureauSamplePublished") {
            var post = Publication(site: ghost.id, post: "1", status: .published, at: .now)
            (post.name, post.url, post.digest) = (ghost.name, URL(string: "https://blog.example.com/why/"), "before")
            (post.slug, post.tags) = ("why", ["tools"])
            _ = try? library.recordPublished([post], on: note.id)
        }
        if d.bool(forKey: "BureauSampleOutbox") { try? publishing.publish([PublishJob(note: note.id, site: ghost, title: note.title, body: note.body)]) }
    }
}
#endif
