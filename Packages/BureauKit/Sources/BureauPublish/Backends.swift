import Foundation
import GhostKit

/// Why a site's current state stops a job.
enum SendStop: Error {
    /// The post there isn't the version last sent from Bureau.
    case changedThere
    /// The note is there already, sent by another device.
    case postedElsewhere(Landed)
}

/// What a kind of site has to do. Each `send` must be safe to repeat: it looks for what an earlier try left before it
/// makes anything, so an answer that was lost never leads to a second post.
protocol PublishBackend: Sendable {
    /// - Parameters:
    ///   - since: a time before which the note can't have been published.
    ///   - making: called just before a request that makes a new post, so the attempt is on disk first. If it throws,
    ///     nothing is sent.
    func send(_ job: PublishJob, since: Date, making: @Sendable () async throws -> Void) async throws -> Landed
    func upload(_ data: Data, filename: String, mimeType: String) async throws -> URL
}

extension PublishSite {
    func backend(session: URLSession) throws -> any PublishBackend {
        switch kind {
        case .ghost: GhostBackend(client: GhostClient(baseURL: address, credentials: try GhostCredentials(apiKey: key), session: session))
        case .microblog: MicroblogBackend(client: MicropubClient(token: key, destination: address.absoluteString, session: session))
        }
    }
}

// MARK: Ghost

/// Each post carries an HTML comment in its footer naming the note, and the job that last wrote it. That's how a retry
/// knows its own work, and how a second device finds the first one's post.
struct GhostBackend: PublishBackend {
    let client: GhostClient

    struct Marker: Equatable {
        var note: UUID
        var job: UUID

        var comment: String { "<!-- bureau:\(note.uuidString.lowercased()):\(job.uuidString.lowercased()) -->" }
        private static var pattern: Regex<(Substring, Substring, Substring)> { /<!-- bureau:([0-9a-f-]{36}):([0-9a-f-]{36}) -->/ }

        init(_ job: PublishJob) { (note, self.job) = (job.note, job.id) }

        init?(in footer: String) {
            guard let m = footer.firstMatch(of: Self.pattern), let note = UUID(uuidString: String(m.output.1)), let job = UUID(uuidString: String(m.output.2)) else { return nil }
            (self.note, self.job) = (note, job)
        }

        /// The footer with this marker in place of any before it, keeping whatever else I put there.
        func placed(in footer: String?) -> String {
            let rest = (footer ?? "").replacing(Self.pattern, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.isEmpty ? comment : rest + "\n" + comment
        }
    }

    func send(_ job: PublishJob, since: Date, making: @Sendable () async throws -> Void) async throws -> Landed {
        if let id = job.post { return try await update(try await client.post(id: id), with: job, checking: !job.replaces) }
        let mine = Set(job.attempts.map(\.job)).union([job.id])
        // Always, not only after a lost answer: another device may have published the note since this one last synced.
        if let there = try await client.post(createdSince: since, footer: { Marker(in: $0)?.note == job.note }) {
            guard let marker = Marker(in: there.codeinjectionFoot ?? ""), mine.contains(marker.job) else { throw SendStop.postedElsewhere(landed(there)) }
            if marker.job == job.id { return landed(there) }
            // From a job that was cancelled after it may have been sent, and it had been.
            return try await update(try await client.post(id: there.id), with: job, checking: false)
        }
        try await making()
        var post = outgoing(job)
        if !job.isDraft { post.publishedAt = job.date }
        post.footer = Marker(job).comment
        return landed(try await client.createPost(post))
    }

    private func update(_ there: GhostPost, with job: PublishJob, checking: Bool) async throws -> Landed {
        // This very job got through before, and the answer was lost.
        if Marker(in: there.codeinjectionFoot ?? "")?.job == job.id { return landed(there) }
        if checking, let version = job.version, version != there.updatedAt { throw SendStop.changedThere }
        let footer = Marker(job).placed(in: there.codeinjectionFoot)
        if job.action == .makeDraft {
            return landed(try await client.setStatus(id: there.id, updatedAt: there.updatedAt, .draft, footer: footer))
        }
        var post = outgoing(job)
        post.footer = footer
        do {
            return landed(try await client.updatePost(id: there.id, updatedAt: there.updatedAt, post))
        } catch let conflict as GhostError {
            guard case .conflict = conflict else { throw conflict }
            // Perhaps with this job's own earlier request, which only just got through.
            let now = try await client.post(id: there.id)
            guard Marker(in: now.codeinjectionFoot ?? "")?.job == job.id else { throw conflict }
            return landed(now)
        }
    }

    private func outgoing(_ job: PublishJob) -> OutgoingPost {
        let (title, markdown) = job.content()
        var post = EntryBuilder.post(title: title, markdown: markdown, tags: job.tags, status: job.isDraft ? .draft : .published, date: job.date)
        post.slug = job.slug
        post.excerpt = job.excerpt
        return post
    }

