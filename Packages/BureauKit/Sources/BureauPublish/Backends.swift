import BureauKit
import Foundation
import GhostKit

/// Why a site's current state stops a job.
enum SendStop: Error {
    /// The post there isn't the version last sent from Bureau, or has another address.
    case changedThere(Landed)
    /// The note is there already, sent from another device, or by this one before its copy was erased.
    case postedElsewhere(Landed)
    /// A post like it is there, and nothing says whether it's this note's.
    case looksPosted(Landed, title: String)
    /// Two kinds of request agree that the post isn't there.
    case gone
}

/// What a site is asked with, beyond the job itself.
struct SendContext: Sendable {
    /// A time before which the note can't have been published.
    var since: Date
    /// Posts on the site that are known to be other notes'.
    var others: Set<String> = []
}

/// What's there after a job was cancelled that may have got through.
struct Found: Sendable {
    var landed: Landed
    /// Whether the job did what it was to do.
    var isMine: Bool
}

/// Called just before a request that changes something, so the attempt is on disk first. If it throws, nothing is sent.
/// - Parameter found: the post it's about to update, when that isn't the one the job names.
typealias Attempting = @Sendable (_ found: Landed?) async throws -> Void

/// What a kind of site has to do. Each `send` must be safe to repeat: it looks for what an earlier try left before it
/// makes anything, so an answer that was lost never leads to a second post.
protocol PublishBackend: Sendable {
    func send(_ job: PublishJob, _ context: SendContext, attempting: Attempting) async throws -> Landed
    /// Looks for what a job left, and changes nothing. Nil when there's nothing.
    func look(for job: PublishJob, _ context: SendContext) async throws -> Found?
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

/// Each post carries an HTML comment in its footer with the note's publish id, which is random and says nothing about the
/// note, and the job that last wrote it. That's how a retry knows its own work. A site that drops the footer is found out
/// at once, and its posts are known by title and date instead.
struct GhostBackend: PublishBackend {
    let client: GhostClient

    struct Marker: Equatable {
        var mark: UUID
        var job: UUID

        var comment: String { "<!-- bureau:\(mark.uuidString.lowercased()):\(job.uuidString.lowercased()) -->" }
        private static var pattern: Regex<(Substring, Substring, Substring)> { /<!-- bureau:([0-9a-f-]{36}):([0-9a-f-]{36}) -->/ }

        init(_ job: PublishJob) { (mark, self.job) = (job.mark, job.id) }

        init?(in footer: String?) {
            guard let m = (footer ?? "").firstMatch(of: Self.pattern), let mark = UUID(uuidString: String(m.output.1)), let job = UUID(uuidString: String(m.output.2)) else { return nil }
            (self.mark, self.job) = (mark, job)
        }

        /// The footer with this marker in place of any before it, keeping whatever else I put there.
        func placed(in footer: String?) -> String {
            let rest = (footer ?? "").replacing(Self.pattern, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.isEmpty ? comment : rest + "\n" + comment
        }
    }

    private enum Match { case mine(GhostPost, job: UUID), marked(GhostPost), alike(GhostPost) }

    /// The note's post, among those made since it was. Always looked for, not only after a lost answer: another device may
    /// have published the note since this one last synced.
    private func find(_ job: PublishJob, _ context: SendContext) async throws -> Match? {
        let makes = job.attempts.filter { $0.kind == .make }, mine = Set(makes.map(\.job)).union([job.id])
        let title = job.content().title
        var unmarked: (GhostPost, UUID)?, alike: GhostPost?
        let marked = try await client.post(createdSince: context.since) { post in
            if let marker = Marker(in: post.codeinjectionFoot) {
                if marker.mark == job.mark || mine.contains(marker.job) { return true }
            } else if unmarked == nil, let made = makes.first(where: { Self.isFrom($0, post) }) {
                unmarked = (post, made.job)
                return false
            }
            // Not known to be any other note's: perhaps this one's, made by hand or from a device that hasn't synced.
            if alike == nil, !title.isEmpty, post.title == title, !context.others.contains(post.id) { alike = post }
            return false
        }
        if let marked, let marker = Marker(in: marked.codeinjectionFoot) {
            return mine.contains(marker.job) ? .mine(marked, job: marker.job) : .marked(marked)
        }
        if let unmarked { return .mine(unmarked.0, job: unmarked.1) }
        return alike.map { .alike($0) }
    }

