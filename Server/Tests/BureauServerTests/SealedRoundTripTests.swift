import BureauClient
import BureauCore
import BureauEngine
import BureauServerKit
import Crypto
import Foundation
import GRDB
import Hummingbird
import HummingbirdTesting
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A real server on a random local port, reached only through the sealed endpoint.
struct Harness {
    static let tokens = ["mac": "token-for-mac", "phone": "token-for-phone"]

    let parts: ServerParts

    init(wait: Duration = .seconds(2), rateLimits: RateLimits = RateLimits(), trustedProxies: TrustedProxies = .none) throws {
        let keys = try KeyRing(current: (id: 7, privateKey: Curve25519.KeyAgreement.PrivateKey().rawRepresentation))
        let devices = try DeviceRegistry(Self.tokens.map { .init(name: $0.key, tokenSHA256: DeviceRegistry.hash(token: $0.value)) })
        parts = try ServerParts(config: ServerConfig(keys: keys, devices: devices, databasePath: nil, host: "127.0.0.1", port: 0,
                                                     waitTimeout: wait, trustedProxies: trustedProxies, rateLimits: rateLimits))
    }

    /// Runs `body` with the server listening; hands it the base URL.
    func run(_ body: @Sendable @escaping (URL) async throws -> Void) async throws {
        try await buildApplication(parts).test(.live) { client in
            let port = try #require(client.port)
            // The live test server listens on "localhost", which may be ::1 only; dial the same name.
            try await body(URL(string: "http://localhost:\(port)")!)
        }
    }

    func client(_ url: URL, device: String, token: String? = nil) -> SealedClient {
        SealedClient(baseURL: url, keyConfig: parts.config.keys.config, token: token ?? Self.tokens[device]!)
    }

    static func replica(_ device: String) throws -> ReplicaStore {
        try ReplicaStore(actor: .user(device: device), node: device)
    }
}

/// One sync pass, the way the app's sync loop will do it: push the outbox, then pull until caught up.
func sync(_ store: ReplicaStore, _ client: SealedClient) async throws {
    let pending = try store.pending()
    if !pending.isEmpty {
        let response = try await client.push(PushRequest(ops: pending))
        try store.acknowledge(response.results)
    }
    while true {
        let page = try await client.pull(PullRequest(since: try store.cursor()))
        try store.apply(page)
        if !page.more { break }
    }
}

func get(_ url: URL) async throws -> (Int, String?, Data) {
    let (data, response) = try await URLSession.shared.data(from: url)
    let http = response as! HTTPURLResponse
    return (http.statusCode, http.value(forHTTPHeaderField: "Content-Type"), data)
}

@Suite struct SealedRoundTrip {
    @Test func outerSurface() async throws {
        let h = try Harness()
        try await h.run { url in
            let (status, _, body) = try await get(url.appending(path: "healthz"))
            #expect(status == 200 && String(decoding: body, as: UTF8.self) == "ok")

            let (kcStatus, kcType, kcBody) = try await get(url.appending(path: "key-config"))
            #expect(kcStatus == 200 && kcType == Wire.Outer.keyConfigType)
            #expect(try Envelope.KeyConfig(encoded: kcBody) == h.parts.config.keys.config)

            // Inner routes aren't reachable from outside.
            let (pullStatus, _, _) = try await get(url.appending(path: "v1/sync/pull"))
            #expect(pullStatus == 404)
        }
    }

    @Test func twoDevicesConverge() async throws {
        let h = try Harness()
        try await h.run { url in
            let mac = try Harness.replica("mac"), phone = try Harness.replica("phone")
            let macClient = h.client(url, device: "mac"), phoneClient = h.client(url, device: "phone")

            let todo = RecordRef(.todo, .v7())
            try mac.perform(.create(["title": "Buy milk", "state": "open"]), on: todo)
            try await sync(mac, macClient)
            try await sync(phone, phoneClient)
            #expect(try phone.record(todo)?.fields["title"] == "Buy milk")

            try phone.perform(.set(["title": "Buy oat milk"]), on: todo)
            try mac.perform(.set(["state": "completed"]), on: todo)
            try await sync(phone, phoneClient)
            try await sync(mac, macClient)
            try await sync(phone, phoneClient)

            let a = try mac.records(.todo), b = try phone.records(.todo)
            #expect(a == b)
            #expect(a.first?.fields["title"] == "Buy oat milk" && a.first?.fields["state"] == "completed")
            #expect(try mac.unconfirmedCount() == 0 && phone.unconfirmedCount() == 0)
        }
    }

