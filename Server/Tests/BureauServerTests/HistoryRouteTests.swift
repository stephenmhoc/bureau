import BureauClient
import BureauCore
import BureauEngine
import BureauServerKit
import Foundation
import Logging
import Testing

/// History through the sealed endpoint: owner devices, agents within and outside their scope, and errors.
@Suite struct HistoryRoute {
    @Test func devicesReadHistoryAndAgentsOnlyInScope() async throws {
        let h = try Harness()
        try await h.run { url in
            let mac = try Harness.replica("mac"), phone = try Harness.replica("phone")
            let macClient = h.client(url, device: "mac"), phoneClient = h.client(url, device: "phone")
            let area = RecordRef(.area, .v7()), filed = RecordRef(.todo, .v7()), unfiled = RecordRef(.todo, .v7())
            try mac.perform(.create(["title": "Work"]), on: area)
            try mac.perform(.create(["title": "Filed", "state": "open", "area": .ref(area.id)]), on: filed)
            try mac.perform(.create(["title": "Private", "state": "open"]), on: unfiled)
            try await sync(mac, macClient)
            try await sync(phone, phoneClient)
            try phone.perform(.set(["title": "Filed on the phone"]), on: filed)
            try await Task.sleep(for: .milliseconds(5))
            try mac.perform(.set(["title": "Filed on the Mac"]), on: filed)
            try await sync(mac, macClient)
            try await sync(phone, phoneClient)

            let first = try await phoneClient.history(HistoryRequest(record: filed, limit: 2))
            #expect(first.entries.map(\.actor) == [.user(device: "phone"), .user(device: "mac")])
            #expect(first.entries[0].changes[0].outcome == .superseded && first.entries[0].changes[0].newer?.actor == .user(device: "mac"))
            let rest = try await phoneClient.history(HistoryRequest(record: filed, before: first.next, limit: 2))
            #expect(rest.entries.map(\.kind) == [.create] && rest.next == nil)

            let key = try await macClient.createAgentKey(CreateAgentKeyRequest(name: "scout", permissions: may("read.todos"),
                                                                              scope: Scope(areas: [area.id])))
            let agent = SealedClient(baseURL: url, keyConfig: h.parts.config.keys.config, token: key.key, agentSession: "s-1")
            #expect(try await agent.history(HistoryRequest(record: filed)).entries.count == 3)
            let missing = SealedClient.Failure.server(status: 404, error: HistoryRequest.noRecord)
            await #expect(throws: missing) { try await agent.history(HistoryRequest(record: unfiled)) }
            await #expect(throws: missing) { try await agent.history(HistoryRequest(record: RecordRef(.todo, .v7()))) }
            await #expect(throws: SealedClient.Failure.server(status: 400, error: "bad request body")) {
                try await agent.history(HistoryRequest(record: RecordRef(.note, .v7())))
            }
            try await macClient.setPaused(agent: "scout", true)
            await #expect(throws: SealedClient.Failure.server(status: 423, error: "paused")) {
                try await agent.history(HistoryRequest(record: filed))
            }
            let stranger = h.client(url, device: "mac", token: "nope")
            await #expect(throws: SealedClient.Failure.server(status: 401, error: "unauthorized")) {
                try await stranger.history(HistoryRequest(record: filed))
            }
        }
    }

    @Test func historyCountsAgainstTheCallersLimit() async throws {
        var limits = RateLimits()
        limits.perCaller = .init(capacity: 1, perSecond: 0.01)
        let h = try Harness(rateLimits: limits)
        try await h.run { url in
            let client = h.client(url, device: "mac"), request = HistoryRequest(record: RecordRef(.todo, .v7()))
            await #expect(throws: SealedClient.Failure.server(status: 404, error: HistoryRequest.noRecord)) { try await client.history(request) }
            do {
                _ = try await client.history(request)
                Issue.record("not limited")
            } catch SealedClient.Failure.rateLimited {}
        }
    }
}

