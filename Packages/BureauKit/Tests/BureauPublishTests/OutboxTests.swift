import BureauCore
import BureauEngine
import Foundation
import GRDB
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import BureauKit
@testable import BureauPublish

/// The server's side of attachments: nothing there, and perhaps no way to it.
final class NoBlobs: AttachmentTransport {
    private let failure = Mutex<(any Error)?>(nil)
    func fail(_ error: any Error) { failure.withLock { $0 = error } }
    func upload(_ ciphertext: Data, for attachment: UUID) async throws { if let e = failure.withLock({ $0 }) { throw e } }
    func download(attachment: UUID) async throws -> Data { throw failure.withLock { $0 } ?? AttachmentStore.Failure.notUploadedYet }
}

/// A picture that says where it was taken, if asked to.
func picture(_ width: Int, _ height: Int, _ type: UTType, location: Bool = false, orientation: Int = 1) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
    let out = NSMutableData(), destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
    var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
    if location {
        properties[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
                                                     kCGImagePropertyGPSLongitude: 45.5, kCGImagePropertyGPSLongitudeRef: "E"]
        properties[kCGImagePropertyIPTCDictionary] = [kCGImagePropertyIPTCCity: "Somewhere"]
    }
    CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
    CGImageDestinationFinalize(destination)
    return out as Data
}

/// A device: a library, an outbox on disk, and a clock the test moves.
@MainActor
final class Device {
    let library: Library
    let keeper: FakeKeeper
    let sites: FakeSites
    let url: URL
    var time = Date()
    var publishing: Publishing!
    /// The device's attachments, whose bytes are in `files`.
    let pictures: AttachmentStore
    let blobs = NoBlobs()
    let files = FileManager.default.temporaryDirectory.appending(path: "bureau-publish-files-\(UUID().uuidString)")
    lazy var images: (any PublishImages)? = pictures

    init(_ name: String, _ sites: FakeSites, blogs: [PublishSite] = [FakeSites.ghostSite, FakeSites.microSite]) {
        library = Library(store: try! ReplicaStore(actor: .user(device: name), node: name))
        keeper = FakeKeeper(blogs)
        pictures = try! AttachmentStore(library: library, folder: files, transport: blobs)
        self.sites = sites
        url = FileManager.default.temporaryDirectory.appending(path: "bureau-publish-\(UUID().uuidString)/outbox.sqlite")
        launch()
    }

    deinit { for u in [url.deletingLastPathComponent(), files] { try? FileManager.default.removeItem(at: u) } }

    func edit(_ note: UUID, _ body: String) {
        try! library.store.editNote(.init(.note, note), body: body)
        library.reload()
    }

    func outboxCount(_ table: String) throws -> Int { try DatabaseQueue(path: url.path).read { try Int.fetchOne($0, sql: "SELECT count(*) FROM \(table)") ?? 0 } }

    /// Starts again from what's on disk, as after a crash.
    func launch() {
        publishing?.detach(erase: false)
        publishing = Publishing(keeper: keeper, session: sites.session, watchesNetwork: false) { [unowned self] in time }
        publishing.images = images
        publishing.attach(library, outbox: url)
    }

    func note(_ title: String = "Why", _ body: String = "First paragraph.\n\nSecond.") -> UUID { library.addNote(title, body: body)! }

    func publish(_ note: UUID, to site: PublishSite = FakeSites.ghostSite, isDraft: Bool = false) throws {
        let n = library.snapshot.note(note)!, there = publishing.publication(of: n, on: site.id)
        var job = PublishJob(note: note, site: site, title: n.title, body: n.body, status: isDraft ? .draft : there == nil ? .published : nil, date: time)
        (job.post, job.version) = (there?.post, there?.version)
        try publishing.publish([job])
    }

    /// Lets everything due go out, then moves on an hour and does it again, `times` times.
    func settle(_ times: Int = 1) async {
        for i in 0..<times {
            if i > 0 { time += 3600 }
            await publishing.finishSending()
        }
    }

    func posts(_ note: UUID) -> [Publication] { publishing.publications(of: library.snapshot.note(note)!) }

    /// The other device's version of a note, as a sync would bring it.
    func pull(_ note: UUID, from other: Device) throws {
        var s = try other.library.store.record(RecordRef(.note, note))!
        s.seq = Int64.random(in: 1...1_000_000)
        try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
        library.reload()
    }
}

@MainActor
@Suite struct OutboxTests {
    let sites = FakeSites()
    nonisolated static let both = [FakeSites.ghostSite, FakeSites.microSite]

    private func made(_ site: PublishSite) -> Int { site.kind == .ghost ? sites.ghostPosts.count : sites.blogPosts.count }
    private func text(_ site: PublishSite) -> String {
        site.kind == .ghost ? sites.ghostPosts.last?["html"] as? String ?? "" : (sites.blogPosts.last?["content"] as? [String])?.first ?? ""
    }

    // MARK: Sending

    @Test(arguments: both) func publishesAndSaysWhere(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note()
        try d.publish(id, to: site)
        await d.settle()
        #expect(made(site) == 1)
        #expect(d.publishing.jobs.isEmpty)
        // In the note itself, as an operation the server takes and the other devices get.
        let p = try #require(d.library.snapshot.note(id)?.published.first)
        #expect(p.site == site.id && p.status == .published && p.url != nil && p.name == site.name)
        let op = try #require(try d.library.store.pending().last)
        try OpValidator.validate(op)
        guard case .set(let f) = op.kind else { Issue.record("not a set"); return }
        #expect(Array(f.keys) == [Schema.published])
        #expect(!String(decoding: try JSONEncoder().encode(op), as: UTF8.self).contains(site.key), "a key left the device")
    }

    @Test func ghostGetsWhatWasChosen() async throws {
        let d = Device("mac", sites), id = d.note("Why", "~~Old~~ **new**")
        var job = PublishJob(note: id, site: FakeSites.ghostSite, title: "Why", body: "~~Old~~ **new**", tags: ["life", "Life", "work"], date: d.time)
        (job.slug, job.excerpt) = ("why-not", "Short.")
        try d.publishing.publish([job])
        await d.settle()
        let p = try #require(sites.ghostPosts.first)
        #expect(p["title"] as? String == "Why" && p["slug"] as? String == "why-not" && p["custom_excerpt"] as? String == "Short." && p["status"] as? String == "published")
        #expect((p["html"] as? String)?.contains("<strong>new</strong>") == true)
        #expect((p["tags"] as? [[String: String]])?.compactMap { $0["name"] } == ["life", "work"])
        let r = try #require(sites.requests.first { $0.isMake })
        #expect(r.query["source"] == "html")
    }

    /// An edit from an agent or another device after the tap, before it's sent.
    @Test(arguments: both) func sendsTheTextAsItWasWhenPublishWasTapped(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note("Why", "As I wrote it.")
        sites.failNext(.unreachable)
        try d.publish(id, to: site)
        var s = try #require(try d.library.store.record(RecordRef(.note, id)))
        s.fields["body"] = "An agent was here."
        s.fields["title"] = "Changed"
        (s.seq, s.updatedBy) = (9, .agent(agent: "Claude Code", session: "s"))
        try d.library.store.apply(PullResponse(records: [s], cursor: 9, more: false))
        try d.library.store.editNote(RecordRef(.note, id), body: "An agent was here.")
        d.library.reload()
        await d.settle()
        #expect(made(site) == 0)
        d.launch()   // and after a relaunch
        d.time += 3600
        await d.settle()
        #expect(made(site) == 1)
        #expect(text(site).contains("As I wrote it.") && !text(site).contains("agent"))
        let note = try #require(d.library.snapshot.note(id))
        #expect(note.body == "An agent was here.")
        #expect(d.posts(id).first?.isBehind(note) == true, "it can be updated")
    }

    // MARK: Never twice

    @Test(arguments: both) func aLostReplyNeverPostsTwice(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note()
        sites.failNext(.lostReply, \.isMake)
        try d.publish(id, to: site)
        await d.settle()
        #expect(made(site) == 1)
        #expect(d.publishing.jobs.first?.isWaiting == true && d.publishing.jobs.first?.mayHaveLanded == true)
        await d.settle(3)
        #expect(made(site) == 1)
        #expect(d.publishing.jobs.isEmpty)
        #expect(d.posts(id).first?.status == .published)
    }

    /// A proxy gave up waiting, or went on to another page, though the site had made the post.
    @Test(arguments: both, [408, 499, 303, 502]) func anUnclearAnswerNeverPostsTwice(_ site: PublishSite, _ status: Int) async throws {
        let d = Device("mac", sites), id = d.note()
        sites.failNext(.lostStatus(status), \.isMake)
        try d.publish(id, to: site)
        await d.settle()
        #expect(made(site) == 1 && d.publishing.jobs.first?.mayHaveLanded == true)
        d.time += 3600
        if let job = d.publishing.jobs.first { d.publishing.retry(job.id) }
        await d.settle(3)
        #expect(made(site) == 1 && d.publishing.jobs.isEmpty && d.posts(id).count == 1)
    }

    /// Tried before, so it has a time of its own from then, which passed while it waits for another post.
    @Test func aLinkWaitingForAPostSetsNoTimer() async throws {
        let d = Device("mac", sites), id = d.note(), micro = FakeSites.microSite
        sites.failNext(.lostReply, \.isMake)
        try d.publish(id, to: micro)
        await d.settle()
        let first = try #require(d.publishing.jobs.first)
        #expect(d.publishing.cancel(first.id) && d.publishing.cancel(first.id), "remembered")
        sites.failNext(.status(401))
        let ghost = PublishJob(note: id, site: FakeSites.ghostSite, title: "Why", body: "One.", date: d.time)
        var link = PublishJob(note: id, site: micro, title: "Why", body: "One.", date: d.time)
        link.form = .linkAfter(ghost.id)
        try d.publishing.publish([ghost, link])
        d.time += 3600
        await d.settle()
        let waiting = try #require(d.publishing.job(for: id, on: micro.id))
        #expect(waiting.isWaiting && waiting.notBefore.map { $0 < d.time } == true)
        #expect(d.publishing.job(for: id, on: FakeSites.ghostSite.id)?.problem == .key)
        #expect(d.publishing.nextDue == nil)
    }

    @Test(arguments: both) func aCrashBeforeTheAnswerNeverPostsTwice(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note()
        sites.failNext(.lostReply, \.isMake)
        try d.publish(id, to: site)
        await d.settle()
        d.launch()
        d.time += 3600
        await d.settle(3)
        #expect(made(site) == 1)
        #expect(d.publishing.jobs.isEmpty && d.posts(id).count == 1)
    }

    /// Killed with the request on its way, so what's on disk is what was there at that moment.
    @Test(arguments: both) func aRelaunchStraightAfterAnAttemptWaitsForTheSite(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note(), url = d.url
        nonisolated(unsafe) var atTheTime: [PublishJob] = []
        sites.failNext(.lostReply) { r in
            guard r.isMake else { return false }
            atTheTime = (try? OutboxStore(url: url).jobs()) ?? []
            return true
        }
        try d.publish(id, to: site)
        await d.settle()
        let job = try #require(atTheTime.first)
        #expect(job.mayHaveLanded, "written down first")
        d.publishing.detach(erase: false)
        let store = try OutboxStore(url: url)
        try store.save([job])
        store.close()
        d.launch()
        let before = sites.requests.count
        await d.settle()
        d.publishing.retry(job.id)
        await d.settle()
        #expect(sites.requests.count == before, "the site may still be working on it")
        await d.settle(2)
        #expect(made(site) == 1 && d.publishing.jobs.isEmpty)
    }

    /// Another post with the same date is somebody else's.
    @Test func aPostFromTheSameSecondIsLeftAlone() async throws {
        let d = Device("mac", sites), first = d.note("", "First words."), second = d.note("", "Quite different.")
        try d.publish(first, to: FakeSites.microSite)
        await d.settle()
        sites.failNext(.unreachable, \.isMake)
        try d.publish(second, to: FakeSites.microSite)
        await d.settle(3)
        #expect(sites.blogPosts.compactMap { ($0["content"] as? [String])?.first } == ["First words.", "Quite different."])
    }

    /// Publish was tapped offline, and the other device's post arrived by sync before it went.
    @Test(arguments: both) func aSyncedPostStopsASecondOne(_ site: PublishSite) async throws {
        let mac = Device("mac", sites), phone = Device("phone", sites), id = mac.note("Why", "One.")
        try phone.pull(id, from: mac)
        sites.failNext(.unreachable)
        var job = PublishJob(note: id, site: site, title: "Why", body: "Two.", date: mac.time)
        job.tags = []
        try mac.publishing.publish([job])
        await mac.settle()
        try phone.publish(id, to: site)
        await phone.settle()
        try mac.library.store.acknowledge(Dictionary(uniqueKeysWithValues: try mac.library.store.pending().map { ($0.id, .applied(seq: 1)) }))
        try mac.pull(id, from: phone)
        await mac.settle(2)
        #expect(made(site) == 1 && mac.publishing.jobs.first?.problem == .postedElsewhere)
        let there = try #require(phone.posts(id).first)
        #expect(mac.posts(id) == [there], "what the phone wrote about it stays")
    }

