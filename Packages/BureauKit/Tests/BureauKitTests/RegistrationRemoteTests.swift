import BureauClient
import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// End to end against the test server from `scripts/testenv.sh up` (never production): the test device adds a new
/// device with a setup code, approves it with a scope, the new device syncs only that scope, and is revoked.
///
///     set -a; . ../../.dev/testenv.env; set +a; swift test --filter RegistrationRemote
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BUREAU_TEST_URL"] != nil), .serialized)
struct RegistrationRemote {
    @Test func addApproveSyncAndRevokeADevice() async throws {
        let env = ProcessInfo.processInfo.environment
        let url = try #require(env["BUREAU_TEST_URL"].flatMap(URL.init(string:)))
        let key = try #require(env["BUREAU_TEST_KEY_CONFIG"].flatMap { Data(base64Encoded: $0) })
        let owner = Connection(serverURL: url, keyConfig: key, token: try #require(env["BUREAU_TEST_DEVICE_TOKEN"]), deviceName: "testenv")
        let ownerClient = try owner.client()

        // The owner files one to-do in a fresh area and leaves one unfiled.
        let ownerStore = try ReplicaStore(actor: owner.actor, node: owner.nodeID)
        let ownerEngine = SyncEngine(store: ownerStore, transport: ownerClient)
        let tag = String(UUID().uuidString.prefix(8))
        let area = RecordRef(.area, .v7()), inArea = RecordRef(.todo, .v7()), unfiled = RecordRef(.todo, .v7())
        try ownerStore.perform(.create(["title": .string("Work \(tag)")]), on: area)
        try ownerStore.perform(.create(["title": .string("in area \(tag)"), "state": "open", "area": .string(area.id.uuidString.lowercased())]), on: inArea)
        try ownerStore.perform(.create(["title": .string("unfiled \(tag)"), "state": "open"]), on: unfiled)
        await ownerEngine.syncNow()
        #expect(try ownerStore.unconfirmedCount() == 0)

        // "Add a Device…": a setup code, as a link the new device pastes.
        let invite = try await ownerClient.invite()
        let link = Invitation(serverURL: url, keyConfig: key, code: invite.code).link
        guard case .invitation(let invitation) = try SetupLink.parse(link) else { Issue.record("not an invitation"); return }
        let name = "e2e-\(tag.lowercased())"
        let pending = try await DeviceRegistration.register(invitation, name: name, platform: .cli)
        #expect(!pending.approved && pending.verification.count == 6)

        // The new device waits while the owner checks the code and approves it with the area only.
        let waiting = Task { try await DeviceRegistration.waitForApproval(pending, interval: .milliseconds(500)) }
        let listed = try #require(try await ownerClient.devices().pending.first { $0.id == pending.registration })
        #expect(listed.verification == pending.verification && listed.name == name)
        try await ownerClient.approve(ApproveRequest(registration: pending.registration, scope: Scope(areas: [area.id])))
        let connection = try await waiting.value
        #expect(connection.deviceName == name && connection.token.hasPrefix("bud_"))

        let store = try ReplicaStore(actor: connection.actor, node: connection.nodeID)
        let engine = SyncEngine(store: store, transport: try connection.client())
        await engine.syncNow()
        #expect(try store.record(inArea) != nil)
        #expect(try store.record(unfiled) == nil, "out of scope")
        #expect(try store.record(area) != nil)

        // The new device can't add devices; the owner sees it, then revokes it.
        await #expect(throws: SealedClient.Failure.self) { try await connection.client().invite() }
        let device = try #require(try await ownerClient.devices().devices.first { $0.name == name })
        #expect(device.lastSeen != nil && !device.isOwner)
        try await ownerClient.revoke(device: device.id)
        await #expect(throws: SealedClient.Failure.server(status: 401, error: "unauthorized")) {
            try await connection.client().pull(PullRequest(since: 0))
        }

        // A used setup code is refused.
        await #expect(throws: DeviceRegistration.Failure.badCode) {
            try await DeviceRegistration.register(invitation, name: "\(name)-2", platform: .cli)
        }
    }
}
