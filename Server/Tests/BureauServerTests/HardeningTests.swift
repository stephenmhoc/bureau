import BureauClient
import BureauCore
import BureauEngine
import Foundation
import GRDB
import Synchronization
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

@Suite struct Doors {
    /// Sends one sealed request with no token and returns the inner status.
    func send(_ h: Harness, _ url: URL, method: String = "POST", path: String, body: Data, id: String = UUID().uuidString,
              headers: [(String, String)] = []) async throws -> Int {
        let time = String(Int64(Date().timeIntervalSince1970 * 1000))
        let inner = BinaryHTTP.Request(method: method, authority: Wire.innerAuthority, path: path,
                                       headers: [(Wire.Header.time, time), (Wire.Header.requestID, id)] + headers, body: body)
        return await h.parts.inner.handle(inner, clientIP: "203.0.113.1").status
    }

    /// `deploy.sh new-token laptop` while someone waits to claim the approval `laptop` got: they get nothing.
    @Test func aNewTokenEndsAnUnclaimedRegistration() throws {
        let auth = try AuthStore(db: DatabaseQueue()), owner = UUID()
        let code = try auth.invite(by: owner).code
        let r = try auth.register(RegisterRequest(code: code, name: "laptop", platform: .mac))
        try auth.approve(ApproveRequest(registration: r.registration, scope: Scope(unfiled: true)))
        let token = try auth.newDeviceToken(name: "laptop")
        #expect(try auth.claim(ClaimRequest(registration: r.registration, secret: r.secret)).status == .expired)
        // It works, with the limits the owner approved.
        #expect(try auth.caller(forToken: token)?.isOwner == false)
    }

    /// Requests anyone can send are refused before they're remembered, and count against their address.
    @Test func nonsenseWithoutATokenCosts() async throws {
        var limits = RateLimits()
        limits.failuresPerIP = .init(capacity: 3, perSecond: 0.001)
        let h = try Harness(rateLimits: limits), url = URL(string: "http://unused")!
        #expect(try await send(h, url, method: "GET", path: Wire.Route.claim, body: Data()) == 405)
        #expect(h.parts.limiters.failures.check("ip/203.0.113.1") == .allowed)
        for _ in 0..<3 { #expect(try await send(h, url, path: Wire.Route.claim, body: Data("{}".utf8)) == 400) }
        #expect(h.parts.limiters.failures.check("ip/203.0.113.1") != .allowed)
    }

    @Test func theReplayCacheHasACap() async {
        let replay = ReplayGuard(window: 300, limit: 2), now = Date()
        #expect(await replay.check(id: "a", time: now, now: now) == .ok)
        #expect(await replay.check(id: "b", time: now, now: now) == .ok)
        #expect(await replay.check(id: "c", time: now, now: now) == .full)
        #expect(await replay.check(id: "a", time: now, now: now) == .replayed)
        let later = now.addingTimeInterval(601)
        #expect(await replay.check(id: "c", time: later, now: later) == .ok)
    }

    /// Captured before a restart and sent again after it: pausing an agent mustn't happen twice.
    @Test func managingRequestsCantBeReplayedAfterARestart() async throws {
        let h = try Harness(), url = URL(string: "http://unused")!
        _ = try h.parts.auth.createAgentKey(CreateAgentKeyRequest(name: "scout", permissions: may("read.todos"), scope: .all))
        let body = try JSONEncoder().encode(PauseAgentRequest(name: "scout", paused: true)), id = UUID().uuidString
        let bearer = [(Wire.Header.authorization, "Bearer \(Harness.tokens["mac"]!)")]
        #expect(try await send(h, url, path: Wire.Route.pauseAgent, body: body, id: id, headers: bearer) == 200)
        let p = h.parts
        let restarted = InnerRouter(store: p.store, auth: p.auth, notifier: p.notifier, limiters: p.limiters, replay: ReplayGuard(window: 300),
                                    waitTimeout: .seconds(1), logger: p.inner.logger)
        let time = String(Int64(Date().timeIntervalSince1970 * 1000))
        let again = BinaryHTTP.Request(method: "POST", authority: Wire.innerAuthority, path: Wire.Route.pauseAgent,
                                       headers: [(Wire.Header.time, time), (Wire.Header.requestID, id)] + bearer, body: body)
        #expect(await restarted.handle(again).status == 409)
    }

    @Test func sessionIDsAreOneLine() async throws {
        let h = try Harness(), url = URL(string: "http://unused")!
        for (session, status) in [("abc\n", 400), ("abc", 401)] {
            #expect(try await send(h, url, path: Wire.Route.pull, body: Data(), headers: [(Wire.Header.session, session)]) == status)
        }
    }

    /// One IPv6 customer has a whole /64 to pick addresses from, and an address has many spellings.
    @Test func addressesAreCountedOnce() async throws {
        let proxies = try TrustedProxies(["10.0.0.1"])
        func bucket(_ ip: String) async -> String { await proxies.clientAddress(peer: "10.0.0.1", forwarded: ip) }
        #expect(await bucket("2001:db8:1:2::1") == bucket("2001:0DB8:1:2:ffff::9"))
        #expect(await bucket("2001:db8:1:2::1") != bucket("2001:db8:1:3::1"))
        #expect(await bucket("::ffff:203.0.113.9") == "203.0.113.9")
    }

    /// The tunnel's name can't be looked up for a moment: it's still the tunnel.
    @Test func aDNSHiccupKeepsTheTunnelTrusted() async throws {
        let answer = Mutex<[[UInt8]]>([[10, 0, 0, 2]]), asked = Mutex(0)
        let proxies = try TrustedProxies(["tunnel"], lookup: { _ in asked.withLock { $0 += 1 }; return answer.withLock { $0 } })
        #expect(await proxies.isTrusted([10, 0, 0, 2], now: 0))
        answer.withLock { $0 = [] }
        #expect(await proxies.isTrusted([10, 0, 0, 2], now: 31))
        #expect(await proxies.isTrusted([10, 0, 0, 2], now: 33))
        #expect(asked.withLock { $0 } == 2)
        // Restarted with another address: picked up at the next try.
        answer.withLock { $0 = [[10, 0, 0, 3]] }
        #expect(await proxies.isTrusted([10, 0, 0, 3], now: 35))
        #expect(await !proxies.isTrusted([10, 0, 0, 2], now: 36))
    }
}
