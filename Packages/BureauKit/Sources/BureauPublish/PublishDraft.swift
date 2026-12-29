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
    private var html = PublishChecks.HTML("")
    /// What Micro.blog could make of the whole text, or of the first paragraph when only that goes.
    private var raw = (whole: PublishText.Raw(""), start: PublishText.Raw(""))
    private var digest = ""
    /// What the text links to in Bureau.
    private var linked: [UUID] = []
    /// The note's images, copied as soon as the sheet opens, so a picture that can't be had is known before anything is sent.
    private enum Picture { case loading, ready(WebImage), failed(String) }
    private var pictures: [UUID: Picture] = [:]
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// `PublishSite.id`s.
    public private(set) var chosen: Set<String> = []
    /// Who I've said can see each post, by site. One I haven't touched stays as it is there, and a new one is public.
    private var statuses: [String: Publication.Status] = [:]
    /// Separated by commas. Left alone, each post that's there keeps its own.
    public var tags: String
    private let startingTags: String
    /// The posts there have different tags, so `tags` starts empty.
    public let tagsDiffer: Bool
    /// The digest of the text I've allowed scripts in.
    private var allowed: String?
    /// What I've typed, or nil while each post keeps its own.
    private var typedSlug: String?
    private var typedExcerpt: String?
    /// The sites whose excerpt I've taken out. It says nothing about a post chosen later.
    private var emptied: Set<String> = []
    /// The end of the address on Ghost. Left alone, each post keeps its own, and a new one gets it from the title.
    public var slug: String {
        get { typedSlug ?? shared(\.slug) }
        set { typedSlug = newValue == shared(\.slug) ? nil : newValue }
    }
    public var excerpt: String {
        get { typedExcerpt ?? (excerpts.count == 1 ? excerpts.first! : "") }
        set {
            guard newValue != excerpt else { return }
            let sites = ghosts.map(\.id), there = shared(\.excerpt)
            typedExcerpt = newValue.isEmpty || newValue == there ? nil : newValue
            if newValue.isEmpty, !excerptsDiffer { emptied.formUnion(sites) } else if !newValue.isEmpty, newValue == there { emptied.subtract(sites) }
        }
    }
    /// The Ghost posts it goes to have different ones, so the field starts empty.
    public var slugsDiffer: Bool { theirs(\.slug).count > 1 }
    public var excerptsDiffer: Bool { excerpts.count > 1 }
    /// What an empty field means for the posts it's about.
    public var slugPrompt: String { slugsDiffer ? "Each post keeps its own" : shared(\.slug).isEmpty ? "Made from the title" : "Stays as it is" }
    public var excerptPrompt: String {
        guard excerptsDiffer else { return "The first words" }
        let none = ghosts.filter { emptied.contains($0.id) && $0.existing?.excerpt?.isEmpty == false }.map(\.site.name)
        return none.isEmpty ? "Each post keeps its own" : "None on \(none.formatted(.list(type: .and))). The rest keep their own"
    }
    private var ghosts: [Destination] { ready.filter { $0.site.kind == .ghost } }
    /// As they'd be with nothing typed.
    private var excerpts: Set<String> { Set(ghosts.map { emptied.contains($0.id) ? "" : $0.existing?.excerpt ?? "" }) }
    private func theirs(_ field: (Publication) -> String?) -> Set<String> { Set(ghosts.map { $0.existing.flatMap(field) ?? "" }) }
    private func shared(_ field: (Publication) -> String?) -> String { let all = theirs(field); return all.count == 1 ? all.first! : "" }
    /// Micro.blog gets a link to the Ghost post and the first paragraph, rather than the whole note again.
    public var sendsLink = true
    public private(set) var error: String?

    @ObservationIgnored private let publishing: Publishing
    @ObservationIgnored private let library: Library
    private static let lastUsedKey = "publishLastUsed", allowedKey = "publishAllowedHTML"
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
        // An area with a blog of its own starts with that, and never with another, even where that one hasn't been added.
        let own = library.snapshot.area(library.snapshot.areaID(of: n))?.blog
        let start = isOnItsWay ? [] : !posts.isEmpty ? Set((behind.isEmpty ? posts : behind).map(\.site)) : own.map { [$0] } ?? (used.isDisjoint(with: free) ? Set(free.prefix(1)) : used)
        let chosen = start.intersection(free)
        self.chosen = chosen
        let there = Set(posts.map(\.tags))
        tagsDiffer = there.count > 1
        // The note's own tags are for me, so they're offered rather than sent.
        startingTags = tagsDiffer ? "" : (there.first ?? []).joined(separator: ", ")
        tags = startingTags
        allowed = (defaults.dictionary(forKey: Self.allowedKey) as? [String: String])?[note.uuidString]
        if let blog = posts.first(where: { publishing.site($0.site)?.kind == .microblog }) { sendsLink = blog.link != nil }
        check()
    }

    private func check() {
        // Links to other things in Bureau stay behind, or go to their posts, so what's checked is the rest.
        let images = publishing.images, body = RecordLink.outside(body)
        textChecks = PublishChecks.run(title: title, body: body) { images?.kind(of: $0) ?? .missing }
        html = PublishChecks.HTML(body, title: title)
        raw = (PublishText.Raw(PublishText.withoutOwnImages(title + "\n\n" + body)), PublishText.Raw(PublishText.withoutOwnImages(PublishText.firstParagraph(body))))
        digest = Publication.digest(title: title, body: self.body)
        linked = RecordLink.ids(in: self.body)
        loadPictures()
    }

    /// Where another note is on a site, for a link to it in a post there.
    private func address(of id: UUID, on site: String) -> URL? {
        library.snapshot.note(id).flatMap { publishing.publication(of: $0, on: site) }.flatMap { $0.status == .published ? $0.url : nil }.flatMap { ["https", "http"].contains($0.scheme?.lowercased()) ? $0 : nil }
    }

    private var linkCheck: [PublishCheck] {
        guard !linked.isEmpty else { return [] }
        let sites = ready.map(\.id), left = linked.filter { id in sites.isEmpty || sites.contains { address(of: id, on: $0) == nil } }
        let one = linked.count == 1
        guard let first = left.first else { return [PublishCheck(id: "notes", title: one ? "The link to your other note goes to its post" : "Links to your other notes go to their posts", result: .passed)] }
        let name = library.snapshot.title(of: first).map { "“\($0)”" } ?? "something that’s gone"
        return [PublishCheck(id: "notes", title: left.count == 1 ? "A link into Bureau goes out as words" : "\(left.count) links into Bureau go out as words",
                             detail: "Nobody else can open \(name)\(left.count == 1 ? "" : " and the rest"), so only the words of the link are published.", result: .warning)]
    }

    /// Gets the pictures that some site here hasn't got yet, one at a time.
    public func loadPictures() {
        loading?.cancel()
        guard let images = publishing.images else { return }
        let sites = publishing.sites.map { publishing.uploads(of: note, to: $0.id) }
        let wanted = PublishText.attachments(in: body).filter { id in images.kind(of: id) == .image && (sites.isEmpty || sites.contains { $0[id] == nil }) }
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
    private func neededPictures(_ jobs: [PublishJob]) -> [UUID] {
        var out: [UUID] = []
        for job in jobs {
            let there = publishing.uploads(of: note, to: job.site)
            out += job.images.filter { there[$0] == nil && !out.contains($0) }
        }
        return out
    }

    public var checks: [PublishCheck] {
        let jobs = makeJobs(date: .now)
        let states: [PublishChecks.ImageState] = neededPictures(jobs).compactMap {
            switch pictures[$0] {
            case .loading: .loading
            case .ready: .ready
            case .failed(let why): .failed(why)
            // Not an image, or gone: the text's own checks say so.
            case nil: publishing.images?.kind(of: $0) == .image ? .loading : nil
            }
        }
        let note = current, blog = blog(jobs)
        let typed = jobs.contains { $0.fields.contains { PublishText.hasAddress($0) || RecordLink.hasSetupLink($0) } }
        let leads = blog?.leadsToBureau == true && !textChecks.contains { $0.result == .blocked }
        return PublishChecks.review(unreviewed: note?.unreviewed ?? 0, conflicts: note?.conflicts ?? 0)
            + html.checks(isAllowed: allowsActiveHTML, agent: agent, raw: blog, isRawAllowed: allowsRaw) + textChecks + linkCheck + (leads ? [PublishChecks.rawBureau] : []) + (typed ? [PublishChecks.fields] : []) + PublishChecks.images(states)
    }

    /// The agent whose changes are in the text, if one's are still to review or it wrote last.
    private var agent: String? {
        guard let current else { return nil }
        return current.updatedBy.agentName ?? (current.unreviewed > 0 ? "An agent" : nil)
    }

    /// What Micro.blog would get, if it goes there.
    private func blog(_ jobs: [PublishJob]) -> PublishText.Raw? { jobs.first(where: \.isSentAsMarkdown).map(raw(for:)) }
    private func raw(for job: PublishJob) -> PublishText.Raw { job.form == .whole ? raw.whole : raw.start }

    private static let rawMark = "+markdown"
    private var allowsActiveHTML: Bool { allowed == digest || allowsRaw }
    /// Also what only Micro.blog might run.
    private var allowsRaw: Bool { allowed == digest + Self.rawMark }

    /// Lets the scripts in this text out. A change to it, whoever makes it, asks again.
    public func allowActiveHTML() {
        // Only what was shown: first what's in the note anywhere, then what Micro.blog may make of the rest.
        let raw = blog(makeJobs(date: .now))?.active, isBoth = raw != nil && (html.active == nil || html.active == raw || allowsActiveHTML)
        allowed = isBoth ? digest + Self.rawMark : digest
        var all = defaults.dictionary(forKey: Self.allowedKey) as? [String: String] ?? [:]
        all[note.uuidString] = allowed
        defaults.set(all, forKey: Self.allowedKey)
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
        // A field emptied for one post looks the same as one left alone. An address can't be taken away, so it's that.
        if typedSlug == "", slugsDiffer { typedSlug = nil }
        // It may be one added since.
        loadPictures()
    }

    /// What Publish Now sends to, in the order shown.
    public var ready: [Destination] { destinations.filter { chosen.contains($0.id) && $0.job == nil } }

    public var hasGhost: Bool { ready.contains { $0.site.kind == .ghost } }

    // MARK: Who can see it

    /// What the post will be: as I've said, or else as it is there, or public when it's new.
    public func status(_ d: Destination) -> Publication.Status { statuses[d.id] ?? d.existing?.status ?? .published }

    public func setStatus(_ status: Publication.Status, for d: Destination) { statuses[d.id] = status == d.existing?.status ? nil : status }

    // MARK: Tags

    private static func list(_ tags: String) -> [String] { tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    /// The note's own tags that aren't among these.
    public var suggestedTags: [String] {
        let have = Set(Self.list(tags).map { $0.lowercased() })
        return (current?.tags ?? []).filter { !have.contains($0.lowercased()) }
    }

    public func addTag(_ tag: String) { tags = (Self.list(tags) + [tag]).joined(separator: ", ") }

    // MARK: A link or the whole post

    /// Whether there's a public Ghost post, or will be, for a Micro.blog post to link to.
    public var canSendLink: Bool { ready.contains { $0.site.kind == .microblog } && (sendsToPublicGhost || linkTarget != nil) }

    private var sendsToPublicGhost: Bool { ready.contains { $0.site.kind == .ghost && status($0) == .published } }

    /// A Ghost post that's public and stays so.
    private var linkTarget: URL? {
        destinations.first { d in d.site.kind == .ghost && d.existing?.status == .published && d.existing?.url != nil && !(chosen.contains(d.id) && status(d) != .published) }?.existing?.url
    }

    public var canPublish: Bool { current != nil && !ready.isEmpty && !checks.contains { $0.result == .blocked || $0.result == .working } }

    /// What a site will get, or has, in a few words. For a post that's there, always what changes about who can see it.
    public func summary(_ d: Destination) -> String {
        if let job = d.job { return job.message ?? job.words(isSending: publishing.sending == job.id) }
        guard chosen.contains(d.id) else {
            guard let e = d.existing else { return "Not published there" }
            let what = switch e.status { case .draft: "Draft from "; case .scheduled: "Scheduled, sent "; case .published, .gone: "Published " }
            return what + e.at.formatted(date: .abbreviated, time: .omitted) + (e.isUnmarked ? ". This site drops Bureau’s marker, so Bureau knows the post by its title and date." : "")
        }
        let isLink = d.site.kind == .microblog && canSendLink && sendsLink
        guard let there = d.existing else {
            let what = status(d) == .draft ? "New draft" : "New public post"
            return isLink ? "\(what): link and first paragraph" : d.site.kind == .microblog ? "\(what): the whole note" : what
        }
        let after = status(d)
        let what = switch (there.status, after) {
        case (.draft, .published): "Makes the draft public"
        case (.scheduled, .published): "Publishes the scheduled post now"
        case (_, .draft) where there.status != .draft: "Takes the \(there.status == .scheduled ? "scheduled" : "public") post back to a draft"
        case (.draft, _): "Updates the draft, which stays a draft"
        case (.scheduled, _): "Updates the scheduled post"
        default: "Updates the public post"
        }
        guard d.site.kind == .microblog else { return what }
        switch (there.link != nil, isLink) {
        case (true, true): return "\(what): link and first paragraph"
        case (false, false): return what
        case (false, true): return "\(what), with only a link and the first paragraph"
        case (true, false): return "\(what), with the whole note in place of the link"
        }
    }

    public var actionTitle: String {
        let ready = ready, updates = ready.filter { $0.existing != nil }
        if !ready.isEmpty, updates.isEmpty, ready.allSatisfy({ status($0) == .draft }) { return ready.count == 1 ? "Send as Draft" : "Send as Drafts" }
        guard !updates.isEmpty, updates.count == ready.count else { return "Publish Now" }
        // A draft becoming public is published, not updated.
        if updates.contains(where: { $0.existing?.status != .published && status($0) == .published }) { return "Publish Now" }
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
        let typed = Self.list(tags), keepsTags = tags == startingTags
        let slug = typedSlug?.trimmingCharacters(in: .whitespaces), words = typedExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only spaces, it's as good as empty, which says nothing when they differ.
        let excerpt = words?.isEmpty == true && excerptsDiffer ? nil : words
        // Ghost's first, for the others to link to.
        var jobs: [PublishJob] = []
        for d in ready.sorted(by: { $0.site.kind == .ghost && $1.site.kind != .ghost }) {
            // Nil for a post I haven't changed that about: it stays as it is there, even if that's news here.
            let sent = RecordLink.publishable(body) { address(of: $0, on: d.id) }, name = RecordLink.withoutAddresses(title)
            var job = PublishJob(note: note, site: d.site, title: name, body: sent, status: d.existing == nil ? status(d) : statuses[d.id],
                                 tags: keepsTags && d.existing != nil ? nil : typed, date: date)
            (job.post, job.version) = (d.existing?.post, d.existing?.version)
            if sent != body || name != title { job.digest = digest }
            if d.site.kind == .ghost {
                // Left alone unless changed here: Ghost makes its own from the title and the first words.
                if let slug, !slug.isEmpty, slug != d.existing?.slug { job.slug = slug }
                if let excerpt = excerpt ?? (emptied.contains(d.id) ? "" : nil), excerpt != d.existing?.excerpt ?? "" { job.excerpt = excerpt }
            } else if canSendLink, sendsLink {
                if sendsToPublicGhost, let ghost = jobs.first(where: { job in ready.contains { $0.id == job.site && $0.site.kind == .ghost && status($0) == .published } }) { job.form = .linkAfter(ghost.id) }
                else if let linkTarget { job.form = .link(linkTarget) }
            }
            job.allowsActiveHTML = job.isSentAsMarkdown && raw(for: job).active != nil ? allowsRaw : allowsActiveHTML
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
