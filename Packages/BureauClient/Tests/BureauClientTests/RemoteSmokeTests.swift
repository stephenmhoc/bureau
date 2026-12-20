import BureauClient
import BureauCore
import Foundation
import Testing

/// Opt-in: a sealed round trip against a running server, from whatever platform runs the tests. This is the one
/// that proves the iPhone path: run it in the Simulator with the variables prefixed `TEST_RUNNER_`:
///
///     TEST_RUNNER_BUREAU_SMOKE_URL=https://… TEST_RUNNER_BUREAU_SMOKE_KEY_CONFIG=<base64> \
///     TEST_RUNNER_BUREAU_SMOKE_TOKEN=<device token> TEST_RUNNER_BUREAU_SMOKE_DEVICE=<its name> \
///     [TEST_RUNNER_BUREAU_SMOKE_LONG_POLL=1] \
///     xcodebuild test -scheme BureauClient -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BUREAU_SMOKE_URL"] != nil))
struct ClientRemoteSmoke {
    let env = ProcessInfo.processInfo.environment

    @Test func sealedRoundTrip() async throws {
        let url = try #require(env["BUREAU_SMOKE_URL"].flatMap(URL.init(string:)))
        let keyConfig = try Envelope.KeyConfig(encoded: try #require(env["BUREAU_SMOKE_KEY_CONFIG"].flatMap { Data(base64Encoded: $0) }))
        let client = SealedClient(baseURL: url, keyConfig: keyConfig, token: try #require(env["BUREAU_SMOKE_TOKEN"]))
        let device = env["BUREAU_SMOKE_DEVICE"] ?? "smoke"
        #if os(iOS)
        let platform = "iOS"
        #else
        let platform = "macOS"
        #endif

        var clock = HybridClock(node: device)
        let todo = RecordRef(.todo, .v7())
        let op = Op(actor: .user(device: device), record: todo, kind: .create(["title": .string("smoke test from \(platform)"), "state": "open"]), clock: clock.now())
        let pushed = try await client.push(PushRequest(ops: [op]))
        let seq = try #require(pushed.results[op.id]?.seq)

        let pulled = try await client.pull(PullRequest(since: seq - 1))
        #expect(pulled.records.contains { $0.ref == todo })

        let behind = try await client.wait(since: 0)
        #expect(behind.changed)
        if env["BUREAU_SMOKE_LONG_POLL"] == "1" {
            let started = ContinuousClock.now
            let held = try await client.wait(since: behind.seq)
            print("\(platform): long poll returned changed=\(held.changed) after \(ContinuousClock.now - started)")
            #expect(!held.changed)
        }
        print("\(platform): sealed round trip ok, seq \(seq)")
    }
}
