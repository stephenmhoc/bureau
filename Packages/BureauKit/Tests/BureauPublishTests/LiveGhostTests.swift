import BureauCore
import Foundation
import GhostKit
import ImageIO
import Testing
@testable import BureauKit
@testable import BureauPublish

private let liveSite: PublishSite? = {
    let env = ProcessInfo.processInfo.environment
    guard let url = env["BUREAU_TEST_GHOST_URL"].flatMap(URL.init(string:)), url.host() == "localhost", let key = env["BUREAU_TEST_GHOST_KEY"] else { return nil }
    return PublishSite(kind: .ghost, name: "Check", address: url, key: key)
}()

/// Against a real, throwaway Ghost on this machine: what the fake one can't prove, such as whether Ghost keeps the footer and
/// lists it. Runs only with BUREAU_TEST_GHOST_URL and BUREAU_TEST_GHOST_KEY set, and only on localhost. For one, run the
/// `ghost:6-alpine` image with NODE_ENV=development and SQLite, and give it a custom integration for its Admin API key.
@MainActor
@Suite(.enabled(if: liveSite != nil), .serialized)
struct LiveGhostTests {
    private let site = liveSite!

    private func device(_ sites: FakeSites = .init(passingThrough: true)) -> Device { Device("mac", sites, blogs: [site]) }
    private func posts(_ title: String) async throws -> [GhostPost] {
        try await GhostClient(baseURL: site.address, credentials: GhostCredentials(apiKey: site.key)).recentPosts(limit: 100).filter { $0.title == title }
    }