    /// 0.2.0 stops at a 426 with everything it holds; anything else and it would go on, or start again and drop it.
    @Test func anAppThatDoesntKnowOfRestoresIsToldToUpdate() async throws {
        let h = try Harness(), todo = RecordRef(.todo, .v7())
        try await h.run { url in
            let phone = try Harness.replica("phone"), client = h.client(url, device: "phone")
            try phone.perform(.create(["title": "Milk", "state": "open"]), on: todo)
            try await sync(phone, client)
            try h.parts.store.beginAfterRestore()
            // As if it had seen one change more than the backup had.
            let seen = try phone.cursor() + 1
            await #expect(throws: SealedClient.Failure.server(status: 426, error: "update Bureau")) { _ = try await client.pull(PullRequest(since: seen)) }
            let op = try phone.perform(.set(["title": "Oat milk"]), on: todo)
            await #expect(throws: SealedClient.Failure.server(status: 426, error: "update Bureau")) { _ = try await client.push(PushRequest(ops: [op])) }
            #expect(try h.parts.store.record(todo)?.fields["title"] == "Milk")
            #expect(try await client.pull(PullRequest(since: seen, seen: seen)).lost != nil)
        }
    }

    /// A device from before pulls were noted, whose scope is changed before its next one, still starts again.
    @Test func aScopeChangedRightAfterAnUpgradeIsNoticed() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "bureau-\(UUID().uuidString).sqlite")
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + s) } }
        let work = Scope(areas: [.v7()])
        do {
            let old = try ServerStore(path: url.path)
            _ = try AuthStore(db: old.db).newDeviceToken(name: "laptop", scope: .all)
            try old.db.write { try $0.execute(sql: "DROP TABLE device_pull; DELETE FROM grdb_migrations WHERE identifier = 'v8 device pulls'") }
        }
        let store = try ServerStore(path: url.path)
        #expect(try !store.pull(PullRequest(since: 5, seen: 0), as: .device(name: "laptop", scope: .all)).resyncRequired)
        #expect(try store.pull(PullRequest(since: 5, seen: 0), as: .device(name: "laptop", scope: work)).resyncRequired)
    }

    @Test func tamperedEnvelopeIsRejected() async throws {
        let h = try Harness()
        try await h.run { url in
            let client = h.client(url, device: "mac")
            let inner = BinaryHTTP.Request(method: "POST", authority: Wire.innerAuthority, path: Wire.Route.pull,
                                           body: try JSONEncoder().encode(PullRequest(since: 0)))
            var sealed = try Envelope.seal(BinaryHTTP.encode(inner), to: h.parts.config.keys.config).body
            sealed[sealed.count - 3] ^= 0x01
            await #expect(throws: SealedClient.Failure.transport(status: 400)) { try await client.post(sealed) }

            // A sealed request to a key id the server doesn't have.
            let other = Envelope.KeyConfig(keyID: 99, publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey)
            let stranger = try Envelope.seal(BinaryHTTP.encode(inner), to: other).body
            await #expect(throws: SealedClient.Failure.transport(status: 400)) { try await client.post(stranger) }
        }
    }

    @Test func wrongTokenIsUnauthorized() async throws {
        let h = try Harness()
        try await h.run { url in
            let client = h.client(url, device: "mac", token: "not-a-real-token")
            await #expect(throws: SealedClient.Failure.server(status: 401, error: "unauthorized")) {
                try await client.pull(PullRequest(since: 0))
            }
        }
    }

    @Test func replayedRequestIsRefused() async throws {
        let h = try Harness()
        try await h.run { url in
            let client = h.client(url, device: "mac")
            let inner = BinaryHTTP.Request(method: "POST", authority: Wire.innerAuthority, path: Wire.Route.pull,
                                           headers: [("authorization", "Bearer \(Harness.tokens["mac"]!)"),
                                                     (Wire.Header.time, String(Int64(Date().timeIntervalSince1970 * 1000))),
                                                     (Wire.Header.requestID, UUID().uuidString)],
                                           body: try JSONEncoder().encode(PullRequest(since: 0)))
            let sealed = try Envelope.seal(BinaryHTTP.encode(inner), to: h.parts.config.keys.config)
            let first = try BinaryHTTP.decodeResponse(try sealed.openResponse(try await client.post(sealed.body)))
            #expect(first.status == 200)
            let second = try BinaryHTTP.decodeResponse(try sealed.openResponse(try await client.post(sealed.body)))
            #expect(second.status == 409)
        }
    }

    @Test func longPollWakesOnAnotherDevicesPush() async throws {
        let h = try Harness(wait: .seconds(10))
        try await h.run { url in
            let phone = try Harness.replica("phone")
            let mac = try Harness.replica("mac")
            let phoneClient = h.client(url, device: "phone"), macClient = h.client(url, device: "mac")
            let cursor = try phone.cursor()

            let started = ContinuousClock.now
            async let woke = phoneClient.wait(since: cursor)
            try await Task.sleep(for: .milliseconds(300))
            try mac.perform(.create(["title": "From the Mac", "state": "open"]), on: RecordRef(.todo, .v7()))
            try await sync(mac, macClient)

            let result = try await woke
            #expect(result.changed && result.seq > cursor)
            #expect(ContinuousClock.now - started < .seconds(5))

            try await sync(phone, phoneClient)
            #expect(try phone.records(.todo).first?.fields["title"] == "From the Mac")

            // Already behind: returns at once.
            let immediate = ContinuousClock.now
            #expect(try await phoneClient.wait(since: 0).changed)
            #expect(ContinuousClock.now - immediate < .seconds(1))
        }
    }

    @Test func longPollTimesOutWithoutChanges() async throws {
        let h = try Harness(wait: .seconds(2))
        try await h.run { url in
            let client = h.client(url, device: "phone")
            let started = ContinuousClock.now
            let result = try await client.wait(since: 0)
            let elapsed = ContinuousClock.now - started
            #expect(!result.changed && result.seq == 0)
            #expect(elapsed >= .milliseconds(1900) && elapsed < .seconds(5))
            #expect(await h.parts.notifier.waiting == 0)
        }
    }
}

