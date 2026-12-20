import BureauClient
import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// End to end against the test server from `scripts/testenv.sh up` (never production): two replicas sync through
/// sealed requests and the running engine, and converge. Run with the variables from `.dev/testenv.env`:
///
///     set -a; . ../../.dev/testenv.env; set +a; swift test --filter SyncRemote
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BUREAU_TEST_URL"] != nil), .serialized)
struct SyncRemote {
    @Test func twoReplicasConvergeThroughTheTestServer() async throws {
        let env = ProcessInfo.processInfo.environment
        let url = try #require(env["BUREAU_TEST_URL"].flatMap(URL.init(string:)))
        let key = try #require(env["BUREAU_TEST_KEY_CONFIG"].flatMap { Data(base64Encoded: $0) })
        let token = try #require(env["BUREAU_TEST_DEVICE_TOKEN"])
        // The test server has one device, `testenv`; two installs of it are two replicas with their own clock nodes.
        let connections = (0..<2).map { _ in Connection(serverURL: url, keyConfig: key, token: token, deviceName: "testenv") }
        let link = try Connection.parse(setupLink: connections[0].setupLink)
        #expect(link.token == token && link.keyConfig == key)

        let stores = try connections.map { try ReplicaStore(actor: $0.actor, node: $0.nodeID) }
        let engines = try zip(stores, connections).map { SyncEngine(store: $0, transport: try $1.client()) }
        let (a, b) = (stores[0], stores[1])
        for e in engines { await e.syncNow() }
        #expect(engines.allSatisfy { $0.currentStatus.phase == .idle })
        for e in engines { await e.start() }

        let todo = RecordRef(.todo, .v7()), note = RecordRef(.note, .v7())
        try a.perform(.create(["title": .string("e2e \(UUID().uuidString.prefix(8))"), "state": "open"]), on: todo)
        try a.perform(.create(["kind": "note", "body": "one\n"]), on: note)
        await engines[0].kick()
        // B is in its long poll; the server wakes it when A's push lands.
        try await syncEventually("B to get A's records", timeout: .seconds(20)) { try b.record(todo) != nil && b.record(note) != nil }

        try b.perform(.set(["state": "completed"]), on: todo)
        try b.editNote(note, body: "one\ntwo from b\n")
        await engines[1].kick()
        try a.editNote(note, body: "zero from a\none\n")
        await engines[0].kick()
        try await syncEventually("both to converge", timeout: .seconds(30)) {
            guard try a.unconfirmedCount() == 0, try b.unconfirmedCount() == 0 else { return false }
            let (x, y) = (try a.records(), try b.records())
            return x.map(\.ref) == y.map(\.ref) && x.map(\.fields) == y.map(\.fields) && x.map(\.deleted) == y.map(\.deleted)
        }
        #expect(try a.record(todo)?.fields["state"] == "completed")
        #expect(try a.record(note)?.fields["body"] == "zero from a\none\ntwo from b\n")

        try a.perform(.delete, on: todo)
        await engines[0].kick()
        try await syncEventually("the delete to reach B", timeout: .seconds(20)) { try b.record(todo)?.deleted == true }
        for e in engines { await e.stop() }
        #expect(try a.rejected().isEmpty && b.rejected().isEmpty)
    }
}