    /// Without a marker: the same title, and the very second I gave it. Ghost dates a draft itself.
    private static func isFrom(_ attempt: PublishJob.Attempt, _ post: GhostPost) -> Bool {
        guard post.title == EntryBuilder.title(attempt.title, date: attempt.date) else { return false }
        if post.status != .draft { return post.publishedAt.map { abs($0.timeIntervalSince(attempt.date)) < 1 } ?? false }
        // Two minutes, for clocks that differ.
        return post.createdAt.map { abs($0.timeIntervalSince(attempt.at)) < 120 } ?? false
    }

    private func existing(_ id: String) async throws -> GhostPost {
        do { return try await client.post(id: id) } catch GhostError.notFound {
            // A site that's moved or broken answers this to everything.
            guard try await client.lists(id: id) else { throw SendStop.gone }
            throw GhostError.unexpectedResponse("")
        }
    }

    func send(_ job: PublishJob, _ context: SendContext, attempting: Attempting) async throws -> Landed {
        if let id = job.post { return try await update(try await existing(id), with: job, checking: !job.replaces, attempting) }
        switch try await find(job, context) {
        case .mine(let there, let by):
            if by == job.id { return landed(there) }
            // From a job that was cancelled after it may have been sent, and it had been.
            return try await update(try await client.post(id: there.id), with: job, checking: false, attempting)
        case .marked(let there): throw SendStop.postedElsewhere(landed(there))
        case .alike(let there): if !job.isNewAnyway { throw SendStop.looksPosted(landed(there), title: there.title) }
        case nil: break
        }
        try await attempting(nil)
        var post = outgoing(job, over: nil)
        if job.status != .draft { post.publishedAt = job.date }
        post.footer = Marker(job).comment
        return landed(try await client.createPost(post))
    }

    func look(for job: PublishJob, _ context: SendContext) async throws -> Found? {
        if let id = job.post {
            let there = try await existing(id)
            return Found(landed: landed(there), isMine: Marker(in: there.codeinjectionFoot)?.job == job.id)
        }
        guard case .mine(let there, let by) = try await find(job, context) else { return nil }
        return Found(landed: landed(there), isMine: by == job.id)
    }

    private func update(_ there: GhostPost, with job: PublishJob, checking: Bool, _ attempting: Attempting) async throws -> Landed {
        // This very job got through before, and the answer was lost.
        if Marker(in: there.codeinjectionFoot)?.job == job.id { return landed(there) }
        if checking, let version = job.version, version != there.updatedAt { throw SendStop.changedThere(landed(there)) }
        let footer = Marker(job).placed(in: there.codeinjectionFoot)
        try await attempting(there.id == job.post ? nil : landed(there))
        if job.action == .makeDraft {
            return landed(try await client.setStatus(id: there.id, updatedAt: there.updatedAt, .draft, footer: footer))
        }
        var post = outgoing(job, over: there)
        post.footer = footer
        do {
            return landed(try await client.updatePost(id: there.id, updatedAt: there.updatedAt, post))
        } catch let conflict as GhostError {
            guard case .conflict = conflict else { throw conflict }
            // Perhaps with this job's own earlier request, which only just got through.
            guard let now = try? await client.post(id: there.id), Marker(in: now.codeinjectionFoot)?.job == job.id else { throw conflict }
            return landed(now)
        }
    }

