import Foundation
import GhostKit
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
        #expect(phone.publishing.jobs.first?.problem == .postedElsewhere)
        #expect(try await posts(title).count == 1)
    }
}