    /// Found on the site, it mustn't replace what the device that sent it knows.
    @Test func whatTheSenderSaysWinsOverWhatWasFound() async throws {
        let mac = Device("mac", sites), phone = Device("phone", sites), id = mac.note()
        try phone.pull(id, from: mac)
        try mac.publish(id)
        await mac.settle()
        phone.time += 60
        // Its publish id reached the phone, and its entry didn't.
        let n = phone.library.snapshot.note(id)!
        var job = PublishJob(note: id, site: FakeSites.ghostSite, title: n.title, body: n.body, date: phone.time)
        job.mark = try #require(mac.posts(id).first?.mark)
        try phone.publishing.publish([job])
        await phone.settle()
        #expect(phone.publishing.jobs.first?.problem == .postedElsewhere)
        let sent = try #require(mac.posts(id).first), found = try #require(phone.posts(id).first)
        #expect(found.digest == nil && Publication.merged([found], [sent]) == [sent] && Publication.merged([sent], [found]) == [sent])
    }

    /// Micro.blog's answer has only the address, so it's read back. Failing at that isn't failing to post.
    @Test func failingToReadThePostBackIsntFailingToPost() async throws {
        let d = Device("mac", sites), id = d.note()
        sites.failNext(.unreachable) { $0.query["url"] != nil }
        try d.publish(id, to: FakeSites.microSite)
        await d.settle(3)
        #expect(made(FakeSites.microSite) == 1)
        #expect(d.posts(id).first?.status == .published && d.publishing.jobs.isEmpty)
    }

    @Test(arguments: both) func tappingTwiceSendsOnce(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note()
        try d.publish(id, to: site)
        try d.publish(id, to: site)
        #expect(d.publishing.jobs.count == 1)
        d.publishing.flush()
        await d.settle(2)
        #expect(made(site) == 1)
    }

    /// Cancelled when it had in fact arrived, then changed and published again: the same post, with the new text.
    @Test(arguments: both) func publishingAgainAfterCancellingFindsTheFirst(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note("Why", "One.")
        sites.failNext(.lostReply, \.isMake)
        try d.publish(id, to: site)
        await d.settle()
        #expect(d.publishing.cancel(d.publishing.jobs[0].id))
        // And told not to look either.
        #expect(d.publishing.cancel(d.publishing.jobs[0].id) && d.publishing.jobs.isEmpty)
        d.edit(id, "Two.")
        d.launch()
        d.time += 60
        try d.publish(id, to: site)
        await d.settle(2)
        #expect(made(site) == 1)
        #expect(text(site).contains("Two."))
    }

    @Test func aSecondDeviceFindsTheFirstOnesGhostPost() async throws {
        let mac = Device("mac", sites), phone = Device("phone", sites), id = mac.note()
        try phone.pull(id, from: mac)
        try mac.publish(id)
        await mac.settle()
        // The phone hasn't synced since.
        try phone.publish(id)
        await phone.settle()
        #expect(sites.ghostPosts.count == 1)
        let job = try #require(phone.publishing.jobs.first)
        #expect(job.problem == .looksPosted && phone.posts(id).isEmpty, "only its title says so")
        phone.publishing.updateLookalike(job.id)
        await phone.settle(2)
        #expect(sites.ghostPosts.count == 1 && phone.publishing.jobs.isEmpty)
        #expect(phone.posts(id).first?.post == mac.posts(id).first?.post)
    }

    @Test func aSecondDeviceWithTheSameTextFindsTheFirstOnesMicroblogPost() async throws {
        let mac = Device("mac", sites), phone = Device("phone", sites), id = mac.note()
        try phone.pull(id, from: mac)
        try mac.publish(id, to: FakeSites.microSite)
        await mac.settle()
        phone.time += 5
        try phone.publish(id, to: FakeSites.microSite)
        await phone.settle()
        #expect(sites.blogPosts.count == 1 && phone.publishing.jobs.isEmpty)
    }

    /// Each device published to its own site at the same moment, and one's list overwrote the other's.
    @Test func twoDevicesListsBecomeOne() async throws {
        let mac = Device("mac", sites), phone = Device("phone", sites), id = mac.note()
        try phone.pull(id, from: mac)
        try mac.publish(id)
        await mac.settle()
        try phone.publish(id, to: FakeSites.microSite)
        await phone.settle()
        // Taken as the server's answer, which had the phone's write last.
        try mac.library.store.acknowledge(Dictionary(uniqueKeysWithValues: try mac.library.store.pending().map { ($0.id, .applied(seq: 1)) }))
        try mac.pull(id, from: phone)
        #expect(mac.library.snapshot.note(id)?.published.count == 1)
        #expect(mac.posts(id).count == 2, "what this device did is never forgotten")
        mac.publishing.reconcile()
        #expect(mac.library.snapshot.note(id)?.published.count == 2)
        let count = try mac.library.store.pending().count
        mac.publishing.reconcile()
        #expect(try mac.library.store.pending().count == count, "nothing more to say")
    }

    /// An older server refuses the field: it's tried a few times, not forever.
    @Test func aRefusedListIsntSentForever() async throws {
        let d = Device("mac", sites), id = d.note()
        try d.library.store.acknowledge(Dictionary(uniqueKeysWithValues: try d.library.store.pending().map { ($0.id, .applied(seq: 1)) }))
        var s = try #require(try d.library.store.record(RecordRef(.note, id)))
        s.seq = 1
        try d.library.store.apply(PullResponse(records: [s], cursor: 1, more: false))
        try d.publish(id)
        await d.settle()
        var refused = 0
        for _ in 0..<20 {
            let ops = try d.library.store.pending()
            refused += ops.count
            try d.library.store.acknowledge(Dictionary(uniqueKeysWithValues: ops.map { ($0.id, .rejected(code: "invalid", reason: "unknown field published")) }))
            d.library.reload()
            d.publishing.reconcile()
        }
        #expect(refused <= 4)
        #expect(d.posts(id).first?.status == .published, "still known here")
    }

    // MARK: Changing what's there

    @Test(arguments: both) func updatesTheSamePostAndNoticesChangesThere(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note("Why", "One.")
        try d.publish(id, to: site)
        await d.settle()
        try d.library.store.editNote(RecordRef(.note, id), body: "Two.")
        d.library.reload()
        sites.failNext(.lostReply) { $0.method == "PUT" || $0.json["action"] is String }
        try d.publish(id, to: site)
        await d.settle(2)
        #expect(made(site) == 1 && text(site).contains("Two.") && d.publishing.jobs.isEmpty, "an update whose answer was lost isn't a conflict")
        #expect(d.posts(id).first?.isBehind(d.library.snapshot.note(id)!) == false)

        if site.kind == .ghost { sites.editGhost(0) { $0["html"] = "<p>Edited there.</p>" } } else { sites.editBlog(0, content: "Edited there.") }
        try d.library.store.editNote(RecordRef(.note, id), body: "Three.")
        d.library.reload()
        try d.publish(id, to: site)
        await d.settle()
        #expect(text(site).contains("Edited there."))
        #expect(d.publishing.jobs.first?.problem == .changedThere)
        d.publishing.retry(d.publishing.jobs[0].id, replacing: true)
        await d.settle()
        #expect(text(site).contains("Three.") && d.publishing.jobs.isEmpty)
    }

    @Test(arguments: both) func takesAPostBackToADraftWithoutSendingTheNote(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note("Why", "One.")
        try d.publish(id, to: site)
        await d.settle()
        try d.library.store.editNote(RecordRef(.note, id), body: "Two.")
        d.library.reload()
        try d.publishing.makeDraft(d.posts(id)[0], of: d.library.snapshot.note(id)!)
        await d.settle()
        let p = try #require(d.posts(id).first)
        #expect(p.status == .draft && p.url == nil)
        #expect(text(site).contains("One."))
        #expect(p.isBehind(d.library.snapshot.note(id)!), "the note still has a change to send")
    }

    @Test(arguments: both) func aPostDeletedThereCanBeMadeAgain(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note()
        try d.publish(id, to: site)
        await d.settle()
        sites.deleteAll()
        try d.library.store.editNote(RecordRef(.note, id), body: "Two.")
        d.library.reload()
        try d.publish(id, to: site)
        await d.settle()
        #expect(d.publishing.jobs.first?.problem == .gone)
        #expect(d.posts(id).isEmpty)
        d.publishing.retry(d.publishing.jobs[0].id, replacing: true)
        await d.settle(2)
        #expect(made(site) == 1 && d.posts(id).first?.status == .published)
    }

    @Test(arguments: both) func revertingAPostThatsGoneMakesNothing(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note()
        try d.publish(id, to: site)
        await d.settle()
        sites.deleteAll()
        try d.publishing.makeDraft(d.posts(id)[0], of: d.library.snapshot.note(id)!)
        await d.settle(2)
        #expect(made(site) == 0 && d.publishing.jobs.isEmpty && d.posts(id).isEmpty)
    }

    @Test func aPostTakenDownOnMicroblogIsntPutBackUnasked() async throws {
        let d = Device("mac", sites), id = d.note("Why", "One.")
        try d.publish(id, to: FakeSites.microSite)
        await d.settle()
        sites.setBlogStatus(0, "draft")
        try d.library.store.editNote(RecordRef(.note, id), body: "Two.")
        d.library.reload()
        try d.publish(id, to: FakeSites.microSite)
        await d.settle()
        #expect(d.publishing.jobs.first?.problem == .changedThere && text(FakeSites.microSite) == "One.")
    }

    @Test func myOwnFooterInGhostIsKept() async throws {
        let d = Device("mac", sites), id = d.note("Why", "One.")
        try d.publish(id)
        await d.settle()
        sites.editGhost(0) { $0["codeinjection_foot"] = "<script>mine()</script>\n" + ($0["codeinjection_foot"] as! String) }
        try d.library.store.editNote(RecordRef(.note, id), body: "Two.")
        d.library.reload()
        try d.publish(id)
        await d.settle()
        d.publishing.retry(d.publishing.jobs[0].id, replacing: true)
        await d.settle()
        let foot = try #require(sites.ghostPosts[0]["codeinjection_foot"] as? String)
        #expect(foot.contains("mine()") && foot.matches(of: /bureau:/).count == 1)
    }

    // MARK: Two sites at once

    @Test func microblogLinksToTheGhostPost() async throws {
        let d = Device("mac", sites), id = d.note("Why I left", "First *paragraph*.\n\nSecond.")
        let sheet = try #require(PublishDraft(id, publishing: d.publishing, library: d.library, defaults: UserDefaults(suiteName: UUID().uuidString)!))
        #expect(sheet.chosen == [FakeSites.ghostSite.id])
        sheet.toggle(FakeSites.microSite.id)
        #expect(sheet.destinations.map(sheet.summary) == ["New public post", "New public post: link and first paragraph"])
        #expect(sheet.actionTitle == "Publish Now")
        // Ghost is slow to answer: the link waits for it.
        sites.failNext(.unreachable)
        #expect(sheet.publish())
        await d.settle()
        #expect(sites.blogPosts.isEmpty)
        let again = try #require(PublishDraft(id, publishing: d.publishing, library: d.library, defaults: UserDefaults(suiteName: UUID().uuidString)!))
        #expect(again.chosen.isEmpty && !again.canPublish)
        d.launch()
        await d.settle(3)
        #expect(sites.ghostPosts.count == 1)
        #expect(text(FakeSites.microSite) == "[Why I left](https://blog.example.com/post-1/)\n\nFirst *paragraph*.")
        #expect(sites.blogPosts.first?["name"] == nil)
        let note = try #require(d.library.snapshot.note(id))
        #expect(d.publishing.status(of: note) == .published(note.published, isBehind: false))
    }

