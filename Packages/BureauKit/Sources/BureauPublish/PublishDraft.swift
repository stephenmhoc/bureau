import BureauKit
import Foundation
import Observation

/// What the publish sheet shows and changes before Publish Now. The text is copied when the sheet opens, so what the
/// checks read is what's sent; if the note changes meanwhile, the sheet says so and offers the new text.
@MainActor
@Observable
public final class PublishDraft: Identifiable {
    /// One line under "To".
    public struct Destination: Identifiable {
        public var site: PublishSite
        /// The note's post there, if there is one.
        public var existing: Publication?
        /// What's on its way there already.
        public var job: PublishJob?
        public var id: String { site.id }
    }

    public let note: UUID
    public private(set) var title: String
    public private(set) var body: String
    private var textChecks: [PublishCheck] = []
    /// The note's images, copied as soon as the sheet opens, so a picture that can't be had is known before anything is sent.
    private enum Picture { case loading, ready(WebImage), failed(String) }
    private var pictures: [UUID: Picture] = [:]
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// `PublishSite.id`s.
    public private(set) var chosen: Set<String> = []
    public var isDraft = false
    /// Separated by commas.
    public var tags: String
    public var slug: String
    public var excerpt: String
    /// Micro.blog gets a link to the Ghost post and the first paragraph, rather than the whole note again.
    public var sendsLink = true
    public private(set) var error: String?

    @ObservationIgnored private let publishing: Publishing
    @ObservationIgnored private let library: Library
    private static let lastUsedKey = "publishLastUsed"
    @ObservationIgnored private let defaults: UserDefaults

    /// Nil when the note is gone.
    public init?(_ note: UUID, publishing: Publishing, library: Library, defaults: UserDefaults = .standard) {
        // What was typed in the last half second is part of it.
        library.saveNotes()
        guard let n = library.snapshot.note(note) else { return nil }
        self.note = note
        (self.publishing, self.library, self.defaults) = (publishing, library, defaults)
        (title, body) = (n.title, n.body)
        let posts = publishing.publications(of: n).filter { publishing.site($0.site) != nil }
        let behind = posts.filter { $0.isBehind(n) }, used = Set(defaults.stringArray(forKey: Self.lastUsedKey) ?? [])
        let free = publishing.sites.filter { publishing.job(for: note, on: $0.id) == nil }.map(\.id)
        let isOnItsWay = !publishing.jobs(for: note).isEmpty
        // Opened again to see how it's going, it suggests nothing new.
        let start = isOnItsWay ? [] : !posts.isEmpty ? Set((behind.isEmpty ? posts : behind).map(\.site)) : used.isDisjoint(with: free) ? Set(free.prefix(1)) : used
        let chosen = start.intersection(free)
        let first = posts.first { chosen.contains($0.site) }, ghost = posts.first { publishing.site($0.site)?.kind == .ghost }
        self.chosen = chosen
        tags = (first?.tags ?? n.tags).joined(separator: ", ")
        slug = ghost?.slug ?? ""
        excerpt = ghost?.excerpt ?? ""
        isDraft = first?.status == .draft
        if let blog = posts.first(where: { publishing.site($0.site)?.kind == .microblog }) { sendsLink = blog.link != nil }
        check()
    }

    private func check() {
        let images = publishing.images
        textChecks = PublishChecks.run(title: title, body: body) { images?.kind(of: $0) ?? .missing }
        loadPictures()
    }

    /// Gets the pictures that some site here hasn't got yet, one at a time.
    public func loadPictures() {
        loading?.cancel()
        guard let images = publishing.images else { return }
        let sites = publishing.sites.map { publishing.uploads(of: note, to: $0.id) }
        let wanted = PublishText.attachments(in: body).filter { id in images.kind(of: id) == .image && sites.contains { $0[id] == nil } }
        pictures = pictures.filter { if case .ready = $0.value { wanted.contains($0.key) } else { false } }
        let missing = wanted.filter { pictures[$0] == nil }
        for id in missing { pictures[id] = .loading }
        loading = Task { [weak self] in
            for id in missing {
                let got: Picture
                do { got = .ready(try await images.webImage(for: id)) } catch { got = .failed(Self.words(for: error)) }
                guard !Task.isCancelled, let self else { return }
                self.pictures[id] = got
            }
        }
    }

    private static func words(for error: any Error) -> String {
        switch error {
        case AttachmentStore.Failure.offline: "It isn’t on this device yet. Try again when you’re online."
        case AttachmentStore.Failure.notUploadedYet: "The device that added it hasn’t sent it yet. Open Bureau there, then try again."
        case let e as AttachmentStore.Failure: e.description.replacingOccurrences(of: "'", with: "’")
        default: "It couldn’t be read."
        }
    }

    /// The pictures the chosen sites still need.
    private var neededPictures: [UUID] {
        var out: [UUID] = []
        for job in makeJobs(date: .now) {
            let there = publishing.uploads(of: note, to: job.site)
            out += job.images.filter { there[$0] == nil && !out.contains($0) }
        }
        return out
    }

    public var checks: [PublishCheck] {
        let states: [PublishChecks.ImageState] = neededPictures.compactMap {
            switch pictures[$0] {
            case .loading: .loading
            case .ready: .ready
            case .failed(let why): .failed(why)
            // Not an image, or gone: the text's own checks say so.
            case nil: nil
            }
        }
        return PublishChecks.review(unreviewed: current?.unreviewed ?? 0, conflicts: current?.conflicts ?? 0) + textChecks + PublishChecks.images(states)
    }

