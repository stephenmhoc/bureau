import BureauClient
import BureauCore
import BureauEngine
import Foundation
import GRDB
import Testing
@testable import BureauServerKit

/// A failing database is the server's problem, never the device's: no 401, no failure counted.
@Suite struct ServerTrouble {
    @Test func aFailingDatabaseDoesNotSignDevicesOut() async throws {
        var limits = RateLimits()
        limits.failuresPerIP = .init(capacity: 2, perSecond: 0.001)
        let h = try Harness(rateLimits: limits)
        try await h.run { url in
            let client = h.client(url, device: "mac"), db = h.parts.store.db
            // A full disk: reads work, writes don't, so last_seen can't be noted.
            try await db.write { try $0.execute(sql: """
                CREATE TRIGGER full1 BEFORE UPDATE ON device BEGIN SELECT RAISE(ABORT, 'full'); END;
                CREATE TRIGGER full2 BEFORE INSERT ON oplog BEGIN SELECT RAISE(ABORT, 'full'); END;
                """) }
            _ = try await client.pull(PullRequest(since: 0))
            let op = Op(actor: .user(device: "mac"), record: RecordRef(.todo, .v7()), kind: .create(["title": "T", "state": "open"]),
                        clock: HLC(millis: 1, counter: 0, node: "mac"))
            await #expect(throws: SealedClient.Failure.server(status: 503, error: "internal error")) {
                _ = try await client.push(PushRequest(ops: [op]))
            }
            try await db.write { try $0.execute(sql: "DROP TRIGGER full1; DROP TRIGGER full2") }

            // The devices can't be read at all.
            try await db.write { try $0.execute(sql: "ALTER TABLE device RENAME TO gone") }
            for _ in 0..<5 {
                await #expect(throws: SealedClient.Failure.server(status: 503, error: "internal error")) {
                    _ = try await client.pull(PullRequest(since: 0))
                }
            }
            try await db.write { try $0.execute(sql: "ALTER TABLE gone RENAME TO device") }
            #expect(try await client.push(PushRequest(ops: [op])).results[op.id]?.seq == 1)

            // A wrong token is still refused, and counted.
            let stranger = h.client(url, device: "mac", token: "bud_wrong")
            for _ in 0..<2 {
                await #expect(throws: SealedClient.Failure.server(status: 401, error: "unauthorized")) { _ = try await stranger.pull(PullRequest(since: 0)) }
            }
            await #expect(throws: SealedClient.Failure.self) { _ = try await client.pull(PullRequest(since: 0)) }
        }
    }
}