    @Test func linksToOtherNotesStayBehindOrGoToTheirPosts() async throws {
        let d = Device("mac", sites), first = d.note("First", "One.")
        let id = d.note("Second", "After [the first](\(RecordLink.url(first))).")
        func sheet() throws -> PublishDraft { try #require(PublishDraft(id, publishing: d.publishing, library: d.library, defaults: UserDefaults(suiteName: UUID().uuidString)!)) }
        let words = try sheet()
        #expect(words.checks.first { $0.id == "notes" }?.result == .warning && words.canPublish)
        words.toggle(FakeSites.ghostSite.id)
        words.toggle(FakeSites.microSite.id)
        #expect(words.publish())
        await d.settle()
        #expect(text(FakeSites.microSite) == "After the first.")
        let sent = try #require(d.library.snapshot.note(id))
        #expect(d.publishing.status(of: sent) == .published(sent.published, isBehind: false), "the note is what was sent")

        // The first is on the site now, so the link goes there.
        try d.publish(first, to: FakeSites.microSite)
        await d.settle()
        let post = try #require(d.library.snapshot.note(first).flatMap { d.publishing.publication(of: $0, on: FakeSites.microSite.id)?.url })
        let linked = try sheet()
        if !linked.chosen.contains(FakeSites.microSite.id) { linked.toggle(FakeSites.microSite.id) }
        #expect(linked.checks.first { $0.id == "notes" }?.result == .passed)
        #expect(linked.publish())
        await d.settle()
        #expect(sites.blogPosts.contains { ($0["content"] as? [String])?.first == "After [the first](\(post.absoluteString))." })
    }

    @Test func cancellingTheGhostPostStopsTheLinkToIt() async throws {
        let d = Device("mac", sites), id = d.note()
        let sheet = try #require(PublishDraft(id, publishing: d.publishing, library: d.library, defaults: UserDefaults(suiteName: UUID().uuidString)!))
        sheet.toggle(FakeSites.microSite.id)
        sites.failNext(.unreachable)
        #expect(sheet.publish())
        await d.settle()
        #expect(d.publishing.cancel(d.publishing.jobs[0].id))
        #expect(d.publishing.jobs.map(\.problem) == [.other])
        await d.settle(2)
        #expect(sites.blogPosts.isEmpty && sites.ghostPosts.isEmpty)
    }

    // MARK: Cancelling what may have got through

    private enum Doing: CaseIterable { case make, update, makeDraft }

    @Test(arguments: both, [0, 1, 2]) func cancellingAfterALostReplyFindsOutWhatHappened(_ site: PublishSite, _ which: Int) async throws {
        let doing = Doing.allCases[which], d = Device("mac", sites), id = d.note("Why", "One.")
        if doing != .make {
            try d.publish(id, to: site)
            await d.settle()
            d.edit(id, "Two.")
            sites.failNext(.lostReply) { $0.method == "PUT" || $0.json["action"] is String }
        } else { sites.failNext(.lostReply, \.isMake) }
        if doing == .makeDraft { try d.publishing.makeDraft(d.posts(id)[0], of: d.library.snapshot.note(id)!) } else { try d.publish(id, to: site) }
        await d.settle()
        let job = try #require(d.publishing.jobs.first)
        #expect(job.mayHaveLanded, "\(doing) is written down too")
        // Offline, it says so and waits.
        sites.failNext(.unreachable)
        #expect(d.publishing.cancel(job.id))
        d.launch()
        d.time += 60
        await d.settle()
        #expect(d.publishing.jobs.first?.isCancelled == true && d.publishing.jobs.first?.message?.contains("may already be on") == true)
        await d.settle(2)
        #expect(d.publishing.jobs.isEmpty && made(site) == 1)
        let p = try #require(d.posts(id).first), note = d.library.snapshot.note(id)!
        switch doing {
        case .make: #expect(p.status == .published && p.url != nil && !p.isBehind(note))
        case .update: #expect(p.status == .published && !p.isBehind(note))
        case .makeDraft: #expect(p.status == .draft && p.url == nil && p.isBehind(note))
        }
        // And the next update isn't taken for a change made there.
        d.edit(id, "Three.")
        try d.publish(id, to: site)
        await d.settle(2)
        #expect(d.publishing.jobs.isEmpty && made(site) == 1 && text(site).contains("Three."))
    }

    @Test(arguments: both) func cancellingWhatNeverArrivedLeavesNothing(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note()
        sites.failNext(.unreachable, \.isMake)
        try d.publish(id, to: site)
        await d.settle()
        #expect(d.publishing.jobs.first?.mayHaveLanded == false)
        #expect(d.publishing.cancel(d.publishing.jobs[0].id) && d.publishing.jobs.isEmpty)
        // An answer that isn't one, and nothing there: a server that gave up halfway.
        sites.failNext(.status(502), \.isMake)
        try d.publish(id, to: site)
        await d.settle()
        #expect(d.publishing.cancel(d.publishing.jobs[0].id) && d.publishing.jobs.count == 1)
        await d.settle(2)
        #expect(d.publishing.jobs.isEmpty && made(site) == 0 && d.posts(id).isEmpty)
    }

    /// Published, not looked for, changed and published again, and then the answer to that is lost too.
    @Test(arguments: both, [false, true]) func aFoundPostIsRememberedBeforeItsUpdated(_ site: PublishSite, _ drops: Bool) async throws {
        sites.dropsFooters = drops
        let d = Device("mac", sites), id = d.note("", "One.")
        sites.failNext(.lostReply, \.isMake)
        try d.publish(id, to: site)
        await d.settle()
        d.publishing.cancel(d.publishing.jobs[0].id)
        d.publishing.cancel(d.publishing.jobs[0].id)
        d.time += 180
        d.edit(id, "Two.")
        sites.failNext(.lostReply) { $0.method == "PUT" || $0.json["action"] is String }
        try d.publish(id, to: site)
        await d.settle()
        #expect(text(site).contains("Two.") && d.publishing.jobs.count == 1)
        d.publishing.cancel(d.publishing.jobs[0].id)
        await d.settle(2)
        #expect(d.publishing.jobs.isEmpty && d.posts(id).count == 1)
        d.time += 180
        d.edit(id, "Three.")
        try d.publish(id, to: site)
        await d.settle(2)
        if d.publishing.jobs.first?.problem == .changedThere {
            #expect(drops && site.kind == .ghost, "without a footer Bureau can't tell its own update")
            d.publishing.retry(d.publishing.jobs[0].id, replacing: true)
            await d.settle()
        }
        #expect(made(site) == 1 && text(site).contains("Three.") && d.publishing.jobs.isEmpty)
    }

    /// An earlier job's post is there, and this one's text isn't.
    @Test(arguments: both) func anUpdateThatNeverArrivedIsntSaidToHave(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note("Why", "One.")
        sites.failNext(.lostReply, \.isMake)
        try d.publish(id, to: site)
        await d.settle()
        d.publishing.cancel(d.publishing.jobs[0].id)
        d.publishing.cancel(d.publishing.jobs[0].id)
        d.time += 180
        d.edit(id, "Two.")
        sites.failNext(.status(502)) { $0.method == "PUT" || $0.json["action"] is String }
        try d.publish(id, to: site)
        await d.settle()
        d.publishing.cancel(d.publishing.jobs[0].id)
        await d.settle(2)
        #expect(text(site).contains("One.") && d.publishing.jobs.isEmpty)
        let p = try #require(d.posts(id).first)
        #expect(p.digest != Publication.digest(title: "Why", body: "Two."))
        #expect(try d.outboxCount("attempt") == 0, "nothing left to look for")
    }

    /// The link waits to hear what became of the post it's to.
    @Test(arguments: [true, false]) func aLinkFollowsACancelledPostThatArrived(_ arrived: Bool) async throws {
        let d = Device("mac", sites), id = d.note(), s = try sheet(d, id, on: Self.both)
        sites.failNext(arrived ? .lostReply : .status(502), \.isMake)
        #expect(s.publish())
        await d.settle()
        d.publishing.cancel(d.publishing.jobs[0].id)
        await d.settle(3)
        if arrived {
            #expect(d.publishing.jobs.isEmpty && sites.ghostPosts.count == 1 && text(FakeSites.microSite).contains("https://blog.example.com/post-1/"))
        } else {
            #expect(sites.blogPosts.isEmpty && d.publishing.jobs.map(\.message) == ["The post it links to wasn’t published."])
        }
    }

    @Test func updatingAPostFromElsewhereKeepsItsTagsAndLaterEdits() async throws {
        let mac = Device("mac", sites), phone = Device("phone", sites), id = mac.note()
        try phone.pull(id, from: mac)
        try mac.publishing.publish([PublishJob(note: id, site: FakeSites.ghostSite, title: "Why", body: "One.", tags: ["essays"], date: mac.time)])
        await mac.settle()
        try phone.publish(id)
        await phone.settle()
        phone.publishing.updateLookalike(phone.publishing.jobs[0].id)
        await phone.settle(2)
        #expect((sites.ghostPosts[0]["tags"] as? [[String: String]])?.compactMap { $0["name"] } == ["essays"] && phone.posts(id).first?.tags == ["essays"])

        // A publish id it knows, and an edit there between the question and the answer.
        let tablet = Device("tablet", sites)
        try tablet.pull(id, from: mac)
        var post = PublishJob(note: id, site: FakeSites.ghostSite, title: "Why", body: "Tablet.", date: tablet.time)
        post.mark = try #require(phone.posts(id).first?.mark)
        var n = try #require(try tablet.library.store.record(RecordRef(.note, id)))
        (n.fields["published"], n.seq) = (nil, n.seq + 1)
        try tablet.library.store.apply(PullResponse(records: [n], cursor: n.seq, more: false))
        tablet.library.reload()
        try tablet.publishing.publish([post])
        await tablet.settle()
        #expect(tablet.publishing.jobs.first?.problem == .postedElsewhere)
        sites.editGhost(0) { $0["html"] = "<p>Edited there.</p>" }
        tablet.publishing.retry(tablet.publishing.jobs[0].id, replacing: true)
        await tablet.settle()
        #expect(tablet.publishing.jobs.first?.problem == .changedThere && text(FakeSites.ghostSite).contains("Edited there."))
    }

    // MARK: Who can see it

    private func setStatus(_ site: PublishSite, _ status: String) { if site.kind == .ghost { sites.editGhost(0) { $0["status"] = status } } else { sites.setBlogStatus(0, status) } }
    private func status(_ site: PublishSite) -> String? { site.kind == .ghost ? sites.ghostPosts.last?["status"] as? String : (sites.blogPosts.last?["post-status"] as? [String])?.first }

    @Test func eachPostStaysAsPublicAsItIs() async throws {
        let d = Device("mac", sites), id = d.note("Why", "One.")
        try d.publish(id, isDraft: true)
        await d.settle()
        try d.publish(id, to: FakeSites.microSite)
        await d.settle()
        d.edit(id, "Two.")
        let s = try sheet(d, id, on: Self.both)
        #expect(s.destinations.map(s.summary) == ["Updates the draft, which stays a draft", "Updates the public post"])
        #expect(s.actionTitle == "Update Posts" && !s.canSendLink)
        #expect(s.publish())
        #expect(d.publishing.jobs.map(\.status) == [nil, nil])
        await d.settle()
        #expect(status(FakeSites.ghostSite) == "draft" && status(FakeSites.microSite) == "published")
        #expect(text(FakeSites.ghostSite).contains("Two.") && text(FakeSites.microSite) == "Two.")

        d.edit(id, "Three.")
        let again = try sheet(d, id, on: Self.both), ghost = again.destinations[0], micro = again.destinations[1]
        again.setStatus(.published, for: ghost)
        #expect(again.summary(ghost) == "Makes the draft public" && again.actionTitle == "Publish Now")
        #expect(again.canSendLink && again.summary(micro) == "Updates the public post", "the whole note, as it was")
        again.sendsLink = true
        #expect(again.summary(micro) == "Updates the public post, with only a link and the first paragraph")
        again.setStatus(.draft, for: micro)
        #expect(again.summary(micro) == "Takes the public post back to a draft, with only a link and the first paragraph")
        again.setStatus(.draft, for: ghost)
        #expect(!again.canSendLink && again.summary(ghost) == "Updates the draft, which stays a draft")
    }

    @Test(arguments: both) func replacingLeavesAnUnpublishedPostUnpublished(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note("Why", "One.")
        try d.publish(id, to: site)
        await d.settle()
        setStatus(site, "draft")
        d.edit(id, "Two.")
        #expect(try sheet(d, id, on: [site]).publish())
        await d.settle()
        let job = try #require(d.publishing.jobs.first)
        #expect(job.problem == .changedThere && job.message?.contains("is a draft on") == true && job.message?.contains("leaves it a draft") == true)
        d.publishing.retry(job.id, replacing: true)
        await d.settle()
        #expect(status(site) == "draft" && text(site).contains("Two.") && d.posts(id).first?.status == .draft && d.publishing.jobs.isEmpty)
    }

    @Test func aScheduledPostStaysScheduled() async throws {
        let d = Device("mac", sites), id = d.note("Why", "One.")
        try d.publish(id, isDraft: true)
        await d.settle()
        setStatus(FakeSites.ghostSite, "scheduled")
        d.edit(id, "Two.")
        #expect(try sheet(d, id).publish())
        await d.settle()
        #expect(d.publishing.jobs.first?.message?.contains("is scheduled on") == true)
        d.publishing.retry(d.publishing.jobs[0].id, replacing: true)
        await d.settle()
        let p = try #require(d.posts(id).first)
        #expect(status(FakeSites.ghostSite) == "scheduled" && p.status == .scheduled && p.url == nil)
        let s = try sheet(d, id)
        #expect(s.summary(s.destinations[0]) == "Updates the scheduled post")
        s.setStatus(.published, for: s.destinations[0])
        #expect(s.summary(s.destinations[0]) == "Publishes the scheduled post now")
    }

    @Test func aScheduledPostThatsGoneIsNeverMadePublic() async throws {
        let d = Device("mac", sites), id = d.note("Why", "One.")
        try d.publish(id, isDraft: true)
        await d.settle()
        var p = try #require(d.posts(id).first)
        (p.status, p.changed) = (.scheduled, Date(timeIntervalSinceNow: 7200))
        try d.library.recordPublished([p], on: id)
        sites.deleteAll()
        #expect(try sheet(d, id).publish())
        await d.settle()
        #expect(d.publishing.jobs.first?.message?.contains("makes a new draft") == true)
        d.publishing.retry(d.publishing.jobs[0].id, replacing: true)
        await d.settle(2)
        #expect(status(FakeSites.ghostSite) == "draft" && d.posts(id).first?.status == .draft)
    }

    // MARK: What the sheet starts with

    @Test func theNotesOwnTagsAreOnlyOffered() async throws {
        let d = Device("mac", sites), id = d.note()
        _ = try d.library.store.perform(.set(["tags": .array(["divorce", "life"])]), on: .init(.note, id))
        d.library.reload()
        let s = try sheet(d, id)
        #expect(s.tags.isEmpty && s.suggestedTags == ["divorce", "life"])
        s.addTag("life")
        #expect(s.tags == "life" && s.suggestedTags == ["divorce"])
        #expect(s.publish())
        #expect(d.publishing.jobs.map(\.tags) == [["life"]])
    }

    @Test func postsWithDifferentTagsKeepTheirOwn() async throws {
        let d = Device("mac", sites), id = d.note()
        for (site, tags) in zip(Self.both, [["a"], ["b"]]) {
            try d.publishing.publish([PublishJob(note: id, site: site, title: "Why", body: "One.", tags: tags, date: d.time)])
            await d.settle()
        }
        let s = try sheet(d, id, on: Self.both)
        #expect(s.tagsDiffer && s.tags.isEmpty)
        #expect(s.publish())
        #expect(d.publishing.jobs.map(\.tags) == [nil, nil])
        for job in d.publishing.jobs { d.publishing.cancel(job.id) }
        s.tags = "c"
        #expect(s.publish() && d.publishing.jobs.map(\.tags) == [["c"], ["c"]])
    }

    /// Another Ghost site's address and excerpt aren't this one's.
    @Test func eachGhostSiteKeepsItsOwnAddressAndExcerpt() async throws {
        let one = FakeSites.ghostSite, two = PublishSite(kind: .ghost, name: "Other", address: URL(string: "https://other.example.com")!, key: one.key)
        let d = Device("mac", sites, blogs: [one, two]), id = d.note()
        let posts = zip([one, two], ["a", "b"]).map { site, name in
            var p = Publication(site: site.id, post: "post\(name)", status: .published, at: d.time)
            (p.slug, p.excerpt) = ("slug-\(name)", "About \(name)")
            return p
        }
        try d.library.recordPublished(posts, on: id)
        func jobs(_ s: PublishDraft) -> [PublishJob] {
            #expect(s.publish())
            defer { for job in d.publishing.jobs { d.publishing.cancel(job.id) } }
            return d.publishing.jobs
        }
        let both = try sheet(d, id, on: [one, two])
        #expect(both.slug.isEmpty && both.excerpt.isEmpty && both.slugsDiffer && both.excerptsDiffer)
        let untouched = jobs(both)
        #expect(untouched.map(\.post) == ["posta", "postb"] && untouched.allSatisfy { $0.slug == nil && $0.excerpt == nil })
        let second = try sheet(d, id, on: [two])
        #expect(second.slug == "slug-b" && second.excerpt == "About b" && !second.slugsDiffer, "shows the one it goes to")
        second.excerpt = ""
        #expect(jobs(second).map(\.excerpt) == [""], "taken out there")
        // Emptied for one, which says nothing about the other's, and isn't forgotten for that one.
        let grown = try sheet(d, id, on: [two])
        grown.excerpt = ""
        grown.toggle(one.id)
        #expect(grown.excerpt.isEmpty && grown.excerptPrompt == "None on Other. The rest keep their own")
        grown.excerpt = "x"
        grown.excerpt = ""
        #expect(jobs(grown).map(\.excerpt) == [nil, ""])
        let three = PublishSite(kind: .ghost, name: "Third", address: URL(string: "https://third.example.com")!, key: one.key), e = Device("ipad", sites, blogs: [two, three]), twin = e.note()
        try e.library.recordPublished([two, three].map { site in
            var p = Publication(site: site.id, post: "post\(site.name)", status: .published, at: e.time)
            p.excerpt = "The same"
            return p
        }, on: twin)
        let same = try sheet(e, twin, on: [two])
        same.excerpt = ""
        same.toggle(three.id)
        same.excerpt = "x"
        same.excerpt = ""
        #expect(same.publish() && Set(e.publishing.jobs.map { "\($0.siteName) \($0.excerpt ?? "keeps")" }) == ["Other ", "Third keeps"], "though they were the same")
        let back = try sheet(d, id, on: [two])
        back.excerpt = ""
        #expect(back.excerpt.isEmpty && back.excerptPrompt == "The first words")
        back.excerpt = "About b"
        back.toggle(one.id)
        #expect(back.excerptPrompt == "Each post keeps its own" && jobs(back).map(\.excerpt) == [nil, nil], "put back as it was")
        let moved = try sheet(d, id, on: [two])
        moved.slug = ""
        moved.toggle(one.id)
        moved.toggle(two.id)
        #expect(moved.slug == "slug-a", "the other's is shown")
        let address = try sheet(d, id, on: [two])
        address.slug = ""
        #expect(address.slug.isEmpty && address.slugPrompt == "Stays as it is" && jobs(address).map(\.slug) == [nil], "a post always has one")
        both.slug = "new"
        #expect(jobs(both).map(\.slug) == ["new", "new"], "said for both")
        both.slug = ""
        #expect(jobs(both).allSatisfy { $0.slug == nil })
    }

    @Test func actionTitlesSayWhatHappens() async throws {
        let d = Device("mac", sites), id = d.note(), s = try sheet(d, id)
        #expect(s.actionTitle == "Publish Now" && s.summary(s.destinations[1]) == "Not published there")
        s.setStatus(.draft, for: s.destinations[0])
        #expect(s.actionTitle == "Send as Draft" && s.summary(s.destinations[0]) == "New draft")
        #expect(s.publish())
        await d.settle()
        #expect(try sheet(d, id).actionTitle == "Update Post")
        #expect(try sheet(d, id, on: Self.both).actionTitle == "Publish Now", "one of them is new")
    }

    // MARK: HTML

    @Test func scriptsWaitForMe() async throws {
        let d = Device("mac", sites), id = d.note("Why", "Hi <b>there</b>."), defaults = UserDefaults(suiteName: UUID().uuidString)!
        func open() throws -> PublishDraft { try #require(PublishDraft(id, publishing: d.publishing, library: d.library, defaults: defaults)) }
        let plain = try #require(try open().checks.first { $0.id == "html" })
        #expect(plain.result == .warning && plain.detail?.contains("<b>") == true)
        #expect(try open().canPublish)

        d.edit(id, "Hi.\n\n<script>x()</script>")
        let s = try open()
        #expect(s.checks.first { $0.id == "html" }?.remedy == .allow && !s.canPublish)
        #expect(throws: Publishing.Refusal.activeHTML) { try d.publish(id) }
        s.allowActiveHTML()
        #expect(s.canPublish && s.checks.first { $0.id == "html" }?.result == .warning)
        #expect(try open().canPublish, "remembered for this text")

        // An agent adds to it: asked again, and said who.
        var r = try #require(try d.library.store.record(RecordRef(.note, id)))
        r.fields["body"] = "Hi.\n\n<script>x()</script>\n\n<script>y()</script>"
        (r.seq, r.updatedBy) = (9, .agent(agent: "Claude Code", session: "s"))
        try d.library.store.acknowledge(Dictionary(uniqueKeysWithValues: try d.library.store.pending().map { ($0.id, .applied(seq: 1)) }))
        try d.library.store.apply(PullResponse(records: [r], cursor: 9, more: false))
        d.library.reload()
        let after = try open()
        #expect(!after.canPublish && after.checks.first { $0.id == "html" }?.detail?.contains("Claude Code changed this text.") == true)
    }

    @Test func titlesAreCheckedToo() async throws {
        let d = Device("mac", sites), micro = FakeSites.microSite
        for (title, isOnlyMicro) in [("Why <script>x()</script>", false), ("`<img src=x onerror=x()>`", false), ("Why {{< youtube x >}}", true)] {
            let id = d.note(title, "Fine.")
            for site in [FakeSites.ghostSite, micro] where site == micro || !isOnlyMicro {
                let s = try sheet(d, id, on: [site])
                #expect(!s.canPublish && s.checks.first { $0.id == "html" }?.remedy == .allow, "\(title)")
                #expect(throws: Publishing.Refusal.activeHTML, "\(title)") { try d.publish(id, to: site) }
                s.allowActiveHTML()
                #expect(s.canPublish, "\(title)")
            }
        }
        for title in ["[x](bureau://note/1)", AttachmentLink.url(UUID()), "<a href='bureau:note/1'>x</a>"] {
            let id = d.note(title, "Fine.")
            #expect(try sheet(d, id).checks.contains { $0.id == "title" && $0.result == .blocked }, "\(title)")
            #expect(throws: Publishing.Refusal.leadsToBureau, "\(title)") { try d.publish(id) }
        }
        for title in ["Bureau: a review", "a < b, and <b> is bold", "On = off", "<https://a.example/online=1>", "The bureau:// scheme"] {
            #expect(try sheet(d, d.note(title, "Fine."), on: Self.both).canPublish, "\(title)")
        }
        // Allowed for that title, not for the next.
        let id = d.note("<script>x()</script>", "Fine."), s = try sheet(d, id)
        s.allowActiveHTML()
        d.library.saveNotes()
        _ = try d.library.store.perform(.set(["title": .string("<script>y()</script>")]), on: .init(.note, id))
        d.library.reload()
        s.useNewText()
        #expect(!s.canPublish)
        #expect(sites.requests.isEmpty)
    }

    /// It gets the Markdown and makes the page itself, by rules that aren't quite ours.
    @Test func whatMicroblogCouldMakeOfItIsChecked() async throws {
        let micro = FakeSites.microSite, d = Device("mac", sites), id = d.note("Why", "")
        for bad in ["a <img/onerror=x() src=y> b", "`<script>x()</script>`", "```\n<script>x()</script>\n```", "    <iframe src=x>", "\\[a](javascript:x)", "`[a](java&#115;cript:x)`", "\\<script>",
                    "`[a]: data:text/html,x`", "{{< youtube x >}}"] {
            d.edit(id, bad)
            #expect(PublishText.activeHTML(in: bad) == nil, "\(bad) is only words to Ghost")
            #expect(try sheet(d, id).canPublish, "\(bad)")
            let s = try sheet(d, id, on: [micro])
            #expect(s.checks.first { $0.id == "html" }?.remedy == .allow && !s.canPublish, "\(bad)")
            #expect(throws: Publishing.Refusal.activeHTML, "\(bad)") { try d.publish(id, to: micro) }
            s.allowActiveHTML()
            #expect(s.canPublish, "\(bad)")
        }
        for bad in ["`[x](bureau://note/1)`", "```\n<a href='bureau:note/1'>x</a>\n```", "\\<bureau://note/1>"] {
            d.edit(id, bad)
            #expect(try sheet(d, id).canPublish, "\(bad)")
            #expect(try !sheet(d, id, on: [micro]).canPublish, "\(bad)")
            #expect(throws: Publishing.Refusal.leadsToBureau, "\(bad)") { try d.publish(id, to: micro) }
        }
        for fine in ["The app opens `bureau://note/1` itself.", "the javascript: scheme", "on = off", "`a < b` and <b>on</b>, once = twice", "`Array<Int>`", "[a](https://a.example/?q=javascript)", "x<y, and one = 2, only = 1", "<https://a.example/online=1>",
                     "<img src=\"https://a.example/1.png\" alt=\"JavaScript: The Good Parts\">", "title = \"Data: 2026\""] {
            d.edit(id, fine)
            #expect(try sheet(d, id, on: [micro]).canPublish, "\(fine)")
        }
        // Allowing what Ghost gets doesn't allow what only Micro.blog may make something of.
        d.edit(id, "<style>p{}</style>\n\n`<script>x()</script>`")
        let first = try sheet(d, id)
        first.allowActiveHTML()
        #expect(first.canPublish)
        first.toggle(micro.id)
        first.sendsLink = false
        #expect(!first.canPublish && first.checks.contains { $0.id == "html" && $0.remedy == .allow && $0.detail?.contains("<style>") == true })
        // A link takes only the first paragraph, so the rest is no matter.
        d.edit(id, "Words.\n\n```\n<script>x()</script>\n```")
        let both = try sheet(d, id, on: Self.both)
        #expect(both.canPublish)
        both.sendsLink = false
        #expect(!both.canPublish)
        #expect(sites.requests.isEmpty)
    }

    // MARK: Notes that are gone, sites that are lost

    @Test(arguments: both) func aDeletedNoteIsntPostedUnasked(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note()
        sites.failNext(.unreachable)
        try d.publish(id, to: site)
        await d.settle()
        d.library.deleteNotes([id])
        await d.settle(3)
        let job = try #require(d.publishing.jobs.first)
        #expect(made(site) == 0 && job.problem == .noteDeleted && job.message == "The note was deleted.")
        d.launch()
        await d.settle(2)
        #expect(made(site) == 0)
        d.publishing.retry(job.id, replacing: true)
        await d.settle()
        #expect(made(site) == 1 && d.publishing.jobs.isEmpty)
    }

    /// Deleted for good on another device: not even a tombstone's text is left here.
    @Test func aPurgedNoteIsntPostedUnasked() async throws {
        let d = Device("mac", sites), id = d.note()
        sites.failNext(.unreachable)
        try d.publish(id)
        await d.settle()
        var r = try #require(try d.library.store.record(RecordRef(.note, id)))
        (r.fields, r.deleted, r.seq, r.clocks[Schema.purged]) = ([:], true, 9, HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: 0, node: "x"))
        try d.library.store.acknowledge(Dictionary(uniqueKeysWithValues: try d.library.store.pending().map { ($0.id, .applied(seq: 1)) }))
        try d.library.store.apply(PullResponse(records: [r], cursor: 9, more: false))
        d.library.reload()
        await d.settle(2)
        #expect(sites.ghostPosts.isEmpty && d.publishing.jobs.first?.problem == .noteDeleted)
        #expect(d.publishing.cancel(d.publishing.jobs[0].id) && d.publishing.jobs.isEmpty)
    }

    @Test(arguments: both) func aSiteThatFindsNothingHasntLostThePost(_ site: PublishSite) async throws {
        let d = Device("mac", sites), id = d.note("Why", "One.")
        try d.publish(id, to: site)
        await d.settle()
        let before = d.posts(id)
        sites.isLost = true
        d.edit(id, "Two.")
        try d.publish(id, to: site)
        await d.settle()
        #expect(d.publishing.jobs.first?.problem == .other && d.publishing.jobs.first?.message?.contains("at its address") == true)
        #expect(d.posts(id) == before, "nothing is told to the other devices")
        d.publishing.cancel(d.publishing.jobs[0].id)
        try d.publishing.makeDraft(before[0], of: d.library.snapshot.note(id)!)
        await d.settle()
        #expect(d.publishing.jobs.count == 1, "it isn't said to be a draft")
        sites.isLost = false
        d.publishing.retry(d.publishing.jobs[0].id)
        await d.settle()
        #expect(d.publishing.jobs.isEmpty && status(site) == "draft")
    }

    /// Micro.blog gave the post another address.
    @Test func publishingAgainNeverStandsBesideAMovedPost() async throws {
        let d = Device("mac", sites), id = d.note("Why", "One."), site = FakeSites.microSite
        try d.publish(id, to: site)
        await d.settle()
        sites.moveBlog(0, to: "https://example.micro.blog/moved.html")
        d.edit(id, "Two.")
        try d.publish(id, to: site)
        await d.settle()
        #expect(made(site) == 1 && text(site) == "Two." && d.publishing.jobs.isEmpty, "only its address was new")
        #expect(d.posts(id).first?.post == "https://example.micro.blog/moved.html")

        sites.moveBlog(0, to: "https://example.micro.blog/again.html")
        sites.editBlog(0, content: "Edited there.")
        d.edit(id, "Three.")
        try d.publish(id, to: site)
        await d.settle()
        #expect(d.publishing.jobs.first?.problem == .changedThere && text(site) == "Edited there.")
        d.publishing.retry(d.publishing.jobs[0].id, replacing: true)
        await d.settle()
        #expect(made(site) == 1 && text(site) == "Three." && d.publishing.jobs.isEmpty)
    }

    @Test func aPostSaidToBeGoneIsLookedForAgainBeforeANewOne() async throws {
        let d = Device("mac", sites), id = d.note("Why", "One."), site = FakeSites.microSite
        try d.publish(id, to: site)
        await d.settle()
        var p = try #require(d.posts(id).first)
        (p.status, p.changed) = (.gone, Date(timeIntervalSinceNow: 7200))
        try d.library.recordPublished([p], on: id)
        sites.moveBlog(0, to: "https://example.micro.blog/moved.html")
        #expect(d.posts(id).isEmpty)
        #expect(try sheet(d, id, on: [site]).publish())
        await d.settle(2)
        #expect(made(site) == 1 && d.publishing.jobs.first?.problem == .changedThere)
    }

    // MARK: The marker

    @Test func theMarkerSaysNothingAboutTheNote() async throws {
        let d = Device("mac", sites), id = d.note()
        try d.publish(id)
        await d.settle()
        let footer = try #require(sites.ghostPosts.first?["codeinjection_foot"] as? String)
        #expect(!footer.lowercased().contains(id.uuidString.lowercased()))
        let ids = footer.matches(of: /[0-9a-f]{8}-[0-9a-f]{4}-([0-9a-f])[0-9a-f]{3}-[0-9a-f]{4}-[0-9a-f]{12}/)
        #expect(ids.map { String($0.output.1) } == ["4", "4"], "random ones, with no time in them")
        #expect(d.posts(id).first?.mark?.uuidString.lowercased() == ids.first.map { String($0.output.0) })
        let mark = d.posts(id).first?.mark
        d.edit(id, "Two.")
        try d.publish(id)
        await d.settle()
        #expect(d.posts(id).first?.mark == mark && mark != nil)
    }

    @Test func aSiteThatDropsTheFooterIsKnownByTitleAndDate() async throws {
        sites.dropsFooters = true
        let d = Device("mac", sites), id = d.note("Why", "One.")
        sites.failNext(.lostReply, \.isMake)
        try d.publish(id)
        await d.settle()
        await d.settle(2)
        #expect(sites.ghostPosts.count == 1 && d.publishing.jobs.isEmpty)
        let p = try #require(d.posts(id).first)
        #expect(p.isUnmarked)
        let s = try sheet(d, id, on: [])
        #expect(s.summary(s.destinations[0]).contains("knows the post by its title and date"))
        // Another note with the same title is asked about, then made.
        let other = d.note("Why", "Something else.")
        try d.publish(other)
        await d.settle()
        #expect(sites.ghostPosts.count == 2 && d.publishing.jobs.isEmpty, "that one is known to be the first note's")
    }

    @Test func aPostMadeByHandIsAskedAbout() async throws {
        let d = Device("mac", sites), phone = Device("phone", sites), id = d.note("Why", "One."), hand = phone.note("Why", "By hand.")
        try phone.publish(hand)
        await phone.settle()
        sites.editGhost(0) { $0["codeinjection_foot"] = nil }
        try d.publish(id)
        await d.settle()
        let job = try #require(d.publishing.jobs.first)
        #expect(sites.ghostPosts.count == 1 && job.problem == .looksPosted && job.message?.contains("“Why”, which may be") == true)
        d.publishing.retry(job.id, replacing: true)
        await d.settle(2)
        #expect(sites.ghostPosts.count == 2 && d.publishing.jobs.isEmpty)
    }

    @Test func anUntitledPostKeepsItsFirstName() async throws {
        let d = Device("mac", sites), id = d.note("", "One.")
        try d.publish(id)
        await d.settle()
        let title = sites.ghostPosts[0]["title"] as? String
        d.time += 3 * 86400
        d.edit(id, "Two.")
        try d.publish(id)
        await d.settle()
        #expect(sites.ghostPosts[0]["title"] as? String == title && title?.isEmpty == false && text(FakeSites.ghostSite).contains("Two."))
    }

    // MARK: Problems

    @Test func waitsLongerEachTimeAndGoesWhenItCan() async throws {
        let d = Device("mac", sites), id = d.note()
        for _ in 0..<3 { sites.failNext(.unreachable) }
        try d.publish(id)
        var waits: [TimeInterval] = []
        for _ in 0..<3 {
            await d.settle()
            let job = try #require(d.publishing.jobs.first)
            #expect(job.message?.contains("Couldn’t reach My Site") == true)
            let next = try #require(job.nextTry)
            waits.append(next.timeIntervalSince(d.time))
            await d.settle()
            #expect(sites.ghostPosts.isEmpty, "not before its time")
            d.time = next
        }
        #expect(waits.map { $0.rounded() } == [15, 30, 60])
        await d.settle()
        #expect(sites.ghostPosts.count == 1)
    }

    @Test func aRefusedKeyWaitsForANewOne() async throws {
        let d = Device("mac", sites), id = d.note()
        sites.failNext(.status(401))
        try d.publish(id)
        await d.settle(3)
        let job = try #require(d.publishing.jobs.first)
        #expect(job.problem == .key && sites.ghostPosts.isEmpty)
        #expect(d.publishing.status(of: d.library.snapshot.note(id)!) == .problem(job))
        try d.publishing.add(FakeSites.ghostSite)
        await d.settle()
        #expect(sites.ghostPosts.count == 1)
    }

    @Test func aKeyThatMayNotSaysSo() async throws {
        let d = Device("mac", sites), id = d.note()
        sites.failNext(.status(403))
        try d.publish(id)
        await d.settle()
        #expect(d.publishing.jobs.first?.problem == .key && d.publishing.jobs.first?.message?.contains("doesn’t let it") == true)
    }

    @Test func aRevertSaysThatsWhatItIs() async throws {
        let d = Device("mac", sites), id = d.note()
        try d.publish(id)
        await d.settle()
        sites.failNext(.unreachable)
        try d.publishing.makeDraft(d.posts(id)[0], of: d.library.snapshot.note(id)!)
        #expect(d.publishing.jobs[0].words(isSending: false) == "Waiting to be made a draft on My Site")
    }

    @Test func removingASiteStopsItsPosts() async throws {
        let d = Device("mac", sites), id = d.note()
        sites.failNext(.unreachable)
        try d.publish(id)
        await d.settle()
        try d.publishing.remove(FakeSites.ghostSite)
        await d.settle(2)
        #expect(d.publishing.jobs.first?.problem == .noSite && sites.ghostPosts.isEmpty)
    }

    @Test func aLockedKeychainNeverLosesSites() throws {
        let d = Device("mac", sites)
        d.keeper.isLocked = true
        #expect(throws: (any Error).self) { try d.publishing.add(PublishSite(kind: .ghost, name: "New", address: URL(string: "https://new.example.com")!, key: "k")) }
        d.keeper.isLocked = false
        #expect(try d.keeper.load().sites.count == 2)
    }

    @Test func erasingTheCopyErasesTheOutbox() async throws {
        let d = Device("mac", sites), id = d.note()
        sites.failNext(.unreachable)
        try d.publish(id)
        await d.settle()
        d.publishing.detach(erase: true)
        #expect(!FileManager.default.fileExists(atPath: d.url.path))
        d.launch()
        #expect(d.publishing.jobs.isEmpty)
    }

    @Test func theOutboxOfACopyThatNeverOpenedIsErasedToo() async throws {
        let d = Device("mac", sites), id = d.note("Why", "Private words.")
        sites.failNext(.unreachable)
        try d.publish(id)
        await d.settle()
        d.publishing.detach(erase: false)
        let fresh = Publishing(keeper: d.keeper, session: sites.session, watchesNetwork: false)
        #expect(FileManager.default.fileExists(atPath: d.url.path))
        fresh.erase(d.url)
        #expect(!FileManager.default.fileExists(atPath: d.url.path))
    }

    @Test func erasingDuringARequestLeavesNothing() async throws {
        let d = Device("mac", sites), id = d.note(), url = d.url
        let started = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0)
        sites.failNext(.lostReply) { r in
            guard r.isMake else { return false }
            started.signal()
            _ = go.wait(timeout: .now() + 5)
            return true
        }
        try d.publish(id)
        await withCheckedContinuation { c in DispatchQueue.global().async { started.wait(); c.resume() } }
        d.publishing.detach(erase: true)
        go.signal()
        try await Task.sleep(for: .milliseconds(200))
        #expect(d.publishing.jobs.isEmpty && d.publishing.sending == nil)
        for suffix in ["", "-journal", "-wal", "-shm"] { #expect(!FileManager.default.fileExists(atPath: url.path + suffix)) }
    }

    /// One a newer Bureau wrote, say.
    @Test func aBlogThatCantBeReadDoesntLockTheOthers() throws {
        let good = try JSONSerialization.jsonObject(with: JSONEncoder().encode(FakeSites.ghostSite))
        let data = try JSONSerialization.data(withJSONObject: [good, ["kind": "mastodon", "token": "t"], 7])
        #expect(try SiteList(data: data) == SiteList([FakeSites.ghostSite], unreadable: 2))
        let saved = try #require(try SiteList.data([FakeSites.ghostSite, FakeSites.microSite], replacing: data))
        #expect(try SiteList(data: saved) == SiteList([FakeSites.ghostSite, FakeSites.microSite], unreadable: 2), "and isn't lost by saving")
        #expect(try SiteList.data([], replacing: nil) == nil)
        #expect(throws: SiteList.Failure.damaged) { try SiteList(data: Data("junk".utf8)) }
    }

    @Test func aDamagedListCanBeRemoved() throws {
        final class Damaged: SiteKeeping, @unchecked Sendable {
            var data: Data? = Data("junk".utf8)
            func load() throws -> SiteList { try data.map(SiteList.init) ?? SiteList([]) }
            func save(_ sites: [PublishSite]) throws { data = try SiteList.data(sites, replacing: data) }
            func removeAll() throws { data = nil }
        }
        let keeper = Damaged(), p = Publishing(keeper: keeper, session: sites.session, watchesNetwork: false)
        #expect(p.keepsBlogs && p.failure?.contains("Remove all blogs") == true)
        #expect(throws: (any Error).self) { try p.add(FakeSites.ghostSite) }
        try p.removeAllSites()
        #expect(!p.keepsBlogs && p.failure == nil)
        try p.add(FakeSites.ghostSite)
        #expect(p.sites == [FakeSites.ghostSite])
    }

    @Test func anAddressNeverKeepsAPassword() throws {
        let site = PublishSite(kind: .ghost, name: "x", address: URL(string: "https://me:secret@Blog.example.com")!, key: "k")
        #expect(site.id == "ghost:https://blog.example.com")
    }

    // MARK: Images

    /// The note's picture as an iPhone takes it: HEIC or JPEG, saying where it was.
    private func deviceWithPicture(_ type: UTType = .jpeg, body: (UUID) -> String = { "Look:\n\n![A \\[tabby\\] cat](\(AttachmentLink.url($0)))\n\nBye." }) async throws -> (Device, note: UUID, image: UUID) {
        let d = Device("mac", sites), id = d.note("Cat", "")
        let image = try await d.pictures.addImage(picture(80, 40, type, location: true), to: id, alt: "A cat").attachment.id
        d.edit(id, body(image))
        return (d, id, image)
    }

    private func sheet(_ d: Device, _ id: UUID, on chosen: [PublishSite] = [FakeSites.ghostSite]) throws -> PublishDraft {
        let s = try #require(PublishDraft(id, publishing: d.publishing, library: d.library, defaults: UserDefaults(suiteName: UUID().uuidString)!))
        for site in d.publishing.sites where s.chosen.contains(site.id) != chosen.contains(site) { s.toggle(site.id) }
        return s
    }

    private func ready(_ s: PublishDraft) async throws {
        for _ in 0..<500 where s.checks.contains(where: { $0.result == .working }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!s.checks.contains { $0.result == .working })
    }

    @Test(arguments: both, [UTType.jpeg, .heic]) func imagesGoWithoutWhereTheyWereTaken(_ site: PublishSite, _ type: UTType) async throws {
        let (d, id, _) = try await deviceWithPicture(type)
        let s = try sheet(d, id, on: [site])
        try await ready(s)
        #expect(s.checks.map(\.title) == ["The image goes with it"])
        #expect(s.publish())
        await d.settle()
        #expect(made(site) == 1 && d.publishing.jobs.isEmpty && sites.uploads.count == 1)
        let sent = try file(in: #require(sites.uploads.first))
        let source = try #require(CGImageSourceCreateWithData(sent as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        #expect(!ImagePreparation.hasLocation(source))
        #expect(sent.range(of: Data("Somewhere".utf8)) == nil)
        let host = site.kind == .ghost ? "https://blog.example.com/content/images/1.png" : "https://example.micro.blog/uploads/1.png"
        #expect(text(site).contains(host) && text(site).contains("tabby") && !text(site).lowercased().contains("bureau://"))
        #expect(d.posts(id).first?.images.values.map(\.absoluteString) == [host])
        #expect(d.publishing.status(of: d.library.snapshot.note(id)!) == .published(d.posts(id), isBehind: false))
    }

    /// What was added reads back as it was, and what's uploaded has nothing left of who took it, with what or when.
    @Test(arguments: [UTType.jpeg, .png, .gif, .webP, .heic]) func nothingButThePictureIsUploaded(_ type: UTType) async throws {
        let original = try telling(type), d = Device("mac", sites), id = d.note("Cat", "")
        for secret in secrets(type) { #expect(original.range(of: Data(secret.utf8)) != nil, "\(type) has \(secret) to begin with") }
        // As one that came from another device: exactly as it is.
        let image = try await d.pictures.addFile(original, name: "cat", mime: #require(type.preferredMIMEType), to: id).attachment.id
        d.edit(id, "![A cat](\(AttachmentLink.url(image)))")
        let s = try sheet(d, id)
        try await ready(s)
        #expect(s.publish())
        await d.settle()
        let sent = try file(in: #require(sites.uploads.first))
        #expect(try await d.pictures.data(for: image) == original, "the note's own stays as it was")

        for secret in secrets(type) + ["photoshop", "http://ns.adobe.com", "MPF"] { #expect(sent.range(of: Data(secret.utf8)) == nil, "\(type): \(secret)") }
        let before = try #require(CGImageSourceCreateWithData(original as CFData, nil)), after = try #require(CGImageSourceCreateWithData(sent as CFData, nil))
        #expect(CGImageSourceGetType(after) as String? == (type == .heic ? .jpeg : type).identifier)
        #expect(CGImageSourceGetCount(after) == CGImageSourceGetCount(before) && CGImageSourceGetStatus(after) == .statusComplete)
        #expect(ImagePreparation.dimensions(after)! == ImagePreparation.dimensions(before)!, "\(type) is the right way up")
        if type == .jpeg {
            // The thumbnail is a JPEG in the JPEG.
            let start = Data([0xFF, 0xD8, 0xFF])
            #expect(original.dropFirst(2).range(of: start) != nil && sent.dropFirst(2).range(of: start) == nil)
        }
        for i in 0..<CGImageSourceGetCount(after) {
            let p = try #require(CGImageSourceCopyPropertiesAtIndex(after, i, nil) as NSDictionary?)
            for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyMakerAppleDictionary, kCGImagePropertyExifAuxDictionary] { #expect(p[key] == nil, "\(type): \(key)") }
            #expect(Set((p[kCGImagePropertyTIFFDictionary] as? [String: Any] ?? [:]).keys).subtracting(["Orientation", "XResolution", "YResolution", "ResolutionUnit"]).isEmpty, "\(type)")
            #expect(Set((p[kCGImagePropertyExifDictionary] as? [String: Any] ?? [:]).keys).subtracting(["PixelXDimension", "PixelYDimension", "ColorSpace"]).isEmpty, "\(type)")
            let a = try #require(CGImageSourceCreateImageAtIndex(before, i, nil)), b = try #require(CGImageSourceCreateImageAtIndex(after, i, nil))
            if type != .gif { #expect(b.colorSpace?.name == CGColorSpace.displayP3 && a.colorSpace?.name == b.colorSpace?.name, "\(type) keeps its colours") }
            // Not compressed again: the very same pixels.
            if type != .heic { #expect(pixels(a) == pixels(b), "\(type) \(i)") }
        }
        if type == .gif {
            func delay(_ s: CGImageSource, _ i: Int) -> Double? { ((CGImageSourceCopyPropertiesAtIndex(s, i, nil) as NSDictionary?)?[kCGImagePropertyGIFDictionary] as? NSDictionary)?[kCGImagePropertyGIFDelayTime] as? Double }
            func loops(_ s: CGImageSource) -> Int? { ((CGImageSourceCopyProperties(s, nil) as NSDictionary?)?[kCGImagePropertyGIFDictionary] as? NSDictionary)?[kCGImagePropertyGIFLoopCount] as? Int }
            #expect(CGImageSourceGetCount(after) == 3 && (0..<3).allSatisfy { delay(after, $0) == delay(before, $0) && delay(after, $0) != nil })
            #expect(loops(after) == 4)
        }
        if type == .webP { #expect(CGImageSourceGetCount(after) == 2) }
    }

    private func secrets(_ type: UTType) -> [String] {
        switch type {
        case .gif: ["Secret comment", "Secret XMP", "Secret tail"]
        case .webP: ["Secret Camera", "Secret XMP", "Secret frame", "Secret tail"]
        case .png: ["Secret Camera", "Secret comment", "Secret XMP", "Secret tail"]
        case .heic: ["Secret Camera", "Secret Owner", "2001:02:03"]
        default: ["Secret Camera", "Secret Owner", "2001:02:03", "Secret City", "Secret comment", "Secret XMP", "Secret note", "Secret tail"]
        }
    }

    private func pixels(_ image: CGImage) -> Data {
        var out = Data(count: image.width * image.height * 4)
        out.withUnsafeMutableBytes {
            let c = CGContext(data: $0.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                              space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return out
    }

    /// A picture in Display P3 that says a lot about itself, in every place its type has for it.
    private func telling(_ type: UTType) throws -> Data {
        func little(_ n: Int) -> Data { Data([0, 8, 16, 24].map { UInt8(truncatingIfNeeded: n >> $0) }) }
        func big(_ n: Int) -> Data { Data(little(n).reversed()) }
        let xmp = Data("<x:xmpmeta xmlns:x='adobe:ns:meta/'>Secret XMP</x:xmpmeta>".utf8), tail = Data("Secret tail".utf8)
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        if type == .webP {
            // ImageIO can't write one, so by hand: two frames of one pixel.
            func chunk(_ name: String, _ body: Data) -> Data { Data(name.utf8) + little(body.count) + body + Data(count: body.count % 2) }
            let pixel = chunk("VP8L", Data([0x2F, 0, 0, 0, 0x10, 0x07, 0x10, 0x11, 0x11, 0x88, 0x88, 0xFE, 0x07]))
            let frame = chunk("ANMF", Data(count: 12) + Data([100, 0, 0, 0]) + pixel + chunk("NOTE", Data("Secret frame".utf8)))
            let exif = Data("MM\0*".utf8) + big(8) + Data([0, 1, 0x01, 0x0F, 0, 2]) + big(14) + big(26) + big(0) + Data("Secret Camera\0".utf8)
            let body = Data("WEBP".utf8) + chunk("VP8X", Data([0x20 | 0x08 | 0x04 | 0x02]) + Data(count: 9)) + chunk("ICCP", p3.copyICCData()! as Data) + chunk("ANIM", Data(count: 6))
                + frame + frame + chunk("EXIF", exif) + chunk("XMP ", xmp)
            return Data("RIFF".utf8) + little(body.count) + body + tail
        }
        let frames = type == .gif ? 3 : 1, out = NSMutableData(), destination = try #require(CGImageDestinationCreateWithData(out, type.identifier as CFString, frames, nil))
        if type == .gif { CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 4]] as CFDictionary) }
        for i in 0..<frames {
            let c = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.setFillColor(CGColor(colorSpace: p3, components: [1, 0.2, 0.1, 1])!)
            c.fill(CGRect(x: 20 * i, y: 0, width: 150, height: 90))
            CGImageDestinationAddImage(destination, c.makeImage()!, [
                kCGImagePropertyOrientation: type == .jpeg || type == .heic ? 6 : 1, kCGImageDestinationEmbedThumbnail: type == .jpeg,
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Secret Camera", kCGImagePropertyTIFFArtist: "Secret Owner"],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2001:02:03 04:05:06", kCGImagePropertyExifBodySerialNumber: "Secret Serial"],
                kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "Secret City"], kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2 + Double(i) / 10],
            ] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        var data = out as Data
        switch type {
        case .jpeg:
            func segment(_ marker: UInt8, _ body: Data) -> Data { Data([0xFF, marker]) + big(body.count + 2).suffix(2) + body }
            data.insert(contentsOf: segment(0xE1, Data("http://ns.adobe.com/xap/1.0/\0".utf8) + xmp) + segment(0xED, Data("Photoshop 3.0\0Secret note".utf8))
                + segment(0xE2, Data("MPF\0Secret note".utf8)) + segment(0xE5, Data("Secret note".utf8)) + segment(0xFE, Data("Secret comment".utf8)), at: 2)
            data += tail
        case .png:
            // Checksums aside: nobody looks at those of parts that don't matter.
            func chunk(_ name: String, _ body: Data) -> Data { big(body.count) + Data(name.utf8) + body + big(0) }
            data.insert(contentsOf: chunk("tEXt", Data("Comment\0Secret comment".utf8)) + chunk("iTXt", Data("XML:com.adobe.xmp\0\0\0\0\0".utf8) + xmp), at: 33)
            if data.range(of: Data("Secret Camera".utf8)) == nil { data.insert(contentsOf: chunk("tEXt", Data("Model\0Secret Camera".utf8)), at: 33) }
            data += tail
        case .gif:
            // Before the end: a comment, then XMP as Adobe puts it there, which isn't in blocks but ends as if it were.
            data.removeLast()
            data += Data([0x21, 0xFE, 14]) + Data("Secret comment".utf8) + Data([0, 0x21, 0xFF, 11]) + Data("XMP DataXMP".utf8) + xmp
            data += Data([1]) + Data((0...255).reversed().map { UInt8($0) }) + Data([0, 0x3B]) + tail
        default: break
        }
        return data
    }

    /// Every way up, through each way of cleaning one.
    @Test func webImagesStayTheRightWayUp() throws {
        for type in [UTType.jpeg, .png, .heic] {
            for turned in 1...8 {
                let original = picture(60, 30, type, location: true, orientation: turned), out = try WebImage.make(original)
                let before = try #require(CGImageSourceCreateWithData(original as CFData, nil)), after = try #require(CGImageSourceCreateWithData(out.data as CFData, nil))
                #expect(out.mime == (type == .png ? "image/png" : "image/jpeg") && !ImagePreparation.hasLocation(after))
                #expect(ImagePreparation.dimensions(after)! == ImagePreparation.dimensions(before)!, "\(type) \(turned)")
                let a = pixels(try #require(ImagePreparation.draw(before, side: 60))), b = pixels(try #require(ImagePreparation.draw(after, side: 60)))
                #expect(zip(a, b).allSatisfy { abs(Int($0) - Int($1)) < 40 }, "\(type) \(turned)")
            }
        }
        #expect(throws: (any Error).self) { try WebImage.make(Data("no".utf8)) }
    }

    /// A Mac's screenshot has the profile of its display, serial number and all.
    @Test func profilesDontSayWhichDisplay() throws {
        var profile = [UInt8](CGColorSpace(name: CGColorSpace.displayP3)!.copyICCData()! as Data)
        // One of its parts that isn't about colour becomes one that names the display.
        let tags = Int(profile[131]), cprt = try #require((0..<tags).first { profile[(132 + $0 * 12)...].starts(with: Array("cprt".utf8)) })
        let at = 132 + cprt * 12, start = Int(profile[at + 6]) << 8 + Int(profile[at + 7])
        profile.replaceSubrange(at..<(at + 4), with: Array("mmod".utf8))
        profile.replaceSubrange((start + 8)..<(start + 14), with: Array("SERIAL".utf8))
        let space = try #require(CGColorSpace(iccData: Data(profile) as CFData))
        for type in [UTType.jpeg, .png] {
            let c = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.setFillColor(CGColor(colorSpace: space, components: [1, 0, 0, 1])!)
            c.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            let file = NSMutableData(), destination = CGImageDestinationCreateWithData(file, type.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, c.makeImage()!, nil)
            #expect(CGImageDestinationFinalize(destination))
            var original = file as Data
            if type == .png {
                // ImageIO writes one of its own instead, so put this one in by hand. Its checksums needn't be right here.
                func big(_ n: Int) -> Data { Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: n >> $0) }) }
                original = try #require(ImageCleaning.png(original, orientation: 1))
                for name in ["iCCP", "cICP", "sRGB"] {
                    guard let at = original.range(of: Data(name.utf8))?.lowerBound else { continue }
                    original.removeSubrange((at - 4)..<(at + 8 + original[(at - 4)..<at].reduce(0) { $0 << 8 + Int($1) }))
                }
                let body = Data("Display\0\0".utf8) + Data([0x78, 0x9C]) + (try NSData(data: Data(profile)).compressed(using: .zlib) as Data) + big(0)
                original.insert(contentsOf: big(body.count) + Data("iCCP".utf8) + body + big(0), at: 33)
            } else { #expect(original.range(of: Data("SERIAL".utf8)) != nil) }
            let clean = try WebImage.make(original)
            #expect(clean.data != original && clean.mime == type.preferredMIMEType)
            let image = try #require(CGImageSourceCreateWithData(clean.data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            #expect(try [UInt8](#require(image.colorSpace?.copyICCData()) as Data) == ImageCleaning.withoutDisplay(profile), "\(type) keeps the rest of it")
            if type == .png { #expect(pixels(image) == pixels(c.makeImage()!)) }
        }
        #expect(Data(ImageCleaning.withoutDisplay(profile)).range(of: Data("SERIAL".utf8)) == nil)
        // One too long for one part of a JPEG, split where the number is.
        let long = profile + [UInt8](repeating: 0, count: 70_000), cut = start + 10
        var file = try #require(ImageCleaning.jpeg(picture(8, 8, .jpeg), orientation: 1))
        for (n, part) in [long[..<cut], long[cut..<(cut + 65_000)], long[(cut + 65_000)...]].enumerated().reversed() {
            let size = part.count + 16
            file.insert(contentsOf: [0xFF, 0xE2, UInt8(size >> 8), UInt8(size & 255)] + Array("ICC_PROFILE\0".utf8) + [UInt8(n + 1), 3] + part, at: 2)
        }
        let clean = try #require(ImageCleaning.jpeg(file, orientation: 1))
        #expect(clean.count > 70_000 && clean.range(of: Data("SER".utf8)) == nil && clean.range(of: Data("IAL".utf8)) == nil)
    }

    /// Cut short or scrambled, a file is drawn again or refused, and never brings the app down.
    @Test func oddFilesDontCrash() throws {
        #expect(ImageCleaning.webP(Data("RIFF\0\0\0\0WEBP".utf8), orientation: 1) == nil)
        for type in [UTType.jpeg, .png, .gif, .webP] {
            let whole = try telling(type)
            for n in stride(from: 0, to: whole.count, by: max(1, whole.count / 150)) {
                _ = try? WebImage.make(whole.prefix(n))
                var bent = whole
                bent[n] ^= 0xFF
                // Where a GIF's picture ends is up to one byte, so what follows can look like more of it.
                if let out = try? WebImage.make(bent), type != .gif { #expect(out.data.range(of: Data("Secret".utf8)) == nil, "\(type) \(n)") }
            }
        }
    }

    @Test(arguments: both) func picturesAreKeptAsTheyWereWhenPublishWasTapped(_ site: PublishSite) async throws {
        let (d, id, image) = try await deviceWithPicture()
        let s = try sheet(d, id, on: [site])
        try await ready(s)
        sites.failNext(.unreachable)
        #expect(s.publish())
        await d.settle()
        #expect(d.publishing.jobs.count == 1 && made(site) == 0)
        // The picture is taken out, its bytes are gone, and the app starts again.
        d.edit(id, "No cat.")
        try FileManager.default.removeItem(at: d.files)
        d.images = nil
        d.launch()
        await d.settle(3)
        #expect(made(site) == 1 && sites.uploads.count == 1 && d.publishing.jobs.isEmpty)
        #expect(text(site).contains("tabby") && !text(site).contains("bureau://"))
        #expect(d.posts(id).first?.images[image] != nil && d.posts(id).first?.isBehind(d.library.snapshot.note(id)!) == true)
        #expect(try d.outboxCount("image") == 0, "the copies go when the post is there")
    }

    @Test(arguments: both) func imagesAreUploadedOnceForRetriesAndUpdates(_ site: PublishSite) async throws {
        let (d, id, image) = try await deviceWithPicture()
        let s = try sheet(d, id, on: [site])
        try await ready(s)
        sites.failNext(.lostReply, \.isMake)
        #expect(s.publish())
        await d.settle()
        #expect(sites.uploads.count == 1)
        d.launch()
        await d.settle(3)
        #expect(made(site) == 1 && sites.uploads.count == 1 && d.publishing.jobs.isEmpty)
        d.edit(id, "New words.\n\n![A cat](\(AttachmentLink.url(image)))")
        let again = try sheet(d, id, on: [site])
        #expect(again.canPublish && again.publish(), "nothing to wait for: it's there already")
        await d.settle()
        #expect(made(site) == 1 && sites.uploads.count == 1 && text(site).contains("New words") && !text(site).contains("bureau://"))

        // Another device knows from the note.
        let phone = Device("phone", sites)
        try phone.pull(id, from: d)
        let n = phone.library.snapshot.note(id)!
        #expect(phone.publishing.uploads(of: n.id, to: site.id).keys.contains(image))
    }

    @Test func aPictureOnTheSiteIsRememberedEvenIfThePostIsCancelled() async throws {
        let (d, id, _) = try await deviceWithPicture()
        let s = try sheet(d, id)
        try await ready(s)
        sites.failNext(.status(422), \.isMake)
        #expect(s.publish())
        await d.settle()
        #expect(sites.uploads.count == 1 && sites.ghostPosts.isEmpty)
        #expect(d.publishing.cancel(d.publishing.jobs[0].id))
        #expect(try d.outboxCount("image") == 0)
        #expect(try sheet(d, id).publish())
        await d.settle(2)
        #expect(sites.ghostPosts.count == 1 && sites.uploads.count == 1)
    }

    @Test func aPictureThatCantBeHadIsSaidBeforeAnythingIsSent() async throws {
        let (d, id, _) = try await deviceWithPicture()
        try FileManager.default.removeItem(at: d.files)
        d.blobs.fail(URLError(.notConnectedToInternet))
        let s = try sheet(d, id, on: Self.both)
        try await ready(s)
        let check = try #require(s.checks.first { $0.id == "images" })
        #expect(check.result == .blocked && check.remedy == .tryAgain && !s.canPublish && !s.publish())
        #expect(throws: Publishing.Refusal.missingImage) { try d.publish(id) }
        #expect(d.publishing.jobs.isEmpty && sites.requests.isEmpty)
        // Only the link and the first words go to Micro.blog, but the whole note's site still needs it.
        #expect(!s.canPublish)
    }

    @Test func aBlogAddedWhileTheSheetIsOpenGetsThePicture() async throws {
        let d = Device("mac", sites, blogs: []), id = d.note("Cat", "")
        let image = try await d.pictures.addImage(picture(80, 40, .jpeg), to: id, alt: "A cat").attachment.id
        d.edit(id, "![A cat](\(AttachmentLink.url(image)))")
        let s = try sheet(d, id, on: [])
        try d.publishing.add(FakeSites.ghostSite)
        s.toggle(FakeSites.ghostSite.id)
        try await ready(s)
        #expect(s.publish())
        await d.settle()
        #expect(sites.uploads.count == 1 && sites.ghostPosts.count == 1)
    }

    @Test func aLinkTakesOnlyTheFirstParagraphsPictures() async throws {
        let (d, id, _) = try await deviceWithPicture()
        let s = try sheet(d, id, on: Self.both)
        try await ready(s)
        #expect(s.publish())
        await d.settle(3)
        #expect(sites.ghostPosts.count == 1 && sites.blogPosts.count == 1 && d.publishing.jobs.isEmpty)
        #expect(sites.uploads.count == 1 && !text(FakeSites.microSite).contains("bureau://"))
    }

    @Test func nothingThatOpensBureauGoesOut() async throws {
        let d = Device("mac", sites), id = d.note("Files", "")
        let file = try await d.pictures.addFile(Data("hello".utf8), name: "plan.pdf", mime: "application/pdf", to: id).attachment.id
        let gone = AttachmentLink.url(UUID())
        for body in ["[plan.pdf](\(AttachmentLink.url(file)))", "[P](\(AttachmentLink.url(file).uppercased()))", "![](\(gone))", "[x](bureau://note/1)", "[x](BUREAU://note/1)",
                     "[x][1]\n\n[1]: bureau://note/1", "<bureau://note/1>", "<a href='bureau://note/1'>x</a>", "<img src=\"\(gone)\">", "![](bureau://attachment/odd)",
                     "<a href='&#98;ureau://note/1'>x</a>", "[x](bureau&#58;//note/1)", "<img srcset='https://a.example/1.png 1x, bureau://note/1 2x'>",
                     "[x](bureau:note/1)", "<a href='bureau:note/1'>x</a>", "<a href=' Bureau&colon;note/1'>x</a>", "<img srcset='https://a.example/1.png 1x, bureau:note/1 2x'>",
                     "[a](example.com) then [x](bureau://note/1)", "[half](https://a.example then [x](bureau://note/1)", "![](a.png) <a href='bureau:note/1'>x</a>",
                     "<blockquote title='\n\n' cite='bureau://note/1'", "<div>\n<https:// href='bureau://note/1'>x\n</div>"] {
            d.edit(id, body)
            let s = try sheet(d, id)
            #expect(s.checks.contains { $0.result == .blocked } && !s.canPublish, "\(body)")
            #expect(throws: (any Error).self, "\(body)") { try d.publish(id) }
        }
        #expect(d.publishing.jobs.isEmpty && sites.requests.isEmpty)
        d.edit(id, "The app opens `bureau://note/1` itself.")
        #expect(try sheet(d, id).canPublish, "words about an address are only words")
        d.edit(id, "<img src=\"https://a.example/1.png\" alt=\"The Bureau: a review\">")
        #expect(try sheet(d, id).canPublish && sheet(d, id, on: [FakeSites.microSite]).canPublish, "so is a description")
        d.edit(id, "<a href=\"https://a.example/wiki/Bureau:_a_history\">x</a>")
        #expect(try sheet(d, id).canPublish && sheet(d, id, on: [FakeSites.microSite]).canPublish, "that's somewhere else")
        let photo = try await d.pictures.addImage(picture(8, 8, .png), to: id).attachment.id
        d.edit(id, "[photo](\(AttachmentLink.url(photo))) <a href='bureau://note/1'>x</a>")
        #expect(try sheet(d, id).checks.contains { $0.id == "bureau" && $0.result == .blocked }, "said, though another link is fine")
    }

    /// Typed as text or code rather than as a link, it's still an id that's no one else's business.
    @Test(arguments: both) func addressesOnlyTypedStayBehind(_ site: PublishSite) async throws {
        let d = Device("mac", sites), other = UUID(), url = RecordLink.url(other), id = d.note("Why \(url)", "")
        let photo = try await d.pictures.addImage(picture(8, 8, .png), to: id).markdown
        for isUpdate in [false, true] {
            d.edit(id, "First \(isUpdate), see \(url) now.\n\n\(photo)\n\n`\(url.uppercased())` ![A \(url) map](https://a.example/1.png)\n\n```\n\(url)\nbureau://attachment/odd\n```\n\n| a |\n|---|\n| \(url) |")
            #expect(throws: Publishing.Refusal.leadsToBureau) { try d.publish(id, to: site) }
            let s = try sheet(d, id, on: [site])
            try await ready(s)
            #expect(s.checks.first { $0.id == "addresses" }?.result == .warning && s.canPublish)
            #expect(s.publish())
            await d.settle(2)
            let post = site.kind == .ghost ? sites.ghostPosts.map { "\($0)" } : sites.blogPosts.map { "\($0)" }
            #expect(post.count == 1 && text(site).contains("First \(isUpdate), see now.") && text(site).contains("map"))
            #expect(!["bureau://", other.uuidString].contains { post[0].range(of: $0, options: .caseInsensitive) != nil }, "\(post)")
            let note = try #require(d.library.snapshot.note(id))
            #expect(d.publishing.status(of: note) == .published(note.published, isBehind: false), "the note is what was sent")
        }
        #expect(sites.uploads.count == 1)
    }

    /// It holds a key, so nothing goes until it's gone from the note.
    @Test func aSetupLinkStopsEverything() async throws {
        let d = Device("mac", sites), key = "connect?u=https://a.example&k=secret&t=token"
        let fine = try sheet(d, d.note()), id = d.note("Why", "")
        #expect(fine.canPublish)
        for link in ["bureau://\(key)", "`BUREAU://\(key)`", "```\nbureau://\(key)\n```", "[x](bureau://\(key))", "bureau&#58;//\(key)", "bureau:\\/\\/\(key)", "<!-- bureau://\(key) -->"] {
            d.edit(id, "First.\n\n" + link)
            for site in Self.both {
                let s = try sheet(d, id, on: [site])
                #expect(s.checks.first { $0.id == "key" }?.result == .blocked && !s.canPublish, "\(link)")
                #expect(throws: Publishing.Refusal.setupLink, "\(link)") { try d.publish(id, to: site) }
            }
            let titled = d.note(link.replacingOccurrences(of: "\n", with: " "), "Fine.")
            #expect(try sheet(d, titled).checks.contains { $0.id == "key" } && !sheet(d, titled).canPublish, "\(link)")
            #expect(throws: Publishing.Refusal.setupLink, "\(link)") { try d.publish(titled) }
        }
        #expect(d.publishing.jobs.isEmpty && sites.requests.isEmpty)
    }

    /// One that was waiting when a version of Bureau that let them through was updated.
    @Test func aWaitingPostWithAnAddressStops() async throws {
        let d = Device("mac", sites), id = d.note()
        try OutboxStore(url: d.url).save([PublishJob(note: id, site: FakeSites.ghostSite, title: "Why", body: "`\(RecordLink.url(UUID()))`", date: d.time)])
        d.launch()
        await d.settle(3)
        #expect(sites.requests.isEmpty && d.publishing.jobs.map(\.problem) == [.other])
    }

    @Test func whatIsTypedInTheSheetIsCheckedToo() async throws {
        let d = Device("mac", sites), id = d.note(), url = RecordLink.url(UUID())
        for change in [{ $0.excerpt = "See \(url)" }, { $0.slug = url }, { $0.tags = "life, \(url)" }, { $0.tags = AttachmentLink.url(UUID()) }] as [(PublishDraft) -> Void] {
            let s = try sheet(d, id)
            change(s)
            #expect(s.checks.contains { $0.id == "fields" && $0.result == .blocked } && !s.canPublish)
        }
        for change in [{ $0.excerpt = "See \(url)" }, { $0.slug = url }, { $0.tags = ["life", url] }, { $0.title = url }, { $0.body = "`bureau&#58;//show?id=1`" }] as [(inout PublishJob) -> Void] {
            var job = PublishJob(note: id, site: FakeSites.ghostSite, title: "Why", body: "Words.", date: d.time)
            change(&job)
            #expect(throws: Publishing.Refusal.leadsToBureau) { try d.publishing.publish([job]) }
        }
        for body in ["`bureau&#58;//show?id=1`", "bureau\\://show?id=1"] {
            #expect(try sheet(d, d.note("Why", body)).checks.contains { $0.id == "bureau" && $0.result == .blocked }, "\(body)")
        }
        #expect(try sheet(d, d.note("", url)).checks.contains { $0.id == "empty" }, "nothing would be left")
        #expect(d.publishing.jobs.isEmpty && sites.requests.isEmpty)
    }

    private func file(in upload: FakeSites.Request) throws -> Data {
        let start = try #require(upload.body.range(of: Data("filename=".utf8))), head = try #require(upload.body.range(of: Data("\r\n\r\n".utf8), in: start.upperBound..<upload.body.endIndex))
        let end = try #require(upload.body.range(of: Data("\r\n--".utf8), options: .backwards, in: head.upperBound..<upload.body.endIndex - 4))
        // The last boundary ends the body; the one before the purpose field, if any, ends the file.
        let first = upload.body.range(of: Data("\r\n--".utf8), in: head.upperBound..<upload.body.endIndex) ?? end
        return upload.body[head.upperBound..<first.lowerBound]
    }

    // MARK: Setting up

    @Test func addingASiteChecksItsKey() async throws {
        let site = try await SiteSetup.ghost(address: "blog.example.com/ghost/", key: FakeSites.ghostSite.key, session: sites.session)
        #expect(site == FakeSites.ghostSite)
        sites.failNext(.status(401))
        await #expect(throws: (any Error).self) { try await SiteSetup.ghost(address: "blog.example.com", key: FakeSites.ghostSite.key, session: sites.session) }
        let blogs = try await SiteSetup.blogs(token: "token", session: sites.session), blog = try #require(blogs.first)
        #expect(try SiteSetup.microblog(blog, token: " token\n") == FakeSites.microSite)
        #expect("\(FakeSites.microSite) \(String(reflecting: FakeSites.microSite))".contains("token") == false)
    }
}

@Suite struct ChecksTests {
    private func run(_ body: String, kind: PublishAttachment = .image) -> [String: PublishCheck] {
        Dictionary(uniqueKeysWithValues: PublishChecks.run(title: "T", body: body) { _ in kind }.map { ($0.id, $0) })
    }

    @Test func saysNothingAboutWhatIsntThere() { #expect(run("Just words.").isEmpty) }

    @Test func tables() {
        #expect(run("| a | b |\n|---|:-:|\n| 1 | x \\| y |\n")["tables"] == PublishCheck(id: "tables", title: "The table converts cleanly", result: .passed))
        #expect(run("| a | b |\n| 1 | 2 |")["tables"]?.result == .warning, "no dashes")
        #expect(run("| a | b |\n|---|\n| 1 | 2 |")["tables"]?.result == .warning, "columns don't match")
        #expect(run("| a | b |\n|---|---|\n| 1 | 2 | 3 |")["tables"]?.detail?.contains("row 1") == true)
        #expect(run("```\n| a | b |\n| 1 | 2 |\n```")["tables"] == nil, "code")
    }

    @Test func links() {
        #expect(run("[a](https://example.com) and [b](mailto:me@example.com)")["links"]?.result == .passed)
        for bad in ["[a](example.com)", "[a]()", "[a](https://exa mple.com)", "[a](javascript:x)"] { #expect(run(bad)["links"]?.result == .warning, "\(bad)") }
    }

    @Test func imagesAndFiles() {
        let own = "![](bureau://attachment/\(UUID().uuidString))"
        #expect(run(own).isEmpty, "how it's getting on is said apart")
        #expect(run(own, kind: .missing)["missing"]?.result == .blocked)
        #expect(run("[plan.pdf](bureau://attachment/\(UUID().uuidString.lowercased()))", kind: .file)["files"]?.detail == "Take out “plan.pdf” to publish the rest.")
        #expect(run("![](bureau://attachment/odd)")["missing"]?.result == .blocked)
        #expect(run("[a](bureau://note/1)")["links"]?.result == .blocked)
        #expect(run("[b](example.com) [half](https://c.example [a](bureau://note/1)")["links"]?.detail?.contains("“a”") == true, "before anything that's only a warning")
        #expect(run("![](https://example.com/a.png)").isEmpty)
        #expect(run("![](a.png)")["strays"]?.result == .warning)
        #expect(PublishChecks.images([]).isEmpty)
        #expect(PublishChecks.images([.ready, .loading]).map(\.result) == [.working])
        #expect(PublishChecks.images([.loading, .failed("Why.")]).map(\.detail) == ["Why."])
        #expect(PublishChecks.images([.ready, .ready]).map(\.title) == ["The images go with it"])
    }

    @Test func whatCanRunIsFound() {
        for bad in ["<script>x</script>", "a <iframe src=x></iframe>", "<img src=x onerror=x()>", "<img src=x\nonerror=x()>", "<div>\n<img/onload=x() src=y>\n</div>", "<a title='>' onclick='x()'>b</a>", "[a](javascript:x)", "[a](JaVaScRiPt:x)",
                    "<a href='java&#115;cript:x'>b</a>", "<a href='java&#x73;cript&colon;x'>b</a>", "<a href=\"jav\tascript:x\">b</a>", "![a](javascript:x)", "<javascript:x>", "[a][1]\n\n[1]: javascript:x",
                    "<div srcdoc='x'></div>", "<SCRIPT SRC=//x></SCRIPT>", "<svg><script>x</script></svg>", "<object data=x></object>", "<div x=\"\n\nand <b title='\" onclick=x() '>b</b>", "<a href='data:text/html,x'>b</a>", "<a href='data:application/xhtml+xml,x'>b</a>",
                    "<style>p{}</style>", "<button formaction='https://x.example'>b</button>",
                    "<svg><a xlink:href='https://x.example'>b</a></svg>", "a <math><mi>x</mi></math>", "<details open title='\n\n' ontoggle='x()' x='a'",
                    "<img srcset='https://a.example/1.png 1x, data:image/svg+xml,x 2x'>",
                    "<div>\n<https:// tabindex=0 autofocus onfocus=x()>\n</div>", "<div>\n<https://tabindex/autofocus/onfocus=x()>\n</div>", "<div>\n<HTTP://a onclick='x()'>b\n</div>"] {
            #expect(PublishText.Raw(bad).active != nil || !bad.contains("//"), "\(bad)")
            #expect(PublishText.activeHTML(in: bad) != nil, "\(bad)")
            #expect(PublishChecks.HTML(bad).checks(isAllowed: false, agent: nil).map(\.result) == [.blocked], "\(bad)")
        }
        for fine in ["`<script>`", "```\n<script>x</script>\n```", "on = off", "the javascript: scheme", "<b>on</b>", "<img src=\"a.png\" alt=\"one = two\">", "<p class=\"on\">a</p>", "<https://a.example/onclick=x>", "<div>\n<https://a.example/b=c>\n</div>", "![a](data:image/png;base64,AA)"] {
            #expect(PublishText.activeHTML(in: fine) == nil, "\(fine)")
        }
        #expect(PublishChecks.HTML("<b>x</b>").checks(isAllowed: false, agent: "Claude Code").first?.detail == "“<b>” goes out as it is, not as words. Claude Code changed this text.")
        #expect(PublishChecks.HTML("words").checks(isAllowed: false, agent: "Claude Code").isEmpty)
    }

    /// Every "<" could be a tag that runs to the end of the text.
    @Test(.timeLimit(.minutes(1))) func longTextsAreReadOnce() {
        for piece in ["if a <b then c, \n", "<a \"", "<a b='", "<a<a", "`Array<Int>` [a](https://a.example)\n\n"] {
            let text = String(repeating: piece, count: 8000)
            #expect(PublishText.Raw(text).active == nil && PublishText.activeHTML(in: text) == nil)
            #expect(PublishText.Raw(text + "<b ' \" onclick=x() >").active != nil, "\(piece)")
        }
    }

    @Test func agentEdits() {
        #expect(PublishChecks.review(unreviewed: 0, conflicts: 0).isEmpty)
        #expect(PublishChecks.review(unreviewed: 1, conflicts: 0) == [PublishCheck(id: "edits", title: "1 edit by an agent to review", result: .warning, remedy: .showHistory)])
        #expect(PublishChecks.review(unreviewed: 2, conflicts: 1).map(\.title) == ["2 edits by an agent to review", "Changed in two places"])
        #expect(PublishChecks.review(unreviewed: 2, conflicts: 1).allSatisfy { $0.result == .warning })
    }

    @Test func firstParagraphs() {
        #expect(PublishText.firstParagraph("# Title\n\n> quote\n\n- list\n\nThe *one*,\nstill it.\n\nNext") == "The *one*,\nstill it.")
        #expect(PublishText.firstParagraph("```\ncode\n```\nAfter") == "After")
        #expect(PublishText.firstParagraph("| a |\n|---|") == "")
        #expect(PublishText.link(to: URL(string: "https://a.example")!, title: "A [b]", body: "") == "[A \\[b\\]](https://a.example)")
        #expect(PublishText.Raw(PublishText.link(to: URL(string: "https://a.example")!, title: "A {{% youtube x %}} {{< b >}}", body: "")).active == nil)
        #expect(PublishText.activeHTML(in: PublishText.link(to: URL(string: "https://a.example")!, title: "A\n\n<script>x</script>", body: "")) == nil)
    }
}