    /// The note as it is now.
    public var current: Note? { library.snapshot.note(note) }

    /// The note changed after the sheet opened.
    public var isOutdated: Bool { current.map { $0.title != title || $0.body != body } ?? false }

    public func useNewText() {
        guard let current else { return }
        (title, body) = (current.title, current.body)
        check()
    }

    public var destinations: [Destination] {
        publishing.sites.map { site in
            Destination(site: site, existing: current.flatMap { publishing.publication(of: $0, on: site.id) }, job: publishing.job(for: note, on: site.id))
        }
    }

    public func toggle(_ site: String) {
        guard publishing.job(for: note, on: site) == nil else { return }
        if chosen.remove(site) == nil { chosen.insert(site) }
    }

    private var ready: [Destination] { destinations.filter { chosen.contains($0.id) && $0.job == nil } }

    public var hasGhost: Bool { ready.contains { $0.site.kind == .ghost } }

    /// Whether there's a public Ghost post, or will be, for a Micro.blog post to link to.
    public var canSendLink: Bool {
        guard !isDraft, ready.contains(where: { $0.site.kind == .microblog }) else { return false }
        return hasGhost || linkTarget != nil
    }

    private var linkTarget: URL? { destinations.first { $0.site.kind == .ghost && $0.existing?.status == .published && $0.existing?.url != nil }?.existing?.url }

    public var canPublish: Bool { !ready.isEmpty && !checks.contains { $0.result == .blocked || $0.result == .working } }

    /// What a site will get, or has, in a few words.
    public func summary(_ d: Destination) -> String {
        if let job = d.job { return job.message ?? (publishing.sending == job.id ? "Sending…" : "Waiting to be sent") }
        guard chosen.contains(d.id) else {
            guard let e = d.existing else { return d.site.kind == .ghost ? "Public post" : "Whole post" }
            return (e.status == .draft ? "Draft from " : "Published ") + e.at.formatted(date: .abbreviated, time: .omitted)
        }
        let what = d.site.kind == .microblog && canSendLink && sendsLink ? "Link and first paragraph" : isDraft ? "Draft" : d.site.kind == .ghost ? "Public post" : "Whole post"
        guard let there = d.existing?.status, what != "Link and first paragraph" else { return what }
        switch (there == .draft, isDraft) {
        case (true, true): return "Updates the draft there"
        case (true, false): return "Makes the draft public"
        case (false, true): return "Updates the post and makes it a draft"
        case (false, false): return "Updates the post there"
        }
    }

    public var actionTitle: String {
        let ready = ready, updates = ready.filter { $0.existing != nil }
        if isDraft, updates.isEmpty { return "Send as Draft" }
        guard !updates.isEmpty, updates.count == ready.count else { return "Publish Now" }
        // A draft becoming public is published, not updated.
        if !isDraft, updates.contains(where: { $0.existing?.status == .draft }) { return "Publish Now" }
        return ready.count == 1 ? "Update Post" : "Update Posts"
    }

    /// Takes a public post back to a draft, as it is there.
    public func revertToDraft(_ post: Publication) {
        guard let current else { return }
        do { try publishing.makeDraft(post, of: current); error = nil } catch { self.error = error.localizedDescription }
    }

    /// Puts the posts in the outbox. Returns whether it did; `error` says why not.
    public func publish() -> Bool {
        guard canPublish else { return false }
        let jobs = makeJobs(date: Date())
        do {
            try publishing.publish(jobs, images: pictures.compactMapValues { if case .ready(let image) = $0 { image } else { nil } })
            defaults.set(jobs.map(\.site), forKey: Self.lastUsedKey)
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func makeJobs(date: Date) -> [PublishJob] {
        let tags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let slug = slug.trimmingCharacters(in: .whitespaces), excerpt = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ghost's first, for the others to link to.
        var jobs: [PublishJob] = []
        for d in ready.sorted(by: { $0.site.kind == .ghost && $1.site.kind != .ghost }) {
            var job = PublishJob(note: note, site: d.site, title: title, body: body, isDraft: isDraft, tags: tags, date: date)
            (job.post, job.version) = (d.existing?.post, d.existing?.version)
            if d.site.kind == .ghost {
                // Left alone unless changed here: Ghost makes its own from the title and the first words.
                if !slug.isEmpty, slug != d.existing?.slug { job.slug = slug }
                if excerpt != d.existing?.excerpt ?? "" { job.excerpt = excerpt }
            } else if canSendLink, sendsLink {
                if let ghost = jobs.first(where: { $0.site.hasPrefix(SiteKind.ghost.rawValue) }) { job.form = .linkAfter(ghost.id) }
                else if let linkTarget { job.form = .link(linkTarget) }
            }
            jobs.append(job)
        }
        return jobs
    }
}

public extension Publishing {
    /// The key point about a note's posts, for the line under its title: a problem first, then what's on its way, then
    /// where it is.
    enum NoteStatus: Equatable {
        case problem(PublishJob)
        case waiting(PublishJob)
        case published([Publication], isBehind: Bool)
    }

    func status(of note: Note) -> NoteStatus? {
        let jobs = jobs(for: note.id)
        if let stopped = jobs.first(where: { !$0.isWaiting }) { return .problem(stopped) }
        if let job = jobs.first { return .waiting(job) }
        let posts = publications(of: note)
        // Only a site that's set up here can be updated from here.
        return posts.isEmpty ? nil : .published(posts, isBehind: posts.contains { $0.isBehind(note) && site($0.site) != nil })
    }
}