@Suite struct ServerUnits {
    @Test func legacyDeviceTokensMatchByHash() throws {
        let auth = try AuthStore(db: DatabaseQueue())
        try auth.importLegacy([.init(name: "mac", tokenSHA256: DeviceRegistry.hash(token: "secret"))])
        guard case .device(let name, let scope) = try auth.caller(forToken: "secret")?.principal else { Issue.record("no match"); return }
        #expect(name == "mac" && scope.everything)
        #expect(try auth.caller(forToken: "Secret") == nil)
        #expect(try auth.caller(forToken: "") == nil)
        #expect(throws: ConfigError.self) { try DeviceRegistry([.init(name: "x", tokenSHA256: "abc")]) }
        #expect(AuthStore.randomToken(prefix: "bud_").hasPrefix("bud_"))
    }

    @Test func replayGuardWindow() async {
        let guard_ = ReplayGuard(window: 300)
        let now = Date()
        #expect(await guard_.check(id: "a", time: now, now: now) == .ok)
        #expect(await guard_.check(id: "a", time: now, now: now) == .replayed)
        #expect(await guard_.check(id: "b", time: now.addingTimeInterval(-301), now: now) == .stale)
        #expect(await guard_.check(id: "c", time: now.addingTimeInterval(301), now: now) == .stale)
    }

    @Test func keygenWritesPrivateFile() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "bureau-keygen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appending(path: "server.key").path
        let key = try KeyRing.generateKey(at: path)
        #expect(try KeyRing.readKey(at: path) == key)
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(throws: ConfigError.self) { try KeyRing.generateKey(at: path) }
    }
}
