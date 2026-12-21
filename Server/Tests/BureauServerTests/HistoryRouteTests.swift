import BureauClient
import BureauCore
import BureauEngine
import BureauServerKit
import Foundation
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

            let key = try await macClient.createAgentKey(CreateAgentKeyRequest(name: "scout", permissions: [.readTodos],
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
