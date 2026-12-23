import BureauCore
import BureauKit
import Foundation
import GhostKit
import Network
import Observation
#if os(iOS)
import UIKit
#endif

/// Publishing on this device: the sites it can post to, and the outbox that sends what I've published.
///
/// Tapping Publish copies the note into a `PublishJob` on disk, and only the job is ever sent. Jobs go out in order, at
/// once if they can, and wait and try again if they can't, through relaunches. Before a request that makes a post, the
/// attempt is written down; after an answer that never came, the next try looks for that post on the site first.
@MainActor
@Observable
public final class Publishing {
    public private(set) var sites: [PublishSite] = []
    /// What's waiting, being sent, or stopped with a problem, oldest first.
    public private(set) var jobs: [PublishJob] = []
    /// The job being sent now.
    public private(set) var sending: UUID?
    /// Why the Keychain or the outbox can't be read, if one can't.
    public var failure: String? { outboxFailure ?? sitesFailure ?? unreadable }
    /// Said about blogs that are kept but can't be read, which stop nothing.
    private var unreadable: String?
    /// Whether this device keeps any blog's key, one that can't be read included.
    public var keepsBlogs: Bool { !sites.isEmpty || sitesFailure != nil || unreadable != nil }
    private var sitesFailure: String?
    private var outboxFailure: String?

    /// Supplies a note's images. Without it, notes with images can't be published.
    @ObservationIgnored public var images: (any PublishImages)?

    private var receipts: [UUID: [Publication]] = [:]
    @ObservationIgnored private var library: Library?
    @ObservationIgnored private var store: OutboxStore?
    @ObservationIgnored private var storeURL: URL?
    @ObservationIgnored private let keeper: any SiteKeeping
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    /// How often each receipt has been put back this launch, so a server that refuses it isn't asked forever.
    @ObservationIgnored private var putBack: [String: Int] = [:]