    @Test func aPostsWholeLife() async throws {
        let d = device(), title = "Life \(UUID())", id = d.note(title, "One.\n\n| a | b |\n|---|---|\n| 1 | 2 |")
        var job = PublishJob(note: id, site: site, title: title, body: "One.\n\n| a | b |\n|---|---|\n| 1 | 2 |", tags: ["check"], date: d.time)
        (job.slug, job.excerpt) = ("life-\(UUID().uuidString.prefix(8).lowercased())", "Short.")
        try d.publishing.publish([job])
        await d.settle()
        let made = try #require(d.posts(id).first)
        #expect(made.status == .published && made.slug == job.slug && made.excerpt == "Short." && d.publishing.jobs.isEmpty)
        let page = try await String(decoding: URLSession.shared.data(from: #require(made.url)).0, as: UTF8.self)
        #expect(page.contains("<table>") && page.contains("Short."))

        try d.library.store.editNote(.init(.note, id), body: "Two.")
        d.library.reload()
        try d.publish(id, to: site)
        await d.settle()
        #expect(d.publishing.jobs.isEmpty && d.posts(id).first?.isBehind(d.library.snapshot.note(id)!) == false)
        #expect(d.posts(id).first?.slug == job.slug, "the address stays")

        try d.publishing.makeDraft(d.posts(id)[0], of: d.library.snapshot.note(id)!)
        await d.settle()
        #expect(d.posts(id).first?.status == .draft && d.publishing.jobs.isEmpty)
        let there = try await posts(title)
        #expect(there.count == 1 && there.first?.status == .draft)
    }

    @Test func lostRepliesNeverPostTwice() async throws {
        let sites = FakeSites(passingThrough: true), d = device(sites), title = "Lost \(UUID())", id = d.note(title, "One.")
        sites.failNext(.lostReply, \.isMake)
        try d.publish(id, to: site)
        await d.settle()
        #expect(d.publishing.jobs.first?.mayHaveLanded == true)
        #expect(try await posts(title).count == 1)
        d.launch()
        await d.settle(2)
        #expect(try await posts(title).count == 1)
        #expect(d.publishing.jobs.isEmpty && d.posts(id).first?.status == .published)

        try d.library.store.editNote(.init(.note, id), body: "Two.")
        d.library.reload()
        sites.failNext(.lostReply) { $0.method == "PUT" }
        try d.publish(id, to: site)
        await d.settle(2)
        #expect(d.publishing.jobs.isEmpty, "a lost answer to an update isn't a conflict")
        #expect(d.posts(id).first?.isBehind(d.library.snapshot.note(id)!) == false)
    }

    @Test func anotherDeviceFindsThePost() async throws {
        let mac = device(), phone = Device("phone", .init(passingThrough: true), blogs: [site])
        let title = "Two \(UUID())", id = mac.note(title, "One.")
        try phone.pull(id, from: mac)
        try mac.publish(id, to: site)
        await mac.settle()
        try phone.publish(id, to: site)
        await phone.settle()
        #expect(phone.publishing.jobs.first?.problem == .looksPosted, "by its title: the publish id hasn't synced")
        #expect(try await posts(title).count == 1)
        phone.publishing.updateLookalike(phone.publishing.jobs[0].id)
        await phone.settle(2)
        #expect(phone.publishing.jobs.isEmpty)
        #expect(try await posts(title).count == 1)
    }

    @Test func imagesAreServedWithoutWhereTheyWereTaken() async throws {
        let d = device(), title = "Cat \(UUID())", id = d.note(title, "")
        let image = try await d.pictures.addImage(picture(80, 40, .heic, location: true), to: id, alt: "A cat").attachment.id
        d.edit(id, "Look:\n\n![A cat](\(AttachmentLink.url(image)))\n\nHe said \"hi\" -- twice.")
        let draft = try #require(PublishDraft(id, publishing: d.publishing, library: d.library, defaults: UserDefaults(suiteName: UUID().uuidString)!))
        for _ in 0..<500 where !draft.canPublish { try await Task.sleep(for: .milliseconds(10)) }
        #expect(draft.publish())
        await d.settle()
        let made = try #require(d.posts(id).first), url = try #require(made.images[image])
        #expect(!made.isUnmarked && d.publishing.jobs.isEmpty)
        let page = try await String(decoding: URLSession.shared.data(from: #require(made.url)).0, as: UTF8.self)
        #expect(page.contains(url.lastPathComponent) && page.contains("A cat") && !page.contains("bureau://attachment"))
        #expect(!page.contains(id.uuidString.lowercased()), "the page says nothing about the note")
        let served = try await URLSession.shared.data(from: url).0, source = try #require(CGImageSourceCreateWithData(served as CFData, nil))
        #expect(!ImagePreparation.hasLocation(source))
        d.edit(id, "Again.\n\n![A cat](\(AttachmentLink.url(image)))")
        try d.publish(id, to: site)
        await d.settle()
        #expect(d.posts(id).first?.images[image] == url && d.publishing.jobs.isEmpty)
    }

    @Test func aScheduledPostStaysScheduledAndADeletedOneIsKnownToBe() async throws {
        let d = device(), title = "Later \(UUID())", id = d.note(title, "One.")
        try d.publish(id, to: site, isDraft: true)
        await d.settle()
        let client = GhostClient(baseURL: site.address, credentials: try GhostCredentials(apiKey: site.key)), made = try #require(d.posts(id).first)
        #expect(try await client.lists(id: made.post), "a draft is listed too")
        var later = OutgoingPost(title: title, html: "<p>One.</p>", status: .scheduled, tags: [], publishedAt: Date(timeIntervalSinceNow: 86400))
        later.footer = try await client.post(id: made.post).codeinjectionFoot
        _ = try await client.updatePost(id: made.post, updatedAt: try await client.post(id: made.post).updatedAt, later)
        d.edit(id, "Two.")
        try d.publish(id, to: site)
        d.publishing.retry(d.publishing.jobs[0].id, replacing: true)
        await d.settle()
        #expect(d.posts(id).first?.status == .scheduled && d.publishing.jobs.isEmpty)
        #expect(try await client.post(id: made.post).status == .scheduled)

        try await client.deletePost(id: made.post)
        d.edit(id, "Three.")
        try d.publish(id, to: site)
        await d.settle()
        #expect(d.publishing.jobs.first?.problem == .gone)
    }
}
