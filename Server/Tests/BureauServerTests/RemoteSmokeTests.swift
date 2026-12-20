import BureauClient
import BureauCore
import BureauEngine
import Foundation
import Testing

/// Opt-in: a sealed round trip against a server that's already running, such as the Docker container or the tunnel.
///
///     BUREAU_SMOKE_URL=http://127.0.0.1:8080 \
///     BUREAU_SMOKE_KEY_CONFIG=<base64 from `BureauServer key-config`> \
///     BUREAU_SMOKE_TOKEN=<device token> BUREAU_SMOKE_DEVICE=<its name> \
///     [BUREAU_SMOKE_LONG_POLL=1]  # also hold one wait until the server's timeout (50 s by default)
///     swift test --filter RemoteSmoke
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BUREAU_SMOKE_URL"] != nil))
struct RemoteSmoke {
    let env = ProcessInfo.processInfo.environment

    func client() throws -> SealedClient {
        let url = try #require(env["BUREAU_SMOKE_URL"].flatMap(URL.init(string:)))
        let keyConfig = try Envelope.KeyConfig(encoded: try #require(env["BUREAU_SMOKE_KEY_CONFIG"].flatMap { Data(base64Encoded: $0) }))
        return SealedClient(baseURL: url, keyConfig: keyConfig, token: try #require(env["BUREAU_SMOKE_TOKEN"]))
    }

    @Test func sealedRoundTrip() async throws {
        let client = try client()
        let device = env["BUREAU_SMOKE_DEVICE"] ?? "smoke"
        let replica = try ReplicaStore(actor: .user(device: device), node: device)
        let todo = RecordRef(.todo, .v7())
        try replica.perform(.create(["title": "smoke test", "state": "open"]), on: todo)
        try await sync(replica, client)
        #expect(try replica.unconfirmedCount() == 0)
        #expect(try replica.record(todo)?.seq ?? 0 > 0)

        let behind = try await client.wait(since: 0)
        #expect(behind.changed)

        if env["BUREAU_SMOKE_LONG_POLL"] == "1" {
            let started = ContinuousClock.now
            let held = try await client.wait(since: behind.seq)
            print("long poll returned changed=\(held.changed) after \(ContinuousClock.now - started)")
            #expect(!held.changed)
        }
    }
}