    /// - Parameters:
    ///   - session: for tests, which must never reach a real site.
    ///   - watchesNetwork: sends what's waiting when the network comes back.
    public init(keeper: any SiteKeeping = SiteKeychain(), session: URLSession = GhostClient.privateSession, watchesNetwork: Bool = true,
                now: @escaping () -> Date = Date.init) {
        self.keeper = keeper
        self.session = session
        self.now = now
        loadSites()
        guard watchesNetwork else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.networkReturned() }
        }
        monitor.start(queue: .main)
        self.monitor = monitor
    }

    // MARK: The library

    /// Opens the outbox that goes with a library. - Parameter url: in memory when nil.
    public func attach(_ library: Library, outbox url: URL?) {
        close()
        // On an iPhone launched before its first unlock, the Keychain couldn't be read then.
        if sitesFailure != nil { loadSites() }
        self.library = library
        outboxFailure = nil
        storeURL = url
        do {
            let store = try OutboxStore(url: url)
            (jobs, receipts) = (try store.jobs(), try store.receipts())
            self.store = store
        } catch {
            outboxFailure = "Bureau couldn’t open its Outbox."
        }
        reconcile()
        flush()
    }

    /// Stops with the library. What's waiting goes with the rest of the copy when it's erased.
    public func detach(erase: Bool) {
        close()
        if erase, let storeURL { OutboxStore.erase(storeURL) }
        storeURL = nil
    }

    /// Erases the outbox of a copy, whether or not it was ever opened: what's waiting there holds the text of notes.
    public func erase(_ url: URL) {
        if storeURL == url { detach(erase: true) } else { OutboxStore.erase(url) }
    }

    private func close() {
        timer?.cancel()
        running?.cancel()
        store?.close()
        (library, store, jobs, receipts, putBack, running, sending) = (nil, nil, [], [:], [:], nil, nil)
    }

    // MARK: Sites

    private func loadSites() {
        do {
            let list = try keeper.load()
            sites = list.sites
            let n = list.unreadable
            unreadable = n == 0 ? nil : "\(n == 1 ? "One blog" : "\(n) blogs") in \(Self.keychain) can’t be read by this version of Bureau. The others still work."
            sitesFailure = nil
        } catch SiteList.Failure.damaged {
            (sites, unreadable) = ([], nil)
            sitesFailure = "What Bureau kept about its blogs in \(Self.keychain) is damaged. Remove all blogs to start again."
        } catch { sitesFailure = "Bureau couldn’t read its blogs from \(Self.keychain)." }
    }

    #if os(macOS)
    private static let keychain = "this Mac’s Keychain"
    #else
    private static let keychain = "the Keychain"
    #endif

    public func site(_ id: String) -> PublishSite? { sites.first { $0.id == id } }

    /// Adds a site, or replaces the name and key of one that's here.
    public func add(_ site: PublishSite) throws {
        // Read again, so a list that couldn't be read is never written over.
        var all = try keeper.load().sites
        if let i = all.firstIndex(where: { $0.id == site.id }) { all[i] = site } else { all.append(site) }
        try keeper.save(all)
        (sites, sitesFailure) = (all, nil)
        // A new key may be all they were waiting for.
        for job in jobs where job.site == site.id && [.key, .noSite].contains(job.problem) { retry(job.id) }
    }

    /// Forgets a site and its key. Its posts stay where they are.
    public func remove(_ site: PublishSite) throws {
        let all = try keeper.load().sites.filter { $0.id != site.id }
        try keeper.save(all)
        sites = all
    }

    /// Forgets every site and key on this device, even what can't be read. Posts stay where they are.
    public func removeAllSites() throws {
        try keeper.removeAll()
        (sites, sitesFailure, unreadable) = ([], nil, nil)
    }

    public func test(_ site: PublishSite) async throws { try await SiteSetup.test(site, session: session) }

    /// Checks a Ghost site's address and key, without keeping them.
    public func ghost(address: String, key: String, name: String) async throws -> PublishSite {
        try await SiteSetup.ghost(address: address, key: key, name: name, session: session)
    }

    /// The blogs a Micro.blog token can post to.
    public func blogs(token: String) async throws -> [SiteSetup.Blog] { try await SiteSetup.blogs(token: token, session: session) }

    /// Why a site couldn't be set up or didn't answer.
    public static func words(for error: any Error, _ kind: SiteKind) -> String {
        switch error {
        case GhostError.invalidKey: "That doesn’t look like a Ghost key, which is an ID, a colon and a long code."
        case GhostError.invalidURL: "That address isn’t right. It should look like https://blog.example.com."
        case GhostError.unauthorized: "\(kind.title) didn’t accept that \(kind == .ghost ? "key" : "token")."
        case GhostError.forbidden: "\(kind.title) knows that \(kind == .ghost ? "key" : "token"), but doesn’t let it do this."
        case GhostError.unreachable, GhostError.outcomeUnknown: "Couldn’t reach it. Check the address and your connection."
        case GhostError.notFound, GhostError.unexpectedResponse: kind == .ghost ? "There’s no Ghost site at that address." : "That blog isn’t on this account any more."
        case GhostError.rejected(let why): why
        case let e as ConnectionKeychain.Failure where e != .corrupt: "The Keychain wouldn’t keep the key, so nothing was added."
        default: "That didn’t work. Try again in a minute."
        }
    }

    // MARK: What's published

    /// A note's posts, from every device. Those no longer on their site are left out.
    public func publications(of note: Note) -> [Publication] { known(note).filter { $0.status != .gone } }

    public func publication(of note: Note, on site: String) -> Publication? { publications(of: note).first { $0.site == site } }

    /// What's known of a note's post on a site, even one that's gone, or a note that's been deleted.
    private func known(_ note: UUID, on site: String) -> Publication? {
        Publication.merged(library?.snapshot.note(note)?.published ?? [], receipts[note] ?? []).first { $0.site == site }
    }

    private func known(_ note: Note) -> [Publication] { Publication.merged(note.published, receipts[note.id] ?? []) }

    public func jobs(for note: UUID) -> [PublishJob] { jobs.filter { $0.note == note } }

    public func job(for note: UUID, on site: String) -> PublishJob? { jobs.first { $0.note == note && $0.site == site } }

    /// Puts what this device published back in notes that don't say so: the app quit before writing it, or another device
    /// wrote the list at the same moment. Call after a sync.
    public func reconcile() {
        guard let library else { return }
        for (note, posts) in receipts {
            guard let shown = library.snapshot.note(note)?.published, Publication.merged(shown, posts) != shown else { continue }
            let key = note.uuidString + posts.map { "\($0.site)\($0.changed.timeIntervalSince1970)" }.sorted().joined()
            guard putBack[key, default: 0] < 3 else { continue }
            // It throws while an iPhone's replica is closed in the background, which isn't one of the tries.
            if (try? library.recordPublished(posts, on: note)) != nil { putBack[key, default: 0] += 1 }
        }
    }

    // MARK: Publishing

    public enum Refusal: LocalizedError, Equatable {
        case missingImage, file, leadsToBureau, setupLink, activeHTML, noteDeleted, empty, cannotSave
        public var errorDescription: String? {
            switch self {
            case .missingImage: "One of the note’s images isn’t on this device, so nothing was sent."
            case .file: "Files in a note can’t be published. Take them out to publish the rest."
            case .leadsToBureau: "Something in the note opens your Bureau, where nobody else can go. Take it out to publish the rest."
            case .setupLink: "There’s a setup link in the note, which holds a key to your Bureau. Take it out to publish the rest."
            case .activeHTML: "There’s a script or something like it in the note. Allow it first, or take it out."
            case .noteDeleted: "The note was deleted."
            case .empty: "There’s nothing to publish yet."
            case .cannotSave: "Bureau couldn’t save this to its Outbox, so nothing was sent."
            }
        }
    }

    /// Puts jobs in the outbox, on disk before this returns, and starts sending. A note already on its way to a site isn't
    /// queued for it again.
    /// - Parameter images: the note's images that aren't on every site yet. They're kept with the jobs, so neither an edit nor
    ///   a deleted note changes what goes out.
    public func publish(_ new: [PublishJob], images: [UUID: WebImage] = [:]) throws {
        guard let store else { throw Refusal.cannotSave }
        var added: [PublishJob] = []
        for var job in new where self.job(for: job.note, on: job.site) == nil && !added.contains(where: { $0.site == job.site && $0.note == job.note }) {
            if job.action == .post {
                guard !job.title.allSatisfy(\.isWhitespace) || !job.body.allSatisfy(\.isWhitespace) else { throw Refusal.empty }
                try checkAddresses(job)
                let own = PublishText.attachments(in: job.body)
                if own.contains(where: { self.images?.kind(of: $0) == .file }) { throw Refusal.file }
                let raw = job.isSentAsMarkdown ? PublishText.Raw(job.rawText) : nil
                guard !PublishText.titleLeadsToBureau(job.title), !PublishText.leadsToBureau(PublishText.withoutOwnImages(job.body)), raw?.leadsToBureau != true else { throw Refusal.leadsToBureau }
                guard job.allowsActiveHTML || (PublishText.activeHTML(in: job.body) == nil && PublishText.activeHTML(inTitle: job.title) == nil && raw?.active == nil) else { throw Refusal.activeHTML }
                let there = uploads(of: job.note, to: job.site)
                for id in job.images {
                    job.uploaded[id] = there[id]
                    guard there[id] != nil || images[id] != nil else { throw Refusal.missingImage }
                }
            }
            if let there = known(job.note, on: job.site) {
                if job.post == there.post { (job.knownStatus, job.knownTags, job.madeAt) = (there.status, there.tags, there.at) }
                // Not found before, it's looked for once more under another address, rather than made beside itself.
                else if job.post == nil, there.status == .gone { (job.version, job.madeAt) = (there.version, there.at) }
                job.mark = there.mark ?? job.mark
            }
            do { job.attempts = try store.attempts(note: job.note, site: job.site) } catch { throw Refusal.cannotSave }
            // The same as before, when there's no entry to have it from.
            if known(job.note, on: job.site)?.mark == nil, let last = job.attempts.last { job.mark = last.mark }
            job.notBefore = job.attempts.last?.at.addingTimeInterval(Self.settling)
            added.append(job)
        }
        guard !added.isEmpty else { return }
        do { try store.save(added, images: images) } catch { throw Refusal.cannotSave }
        jobs += added
        flush()
    }

    /// A note's images that are on a site already, put there by this device or, as the note says, by another.
    func uploads(of note: UUID, to site: String) -> [UUID: URL] {
        ((try? store?.uploads(to: site)) ?? [:]).merging(known(note, on: site)?.images ?? [:]) { mine, _ in mine }
    }

    /// Takes a public post back to a draft on its site, without sending the note as it is now.
    public func makeDraft(_ post: Publication, of note: Note) throws {
        guard let site = site(post.site) else { return }
        var job = PublishJob(note: note.id, site: site, title: note.title, body: "", status: .draft, date: now())
        (job.action, job.post, job.version) = (.makeDraft, post.post, post.version)
        try publish([job])
    }

    /// Tries a job again now. - Parameter replacing: goes on with what it stopped to ask: sends it even though the post there
    /// has changed, or makes a new one when the old one can't be found or only looks like it, or sends a deleted note.
    public func retry(_ id: UUID, replacing: Bool = false) {
        guard sending != id, var job = jobs.first(where: { $0.id == id }) else { return }
        if replacing {
            switch job.problem {
            case .gone:
                job.post = nil
                job.status = job.status ?? statusAgain(job)
                job.tags = job.tags ?? job.knownTags
            case .looksPosted: job.isNewAnyway = true
            case .noteDeleted: job.goesWithoutNote = true
            // It's named now, with its version: changed since, that's to be asked about.
            case .postedElsewhere: break
            default: job.replaces = true
            }
        }
        (job.problem, job.message, job.nextTry, job.failures) = (nil, (job.notBefore ?? .distantPast) > now() ? job.message : nil, nil, 0)
        update(job)
        flush()
    }

    /// What a post that wasn't public is made again as: not public.
    private func statusAgain(_ job: PublishJob) -> Publication.Status { [nil, .published].contains(job.knownStatus) ? .published : .draft }

    /// For a job that stopped at a post that may be this note's: it is, so that one is updated, and stays as public as it is.
    public func updateLookalike(_ id: UUID) {
        guard sending != id, var job = jobs.first(where: { $0.id == id }), job.problem == .looksPosted, let post = job.lookalike else { return }
        (job.post, job.version, job.status, job.replaces) = (post, nil, nil, true)
        if job.tags?.isEmpty == true { job.tags = nil }
        update(job)
        retry(id)
    }

    /// Takes a job out of the outbox, unless it's being sent. One that may have got through already stays until the site has
    /// been looked at, so what's there is known; cancelled again, it goes without that, and is looked for if the note is
    /// published there again.
    @discardableResult
    public func cancel(_ id: UUID) -> Bool {
        guard sending != id, let store, var job = jobs.first(where: { $0.id == id }) else { return false }
        // These stopped after looking.
        let hasLooked = [.changedThere, .postedElsewhere, .looksPosted, .gone].contains(job.problem)
        if job.mayHaveLanded, !job.isCancelled, !hasLooked {
            job.isCancelled = true
            (job.problem, job.message, job.nextTry, job.failures) = (nil, nil, nil, 0)
            // What waits to link to it waits to hear what became of it.
            do { try store.save([job]) } catch { return false }
            replace(job)
            flush()
            return true
        }
        return remove(job, remembering: true, store)
    }

    /// Takes a job out, and stops those that were to link to its post.
    private func remove(_ job: PublishJob, remembering: Bool, _ store: OutboxStore) -> Bool {
        let followers = followers(of: job) { $0.problem = .other; $0.message = "The post it links to wasn’t published." }
        do { try store.cancel(job, remembering: remembering, followers: followers) } catch { return false }
        jobs.removeAll { $0.id == job.id }
        for f in followers { replace(f) }
        return true
    }

    /// The same once the site has been looked at, when there's nothing left to remember.
    private func drop(_ job: PublishJob, _ store: OutboxStore) {
        if remove(job, remembering: false, store) { return }
        // Not at once, or it would ask the site over and over.
        var job = job
        job.nextTry = now().addingTimeInterval(Self.waits.last!)
        replace(job)
    }

    private func followers(of job: PublishJob, _ change: (inout PublishJob) -> Void) -> [PublishJob] {
        jobs.filter { $0.form == .linkAfter(job.id) }.map { var j = $0; change(&j); return j }
    }

    private func replace(_ job: PublishJob) { if let i = jobs.firstIndex(where: { $0.id == job.id }) { jobs[i] = job } }

    private func update(_ job: PublishJob) {
        replace(job)
        try? store?.save([job])
    }

    // MARK: Sending

    /// Long enough for a site to have finished with a request it never answered.
    static let settling: TimeInterval = 30
    static let waits: [TimeInterval] = [15, 30, 60, 120, 300, 900]

    private func networkReturned() {
        for var job in jobs where job.isWaiting && job.nextTry != nil {
            job.nextTry = nil
            replace(job)
        }
        flush()
    }

    /// Sends everything that's due. Safe to call at any time: only one thing is sent at once.
    public func flush() {
        guard running == nil, store != nil else { return }
        timer?.cancel()
        running = Task { [weak self] in
            await self?.sendDue()
            guard !Task.isCancelled else { return }
            self?.running = nil
            self?.waitForNext()
        }
    }

    /// Sends what's due and returns when there's nothing more to do for now. Tests wait on it; the apps' sends hold background time of their own.
    func finishSending() async {
        flush()
        await running?.value
    }

    private func isDue(_ job: PublishJob) -> Bool {
        if case .linkAfter = job.form { return false }
        return job.isWaiting && (job.due ?? .distantPast) <= now()
    }

    private func sendDue() async {
        // Each at most once a pass, whatever happens to it.
        var tried: Set<UUID> = []
        while !Task.isCancelled, let job = jobs.first(where: { isDue($0) && !tried.contains($0.id) }) {
            tried.insert(job.id)
            await send(job)
        }
    }

    /// When something can go next. What waits for another post goes when that has, not at a time of its own.
    var nextDue: Date? { jobs.filter { $0.isWaiting && !$0.waitsForAnother }.compactMap(\.due).min() }

    private func waitForNext() {
        if jobs.contains(where: isDue) { return flush() }
        guard let next = nextDue else { return }
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.1, next.timeIntervalSince(self?.now() ?? .now))))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func send(_ job: PublishJob) async {
        guard let store else { return }
        sending = job.id
        #if os(iOS)
        // Time to hear the answer if I leave the app now.
        let background = BackgroundTime()
        defer { background.end() }
        #endif
        // Disconnected meanwhile, everything here belongs to what's gone.
        defer { if self.store === store { sending = nil } }
        var job = job
        let tries = job.attempts.count
        do {
            if sitesFailure != nil { loadSites() }
            guard let site = site(job.site) else {
                if sitesFailure != nil { throw GhostError.unreachable("") }
                return stop(job, .noSite, "\(job.siteName) isn’t set up on this device. Add it in Settings › Publishing.")
            }
            let backend = try site.backend(session: session)
            let context = context(for: job)
            if job.isCancelled {
                let found = try await backend.look(for: job, context)
                guard self.store === store else { return }
                return settle(job, found, store)
            }
            try checkNoteIsThere(job)
            // It may have been waiting since a version of Bureau that let them through.
            try checkAddresses(job)
            // One of this job's own that got there may be known through another device by now: that's found below.
            if job.post == nil, !job.mayHaveLanded { try checkNotPosted(job) }
            try await sendImages(of: &job, backend, store)
            let id = job.id
            let landed = try await backend.send(job, context) { try await self.attempting(id, $0, store) }
            guard self.store === store else { return }
            finish(self.current(job), landed, store)
        } catch {
            guard self.store === store else { return }
            var job = current(job)
            // Refused, or never got there: nothing to look for.
            if (error as? GhostError)?.isRefusal == true, job.attempts.count > tries {
                job.attempts.removeSubrange(tries...)
                job.notBefore = nil
            }
            handle(error, job, store)
        }
    }

    private func context(for job: PublishJob) -> SendContext {
        var others: Set<String> = []
        for n in library?.snapshot.notes ?? [] where n.id != job.note { others.formUnion(n.published.filter { $0.site == job.site }.map(\.post)) }
        for (note, posts) in receipts where note != job.note { others.formUnion(posts.filter { $0.site == job.site }.map(\.post)) }
        return SendContext(since: earliest(job.note), others: others)
    }

    /// A note I've deleted since, here or on another device, isn't posted without asking. Taking a post down still is.
    private func checkNoteIsThere(_ job: PublishJob) throws {
        if job.action == .post, !job.goesWithoutNote, let library, library.snapshot.note(job.note) == nil { throw Refusal.noteDeleted }
    }

    /// Whatever made the job, no address of Bureau's own goes out, not even as words.
    private func checkAddresses(_ job: PublishJob) throws {
        guard job.action == .post else { return }
        let texts = [job.title, PublishText.withoutOwnImages(job.body)] + job.fields
        if texts.contains(where: PublishText.hasSetupLink) { throw Refusal.setupLink }
        if texts.contains(where: PublishText.hasAddress) { throw Refusal.leadsToBureau }
    }

    /// What became of a cancelled job, now that the site has been looked at.
    private func settle(_ job: PublishJob, _ found: Found?, _ store: OutboxStore) {
        guard let found else { return drop(job, store) }
        if found.isMine { return finish(job, found.landed, store) }
        // It never got there. Whether the post is public is still worth knowing; that it changed is for the next update to notice.
        if var post = known(job.note, on: job.site), post.status != found.landed.status {
            (post.status, post.url, post.changed) = (found.landed.status, found.landed.status == .published ? found.landed.url : nil, later(than: post))
            try? store.remember(post, note: job.note)
            keep(post, job.note)
        } else if known(job.note, on: job.site)?.status ?? .gone == .gone {
            // From an earlier job, which nobody had looked for.
            let post = publication(job, found.landed, sent: false)
            try? store.remember(post, note: job.note)
            keep(post, job.note)
        }
        drop(job, store)
    }

    /// The job as it's kept now: what was noted while it was being sent is only there.
    private func current(_ job: PublishJob) -> PublishJob { jobs.first { $0.id == job.id } ?? job }

    /// A note can't have been published before it was made. A day, for clocks that differ.
    private func earliest(_ note: UUID) -> Date { (library?.snapshot.note(note)?.createdAt ?? .distantPast).addingTimeInterval(-86400) }

    /// Writes down that something is about to be changed on the site. Throws, and so nothing is sent, if that can't be saved,
    /// or if a sync brought word since Publish was tapped that the note is deleted or another device made the post.
    /// - Parameter found: the post it turns out to be about, which the job names from now on.
    private func attempting(_ id: UUID, _ found: Landed?, _ store: OutboxStore) throws {
        guard self.store === store, var job = jobs.first(where: { $0.id == id }) else { throw CancellationError() }
        try checkNoteIsThere(job)
        if let found {
            (job.post, job.version, job.madeAt) = (found.post, found.version, found.madeAt ?? job.madeAt)
        } else if job.post == nil { try checkNotPosted(job) }
        let (title, content) = job.content(), kind: PublishJob.Attempt.Kind = job.action == .makeDraft ? .makeDraft : job.post == nil ? .make : .update
        // On disk with the attempt, so a crash now waits like a lost answer does.
        job.notBefore = now().addingTimeInterval(Self.settling)
        job.attempts.append(.init(job: id, kind: kind, mark: job.mark, title: title, content: content, date: job.date, at: now()))
        do { try store.save([job]) } catch { throw Refusal.cannotSave }
        replace(job)
    }

    private func sendImages(of job: inout PublishJob, _ backend: any PublishBackend, _ store: OutboxStore) async throws {
        let missing = job.images.filter { job.uploaded[$0] == nil }
        guard !missing.isEmpty else { return }
        for id in missing {
            guard let image = try store.image(id, of: job.id) else { throw Refusal.missingImage }
            let url = try await backend.upload(image.data, filename: "image-\(UUID().uuidString.prefix(8).lowercased()).\(image.fileExtension)", mimeType: image.mime)
            guard self.store === store else { throw CancellationError() }
            guard ["http", "https"].contains(url.scheme?.lowercased()) else { throw GhostError.unexpectedResponse("") }
            job.uploaded[id] = url
            replace(job)
            // It's up there whether or not that can be saved, and the post needs it.
            try? store.uploaded(id, to: url, for: job)
        }
    }

    /// Stops when a sync brought word, since Publish was tapped, that another device made the post.
    private func checkNotPosted(_ job: PublishJob) throws {
        guard let there = known(job.note, on: job.site), there.status != .gone else { return }
        throw SendStop.postedElsewhere(Landed(post: there.post, url: there.url, version: there.version, status: there.status, slug: there.slug, mark: there.mark))
    }

    private func finish(_ job: PublishJob, _ landed: Landed, _ store: OutboxStore) {
        let post = publication(job, landed, sent: true)
        let followers = followers(of: job) {
            if let url = post.url, post.status == .published { $0.form = .link(url) } else { $0.problem = .other; $0.message = "The post it links to isn’t public." }
        }
        do {
            try store.finish(job, post, followers: followers)
        } catch {
            // It's on the site, but that can't be saved: left as it is, to find the post again rather than make another.
            var job = job
            job.failures += 1
            job.nextTry = now().addingTimeInterval(Self.waits.last!)
            job.message = "Sent to \(job.siteName), but Bureau couldn’t save that."
            return replace(job)
        }
        jobs.removeAll { $0.id == job.id }
        for f in followers { replace(f) }
        keep(post, job.note)
    }

    /// What's known of the note's post now.
    private func publication(_ job: PublishJob, _ landed: Landed, sent: Bool) -> Publication {
        let last = known(job.note, on: job.site)
        // An update can give the post another address, which is its id on Micro.blog.
        var p = last.flatMap { $0.post == landed.post || (job.post != nil && $0.status != .gone) ? $0 : nil } ?? Publication(site: job.site, post: landed.post, status: .draft, at: landed.madeAt ?? job.madeAt ?? job.date)
        p.post = landed.post
        p.status = landed.status
        p.name = job.siteName
        p.url = landed.status == .published ? landed.url : nil
        p.mark = landed.mark ?? (sent ? job.mark : p.mark)
        if sent { p.isUnmarked = landed.isUnmarked }
        p.version = landed.version
        p.slug = landed.slug
        if sent, job.action == .post {
            p.tags = job.tags ?? landed.tags ?? p.tags
            p.images = job.uploaded.filter { job.images.contains($0.key) }
            if let excerpt = job.excerpt { p.excerpt = excerpt }
            if case .link(let url) = job.form {
                // It only points at the whole post, so it isn't out of date when the note changes.
                (p.link, p.digest) = (url.absoluteString, nil)
            } else {
                (p.link, p.digest) = (nil, job.digest ?? Publication.digest(title: job.title, body: job.body))
            }
        }
        // Only found there, it gives way to what the device that sent it says.
        p.changed = sent || last?.status == .gone ? later(than: last) : Date(timeIntervalSince1970: 0)
        return p
    }

    /// Now, or just after the entry it replaces if another device's clock was ahead: the newer entry is the one kept.
    private func later(than old: Publication?) -> Date { max(now(), (old?.changed ?? .distantPast).addingTimeInterval(0.002)) }

    private func keep(_ post: Publication, _ note: UUID) {
        receipts[note] = Publication.merged(receipts[note] ?? [], [post])
        _ = try? library?.recordPublished(receipts[note]!, on: note)
    }

    // MARK: When it doesn't work

    private func stop(_ job: PublishJob, _ problem: PublishJob.Problem, _ message: String) {
        var job = job
        (job.problem, job.message, job.nextTry) = (problem, message, nil)
        update(job)
    }

    private func handle(_ error: any Error, _ job: PublishJob, _ store: OutboxStore) {
        let name = job.siteName
        switch error {
        case is CancellationError:
            var job = job
            job.nextTry = now().addingTimeInterval(Self.waits[0])
            update(job)
        case SendStop.changedThere(let there):
            let words = Self.words(there, job)
            var job = job
            job.post = there.post
            stop(job, .changedThere, words)
        case SendStop.postedElsewhere(let landed):
            // Known here from now on, so it can be updated.
            if known(job.note, on: job.site)?.post != landed.post {
                let post = publication(job, landed, sent: false)
                try? store.remember(post, note: job.note)
                keep(post, job.note)
            }
            let state = Self.state(landed.status)
            stop(adopting(landed, job), .postedElsewhere, "This note is already on \(name)\(landed.status == .published ? "" : ", as \(state)"). Updating it puts this text there and leaves it \(state).")
        case SendStop.looksPosted(let landed, let title):
            var job = job
            job.lookalike = landed.post
            stop(job, .looksPosted, "\(name) already has a post called “\(title.prefix(80))”, which may be this note.")
        case SendStop.gone:
            if var post = known(job.note, on: job.site), post.post == job.post {
                (post.status, post.url, post.changed) = (.gone, nil, later(than: post))
                try? store.remember(post, note: job.note)
                keep(post, job.note)
            }
            // Nothing left to take back, and nothing to send again.
            if job.action == .makeDraft || job.isCancelled { return drop(job, store) }
            stop(job, .gone, "This post couldn’t be found on \(name). It may have been deleted there." + ((job.status ?? statusAgain(job)) == .draft ? " Publishing it again makes a new draft." : ""))
        case GhostError.unauthorized, GhostError.invalidKey:
            stop(job, .key, "\(name) didn’t accept its key. Put in a new one in Settings › Publishing.")
        case GhostError.forbidden:
            stop(job, .key, "\(name) knows the key, but doesn’t let it do this. Check what the key’s owner is allowed to do there.")
        case GhostError.conflict:
            stop(job, .changedThere, "This post was changed on \(name) just now. Replacing it puts this text there.")
        case let error as GhostError where error.isTransient: wait(job, error)
        case GhostError.rejected(let why): stop(job, .other, "\(name) wouldn’t take it: \(why)")
        case GhostError.notFound: stop(job, .other, "\(name) wasn’t found at its address.")
        case GhostError.unexpectedResponse: stop(job, .other, "\(name) gave an answer Bureau doesn’t understand. Check its address, then try again.")
        case Refusal.noteDeleted: stop(job, .noteDeleted, Refusal.noteDeleted.localizedDescription)
        case let error as Refusal: stop(job, .other, error.localizedDescription)
        default: stop(job, .other, "It couldn’t be sent to \(name).")
        }
    }

    /// The job as one about a post that turned out to be there: as public as it is, since nobody chose that for this one.
    private func adopting(_ landed: Landed, _ job: PublishJob) -> PublishJob {
        var job = job
        (job.post, job.version, job.status, job.knownStatus, job.madeAt) = (landed.post, landed.version, job.action == .makeDraft ? .draft : nil, landed.status, nil)
        job.mark = landed.mark ?? job.mark
        // None were chosen for a post that's there.
        if job.tags?.isEmpty == true { job.tags = nil }
        return job
    }

    private static func state(_ status: Publication.Status) -> String {
        switch status { case .draft: "a draft"; case .scheduled: "scheduled"; case .published, .gone: "public" }
    }

    /// What's different about a post that isn't as Bureau left it, and what replacing it does.
    private static func words(_ there: Landed, _ job: PublishJob) -> String {
        let name = job.siteName, isMoved = job.post.map { $0 != there.post } ?? true, state = state(there.status)
        let what = if let known = job.knownStatus, known != there.status { "This post is \(state) on \(name) now, and may have been edited there." }
            else if isMoved { "This post has another address on \(name) now, and may have been edited there." }
            else { "This post was edited on \(name) since Bureau last sent it." }
        if job.action == .makeDraft { return what + " Go on, and it becomes a draft as it is there." }
        let after = job.status.map(Self.state)
        return what + " Replacing it puts this text, title and tags there and " + (after == nil || after == state ? "leaves it \(state)." : "makes it \(after!).")
    }

    private func wait(_ job: PublishJob, _ error: GhostError) {
        var job = job, delay = Self.waits[min(job.failures, Self.waits.count - 1)]
        job.failures += 1
        if case .unreachable = error {
            job.message = job.isCancelled ? "It may already be on \(job.siteName), which can’t be reached. Bureau looks when that works again."
                : "Couldn’t reach \(job.siteName). It’s sent when that works again."
        } else {
            delay = max(delay, Self.settling)
            job.notBefore = now().addingTimeInterval(Self.settling)
            if case .server(let status, _) = error { job.message = status == 429 ? "\(job.siteName) asked Bureau to wait." : "\(job.siteName) isn’t working right now." }
            else { job.message = "\(job.siteName) didn’t answer. Bureau checks whether it arrived before sending it again." }
        }
        job.nextTry = now().addingTimeInterval(delay)
        update(job)
    }
}

#if os(iOS)
/// Time from iOS to finish a send that's under way when the app leaves the screen.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "publish") { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