@Suite struct RevisionRoutes {
    @Test func revisionsAreReadSealedAndByWhoMay() async throws {
        let h = try Harness()
        try await h.run { url in
            let mac = try Harness.replica("mac"), client = h.client(url, device: "mac")
            let note = RecordRef(.note, .v7())
            try mac.perform(.create(["kind": "note", "body": "one\n"]), on: note)
            try await sync(mac, client)
            try mac.editNote(note, body: "one\ntwo\n")
            try await sync(mac, client)
            let page = try await client.revisions(RevisionsRequest(note: note.id, limit: 1))
            #expect(page.revisions.map(\.id) == [1] && page.revisions[0].actor == .user(device: "mac") && page.revisions[0].bytes == 8)
            let rest = try await client.revisions(RevisionsRequest(note: note.id, before: page.next))
            #expect(rest.revisions.map(\.id) == [0] && rest.next == nil)
            let r = try await client.revision(RevisionRequest(note: note.id, id: 1))
            #expect(r.body == "one\ntwo\n" && r.previous == "one\n")

            let missing = SealedClient.Failure.server(status: 404, error: HistoryRequest.noRecord)
            await #expect(throws: missing) { try await client.revision(RevisionRequest(note: note.id, id: 9)) }
            let key = try h.parts.auth.createAgentKey(CreateAgentKeyRequest(name: "scout", permissions: may("read.todos"), scope: .all)).key
            let scout = h.client(url, device: "scout", token: key)
            await #expect(throws: missing) { try await scout.revisions(RevisionsRequest(note: note.id)) }
            await #expect(throws: missing) { try await client.revisions(RevisionsRequest(note: UUID.v7())) }
            let me = try await scout.agentSelf()
            #expect(me.name == "scout" && me.permissions == may("read.todos") && me.scope == .all)
            await #expect(throws: SealedClient.Failure.server(status: 403, error: "only for an agent's key")) { try await client.agentSelf() }
        }
    }
}

/// Agents' daily limits through the sealed endpoint.
@Suite struct LimitRoutes {
    @Test func anOwnerSetsThemAndTheAgentSeesThem() async throws {
        let h = try Harness()
        try await h.run { url in
            let owner = h.client(url, device: "mac")
            let request = CreateAgentKeyRequest(name: "scout", permissions: may("read.todos", "create.todos", "ask"), scope: .all)
            let agent = SealedClient(baseURL: url, keyConfig: h.parts.config.keys.config, token: try await owner.createAgentKey(request).key, agentSession: "s")
            #expect(try await agent.agentSelf().limits == .standard)
            let few = AgentLimits(suggestions: 1, needsYou: 0)
            try await owner.setLimits(agent: "scout", few)
            func suggest(_ title: String) async throws -> OpResult? {
                let op = Op(actor: .agent(agent: "scout", session: "s"), record: RecordRef(.todo, .v7()), kind: .create(["title": .string(title), "state": "suggested"]),
                            clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: 0, node: "a"))
                return try await agent.push(PushRequest(ops: [op])).results[op.id]
            }
            #expect(try await suggest("one")?.seq != nil)
            #expect(try await suggest("two") == .rejected(code: "limit_reached", reason: "limit reached: suggestions"))
            let me = try await agent.agentSelf()
            #expect(me.limits == few && me.today?.suggestions == 1 && me.today?.blockedSuggestions == 1 && me.timeZone == nil)
            try h.parts.store.setTimeZone(try #require(TimeZone(identifier: "Europe/London")))
            #expect(try await agent.agentSelf().timeZone == "Europe/London")
            let shown = try #require(try await owner.devices().agents.first)
            #expect(shown.limits == few && shown.today == me.today)

            // Another key keeps them; asking for others there is refused, and an agent can't set any.
            _ = try await owner.createAgentKey(request)
            #expect(try await owner.devices().agents.first?.limits == few)
            var other = request
            other.limits = .standard
            let differs = other
            await #expect(throws: SealedClient.Failure.self) { try await owner.createAgentKey(differs) }
            await #expect(throws: SealedClient.Failure.self) { try await agent.setLimits(agent: "scout", .standard) }
            await #expect(throws: SealedClient.Failure.self) { try await owner.setLimits(agent: "scout", AgentLimits(suggestions: -1, needsYou: 0)) }
            await #expect(throws: SealedClient.Failure.self) { try await owner.setLimits(agent: "nobody", .standard) }
        }
    }

    @Test func aNightWithoutAnEntryReachesTheDevices() async throws {
        let h = try Harness(), logger = Logger(label: "test"), due = try #require(Nightly.due("2027-03-02", in: .gmt))
        #expect(await !h.parts.checkNightly(logger: logger, now: due + 60), "no such agent")
        _ = try h.parts.auth.createAgentKey(CreateAgentKeyRequest(name: Nightly.agent, permissions: may("read.journal", "create.journal", "update.journal.own", "delete.journal.own"), scope: Scope(journal: true)), now: due - 86_400)
        try h.parts.auth.setPaused(agent: Nightly.agent, true)
        #expect(await !h.parts.checkNightly(logger: logger, now: due + 60))
        try h.parts.auth.setPaused(agent: Nightly.agent, false)
        #expect(await h.parts.checkNightly(logger: logger, now: due + 60))
        try await h.run { url in
            let phone = try Harness.replica("phone")
            try await sync(phone, h.client(url, device: "phone"))
            #expect(try phone.records().contains { $0.fields["kind"] == "journal" && $0.createdBy == .system(job: "nightly-check") })
        }
    }
}
