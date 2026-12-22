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
        var job = PublishJob(note: note, site: site, title: n.title, body: n.body, isDraft: isDraft, date: time)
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
        try phone.publish(id)
        await phone.settle()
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
        try d.library.store.editNote(RecordRef(.note, id), body: "Two.")
        d.library.reload()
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
        #expect(job.problem == .postedElsewhere)
        #expect(phone.posts(id).first?.post == mac.posts(id).first?.post, "it knows the post now")
        phone.publishing.retry(job.id, replacing: true)
        await phone.settle(2)
        #expect(sites.ghostPosts.count == 1 && phone.publishing.jobs.isEmpty)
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
        #expect(sheet.destinations.map(sheet.summary) == ["Public post", "Link and first paragraph"])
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
        #expect(try d.keeper.load().count == 2)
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

    /// The last line of defence, whoever supplies the picture.
    @Test func webImagesDropAPlaceStillInThePicture() throws {
        for type in [UTType.jpeg, .png, .heic] {
            let source = picture(60, 30, type, location: true, orientation: 6)
            let out = try WebImage.make(source), read = try #require(CGImageSourceCreateWithData(out.data as CFData, nil))
            #expect(["image/jpeg", "image/png"].contains(out.mime) && !ImagePreparation.hasLocation(read), "\(type)")
            let size = try #require(ImagePreparation.dimensions(read)), before = try #require(ImagePreparation.dimensions(CGImageSourceCreateWithData(source as CFData, nil)!))
            #expect(size == before, "\(type) is still the right way up")
        }
        let plain = picture(60, 30, .png)
        #expect(try WebImage.make(plain) == WebImage(data: plain, mime: "image/png"))
        #expect(throws: (any Error).self) { try WebImage.make(Data("no".utf8)) }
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
                     "[x][1]\n\n[1]: bureau://note/1", "<bureau://note/1>", "<a href='bureau://note/1'>x</a>", "<img src=\"\(gone)\">", "![](bureau://attachment/odd)"] {
            d.edit(id, body)
            let s = try sheet(d, id)
            #expect(s.checks.contains { $0.result == .blocked } && !s.canPublish, "\(body)")
            #expect(throws: (any Error).self, "\(body)") { try d.publish(id) }
        }
        #expect(d.publishing.jobs.isEmpty && sites.requests.isEmpty)
        d.edit(id, "The app opens `bureau://note/1` itself.")
        #expect(try sheet(d, id).canPublish, "words about an address are only words")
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
        #expect(run("![](https://example.com/a.png)").isEmpty)
        #expect(run("![](a.png)")["strays"]?.result == .warning)
        #expect(PublishChecks.images([]).isEmpty)
        #expect(PublishChecks.images([.ready, .loading]).map(\.result) == [.working])
        #expect(PublishChecks.images([.loading, .failed("Why.")]).map(\.detail) == ["Why."])
        #expect(PublishChecks.images([.ready, .ready]).map(\.title) == ["The images go with it"])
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
    }
}
