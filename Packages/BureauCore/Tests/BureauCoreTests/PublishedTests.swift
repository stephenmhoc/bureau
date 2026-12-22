import Foundation
import Testing
@testable import BureauCore

/// A note's `published` field: what it may hold, and that it's only ever written by my devices.
@Suite struct PublishedTests {
    private let post: [String: Value] = ["site": "ghost:https://blog.example.com", "post": "6ae4", "status": "published",
                                         "at": "2026-12-21T10:00:00Z", "changed": "2026-12-21T10:00:00.250Z",
                                         "url": "https://blog.example.com/why/", "tags": .array(["life"]), "fromTheFuture": 3]

    private func problem(_ items: Value) -> String? { Schema.check(items, against: Schema.spec(.note, Schema.published)!) }
    private func with(_ key: String, _ value: Value?) -> Value { var p = post; p[key] = value; return .array([.object(p)]) }

    @Test func acceptsPostsAndClearing() {
        #expect(problem(.array([.object(post)])) == nil)
        #expect(problem(.array([])) == nil)
        #expect(problem(.null) == nil)
        #expect(problem(with("url", nil)) == nil)
        #expect(problem(with("status", "scheduled")) == nil)
        #expect(problem(with("site", "microblog:https://example.micro.blog/")) == nil)
    }

    @Test func imagesAreWebAddresses() {
        let id = UUID().uuidString.lowercased()
        #expect(problem(with("images", .object([id: "https://blog.example.com/a.png"]))) == nil)
        #expect(problem(with("images", .object([:]))) == nil)
        for bad: Value in [.object([id: .string("bureau://attachment/\(id)")]), .object(["a": "https://blog.example.com/a.png"]), .object([id: 3]), .array([]), "x"] { #expect(problem(with("images", bad)) != nil) }
    }

    @Test func refusesWhatIsntAPost() {
        #expect(problem("yes") != nil)
        #expect(problem(.array(["https://blog.example.com"])) != nil)
        #expect(problem(.array([.object(post), .object(post)])) == "published names a site twice")
        for key in ["site", "post", "status", "at", "changed"] { #expect(problem(with(key, nil)) != nil, "\(key)") }
        #expect(problem(with("status", "live")) != nil)
        #expect(problem(with("at", "yesterday")) != nil)
        #expect(problem(with("url", "javascript:alert(1)")) != nil)
        #expect(problem(with("site", "blog")) != nil)
        #expect(problem(with("site", "ghost:https://me:secret@blog.example.com")) != nil, "no passwords in an address")
        #expect(problem(with("post", .string(String(repeating: "x", count: 5000)))) != nil)
        #expect(problem(.array((0...50).map { i in var p = post; p["site"] = .string("ghost:https://\(i).example.com"); return .object(p) })) != nil)
    }

    @Test func noAgentWritesItWhateverItsPermissions() throws {
        let agent = AgentPolicy(name: "claude-code", permissions: Set(Permission.allCases), scope: .all)
        let ref = RecordRef(.note, .v7()), clock = HLC(millis: 1, counter: 0, node: "x"), actor = Actor.agent(agent: "claude-code", session: "s")
        let own = ExistingRecord(fields: ["kind": "note"], createdBy: actor, deleted: false)
        let list = Value.array([.object(post)])
        let set = Op(actor: actor, record: ref, kind: .set([Schema.published: list]), clock: clock)
        try OpValidator.validate(set)
        #expect(throws: OpError.forbidden("agents can't change published")) { try AccessCheck.check(set, agent: agent, existing: own, placement: .init()) }
        let clear = Op(actor: actor, record: ref, kind: .set([Schema.published: .null]), clock: clock)
        #expect(throws: OpError.forbidden("agents can't change published")) { try AccessCheck.check(clear, agent: agent, existing: own, placement: .init()) }
        let create = Op(actor: actor, record: ref, kind: .create(["kind": "note", Schema.published: list]), clock: clock)
        #expect(throws: OpError.forbidden("agents can't set published")) { try AccessCheck.check(create, agent: agent, existing: nil, placement: .init()) }
    }
}