    private func landed(_ post: GhostPost) -> Landed {
        Landed(post: post.id, url: post.url, version: post.updatedAt, isDraft: post.status == .draft, slug: post.slug)
    }

    func upload(_ data: Data, filename: String, mimeType: String) async throws -> URL {
        try await client.uploadImage(data, filename: filename, mimeType: mimeType)
    }
}

// MARK: Micro.blog

/// Micro.blog keeps nothing hidden with a post, so a post is known by what was sent: its text and title, and its date,
/// which Bureau chooses to the second.
struct MicroblogBackend: PublishBackend {
    let client: MicropubClient

    func send(_ job: PublishJob, since: Date, making: @Sendable () async throws -> Void) async throws -> Landed {
        let (title, markdown) = job.content()
        if let url = job.post { return try await update(url, with: job, checking: !job.replaces) }
        let recent = try await client.posts(limit: 100, offset: 0)
        // Updating it finds nothing to do when it already says this.
        if let mine = recent.first(where: { isFrom(job.attempts, $0) }) { return try await update(mine.url, with: job, checking: false) }
        if let there = recent.first(where: { same($0, title: title, content: markdown, since: since) }) {
            // Another device's, or the one I made by hand. It's mine to leave as it is, but not to change without asking.
            guard isDone(there, job) else { throw SendStop.postedElsewhere(landed(there, url: there.url)) }
            return landed(there, url: there.url)
        }
        try await making()
        let url = try await client.create(title: title, content: markdown, categories: EntryBuilder.normalizedTags(job.tags),
                                          status: job.isDraft ? .draft : .published, published: job.date)
        return await read(url, job)
    }

    private func update(_ url: String, with job: PublishJob, checking: Bool) async throws -> Landed {
        // Nothing on their side refuses an edit to an older version, so it's compared first.
        let there = try await client.post(url: url)
        let (title, markdown) = job.content()
        if job.action == .makeDraft {
            if there.status == .draft { return landed(there, url: url) }
            if checking, let version = job.version, version != there.version { throw SendStop.changedThere }
            return await read(try await client.setStatus(url: url, .draft), job)
        }
        let tags = EntryBuilder.normalizedTags(job.tags)
        if isDone(there, job) { return landed(there, url: url) }
        if checking, let version = job.version, version != there.version { throw SendStop.changedThere }
        return await read(try await client.update(url: url, title: title, content: markdown, categories: tags, status: job.isDraft ? .draft : .published), job)
    }

    /// Whether the post is already all that the job would make it.
    private func isDone(_ post: MicropubPost, _ job: PublishJob) -> Bool {
        let (title, markdown) = job.content()
        return Self.plain(post.content) == Self.plain(markdown) && Self.plain(post.title) == Self.plain(title)
            && (post.status == .draft) == job.isDraft && Set(post.categories) == Set(EntryBuilder.normalizedTags(job.tags))
    }

    /// The post is there whatever happens now, so failing to read it back isn't a failure to send it. Without its version,
    /// a change made there before the next update isn't noticed.
    private func read(_ url: String, _ job: PublishJob) async -> Landed {
        let isDraft = job.isDraft || job.action == .makeDraft
        guard let post = try? await client.post(url: url) else { return Landed(post: url, url: URL(string: url), version: nil, isDraft: isDraft, slug: nil) }
        return landed(post, url: url)
    }

    private func landed(_ post: MicropubPost, url: String) -> Landed {
        Landed(post: url, url: URL(string: url), version: post.version, isDraft: post.status == .draft, slug: nil)
    }

    /// Pictures count by their descriptions, since each device puts its own copies on the site.
    private func same(_ post: MicropubPost, title: String, content: String, since: Date) -> Bool {
        (Self.plain(post.content) == Self.plain(content) || Self.words(post.content).map { $0 == Self.words(content) } == true) && Self.plain(post.title) == Self.plain(title) && (post.published ?? .distantPast) >= since
    }

    private func isFrom(_ attempts: [PublishJob.Attempt], _ post: MicropubPost) -> Bool {
        attempts.contains { a in
            // The date alone could be another note's, so it has to start the same way too, however Micro.blog tidied it.
            if let date = post.published, abs(date.timeIntervalSince(a.date)) < 1, Self.start(post.title + post.content) == Self.start(a.title + a.content) { return true }
            // Two minutes, for clocks that differ.
            return same(post, title: a.title, content: a.content, since: min(a.date, a.at).addingTimeInterval(-120))
        }
    }

    /// The text without its pictures' addresses, or nil when there's nothing else to know it by.
    private static func words(_ text: String) -> String? {
        let out = plain(text).replacing(/!\[([^\]]*)\]\([^)]*\)/) { "![\($0.output.1)]" }
        return out.contains { $0.isLetter } ? out : nil
    }

    private static func start(_ text: String) -> String { String(text.lazy.filter { $0.isLetter || $0.isNumber }.prefix(60)) }

    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func upload(_ data: Data, filename: String, mimeType: String) async throws -> URL {
        try await client.uploadImage(data, filename: filename, mimeType: mimeType)
    }
}