    /// - Parameter there: the post it replaces, which stays as public as it is unless the job says otherwise.
    private func outgoing(_ job: PublishJob, over there: GhostPost?) -> OutgoingPost {
        let (title, markdown) = job.content()
        let status: GhostPost.Status = switch job.status { case .draft: .draft; case nil: there?.status ?? .published; default: .published }
        var post = EntryBuilder.post(title: title, markdown: markdown, tags: job.tags ?? there?.tags?.map(\.name) ?? [], status: status, date: there == nil ? job.date : job.madeAt ?? job.date)
        // A post named after its date keeps that name, whatever this device's clock and language are.
        if title.isEmpty, let there, there.tags?.contains(where: { $0.name == EntryBuilder.untitledTag }) == true { post.title = there.title }
        post.slug = job.slug
        post.excerpt = job.excerpt
        return post
    }

    private func landed(_ post: GhostPost) -> Landed {
        let status: Publication.Status = switch post.status { case .draft: .draft; case .scheduled: .scheduled; case .published, .sent: .published }
        let marker = Marker(in: post.codeinjectionFoot)
        return Landed(post: post.id, url: post.url, version: post.updatedAt, status: status, slug: post.slug, mark: marker?.mark, isUnmarked: marker == nil,
                      madeAt: post.publishedAt, tags: post.tags?.map(\.name).filter { $0 != EntryBuilder.untitledTag })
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

    func send(_ job: PublishJob, _ context: SendContext, attempting: Attempting) async throws -> Landed {
        let (title, markdown) = job.content()
        if let url = job.post { return try await update(url, with: job, context, checking: !job.replaces, attempting) }
        // One that couldn't be found may only have another address: never beside it.
        if let moved = try await moved(job, context) { throw SendStop.changedThere(landed(moved, url: moved.url)) }
        let recent = try await client.posts(limit: 100, offset: 0)
        // Updating it finds nothing to do when it already says this.
        if let mine = recent.first(where: { isFrom(job.attempts, $0) }) { return try await update(mine.url, with: job, context, checking: false, attempting) }
        if let there = recent.first(where: { same($0, title: title, content: markdown, since: context.since) }), !context.others.contains(there.url) {
            // Another device's, or the one I made by hand. It's mine to leave as it is, but not to change without asking.
            guard isDone(there, job) else { throw SendStop.postedElsewhere(landed(there, url: there.url)) }
            return landed(there, url: there.url)
        }
        try await attempting(nil)
        let url = try await client.create(title: title, content: markdown, categories: EntryBuilder.normalizedTags(job.tags ?? []),
                                          status: job.status == .draft ? .draft : .published, published: job.date)
        return await read(url, job)
    }

    func look(for job: PublishJob, _ context: SendContext) async throws -> Found? {
        if let url = job.post {
            let there: MicropubPost
            do { there = try await client.post(url: url) } catch GhostError.notFound {
                guard let moved = try await moved(job, context) else { throw SendStop.gone }
                there = moved
            }
            return Found(landed: landed(there, url: there.url.isEmpty ? url : there.url), isMine: isDone(there, job))
        }
        let recent = try await client.posts(limit: 100, offset: 0)
        guard let there = recent.first(where: { isFrom(job.attempts, $0) }) else { return nil }
        return Found(landed: landed(there, url: there.url), isMine: isFrom(job.attempts.filter { $0.job == job.id }, there))
    }

    /// The post Bureau made, when its address no longer finds it: an edit on the site can give it another. Known by its
    /// date, to the second, or by being word for word the version last sent. The list answering at all is also what shows
    /// that a "not found" was about the post.
    private func moved(_ job: PublishJob, _ context: SendContext) async throws -> MicropubPost? {
        guard job.version != nil || job.madeAt != nil else { return nil }
        var offset = 0, seen: Set<String> = []
        while true {
            let all = try await client.posts(limit: 100, offset: offset)
            // Over, or a page again.
            guard all.contains(where: { seen.insert($0.url).inserted }) else { return nil }
            let page = all.filter { !context.others.contains($0.url) }
            if let same = page.first(where: { $0.version == job.version }) { return same }
            if let madeAt = job.madeAt {
                if let dated = page.first(where: { $0.published.map { abs($0.timeIntervalSince(madeAt)) < 1 } ?? false }) { return dated }
            }
            offset += all.count
            // They come newest first.
            let isPast = all.last?.published.map { $0 < (job.madeAt ?? .distantPast).addingTimeInterval(-86400) } ?? false
            if isPast { return nil }
        }
    }

    private func update(_ url: String, with job: PublishJob, _ context: SendContext, checking: Bool, _ attempting: Attempting) async throws -> Landed {
        // Nothing on their side refuses an edit to an older version, so it's compared first.
        var url = url, there: MicropubPost
        do { there = try await client.post(url: url) } catch GhostError.notFound {
            guard let moved = try await moved(job, context) else { throw SendStop.gone }
            (there, url) = (moved, moved.url)
            // Only its address is new, or this job got through before, or else it's for me to say.
            guard moved.version == job.version || isDone(moved, job) else { throw SendStop.changedThere(landed(moved, url: url)) }
        }
        let (title, markdown) = job.content(), found = url == job.post ? nil : landed(there, url: url)
        if job.action == .makeDraft {
            if there.status == .draft { return landed(there, url: url) }
            if checking, let version = job.version, version != there.version { throw SendStop.changedThere(landed(there, url: url)) }
            try await attempting(found)
            return await read(try await client.setStatus(url: url, .draft), job, was: there.status)
        }
        let tags = job.tags.map(EntryBuilder.normalizedTags) ?? there.categories
        if isDone(there, job) { return landed(there, url: url) }
        if checking, let version = job.version, version != there.version { throw SendStop.changedThere(landed(there, url: url)) }
        try await attempting(found)
        let status: GhostPost.Status? = switch job.status { case .draft: .draft; case .published: .published; default: nil }
        return await read(try await client.update(url: url, title: title, content: markdown, categories: tags, status: status), job, was: there.status)
    }

    /// Whether the post is already all that the job would make it.
    private func isDone(_ post: MicropubPost, _ job: PublishJob) -> Bool {
        if job.action == .makeDraft { return post.status == .draft }
        let (title, markdown) = job.content()
        return Self.plain(post.content) == Self.plain(markdown) && Self.plain(post.title) == Self.plain(title)
            && (job.status == nil || (post.status == .draft) == (job.status == .draft)) && job.tags.map { Set(post.categories) == Set(EntryBuilder.normalizedTags($0)) } != false
    }

    /// The post is there whatever happens now, so failing to read it back isn't a failure to send it. Without its version,
    /// a change made there before the next update isn't noticed.
    private func read(_ url: String, _ job: PublishJob, was: GhostPost.Status = .published) async -> Landed {
        let status: Publication.Status = job.action == .makeDraft ? .draft : job.status ?? (was == .draft ? .draft : .published)
        guard let post = try? await client.post(url: url) else { return Landed(post: url, url: URL(string: url), version: nil, status: status, slug: nil) }
        return landed(post, url: url)
    }

    private func landed(_ post: MicropubPost, url: String) -> Landed {
        Landed(post: url, url: URL(string: url), version: post.version, status: post.status == .draft ? .draft : .published, slug: nil, madeAt: post.published, tags: post.categories)
    }

    /// Pictures count by their descriptions, since each device puts its own copies on the site.
    private func same(_ post: MicropubPost, title: String, content: String, since: Date) -> Bool {
        (Self.plain(post.content) == Self.plain(content) || Self.words(post.content).map { $0 == Self.words(content) } == true) && Self.plain(post.title) == Self.plain(title) && (post.published ?? .distantPast) >= since
    }

    private func isFrom(_ attempts: [PublishJob.Attempt], _ post: MicropubPost) -> Bool {
        attempts.contains { a in
            guard a.kind == .make else { return false }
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
