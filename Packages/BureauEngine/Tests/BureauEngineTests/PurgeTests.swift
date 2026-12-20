import BureauCore
import Foundation
import Testing
@testable import BureauEngine

/// Emptying the Trash, end to end through the engine: the server's tables, the op log, and each device's view,
/// search index and outbox all lose the content.
@Suite struct EnginePurge {
    func synced(_ devices: Device..., with server: ServerStore) throws {
        for d in devices { try d.push(to: server); try d.pull(from: server) }
        for d in devices { try d.pull(from: server) }
    }

    @Test func purgingForgetsContentEverywhere() throws {
        let server = try ServerStore()
        let mac = try Device("mac"), phone = try Device("phone")
        let todo = RecordRef(.todo, .v7()), note = RecordRef(.note, .v7())
        try mac.store.perform(.create(["title": "Surprise party", "state": "open", "notes": "for Sam"]), on: todo)
        try mac.store.perform(.create(["kind": "note", "body": "gift ideas\n"]), on: note)
        try synced(mac, phone, with: server)
        try mac.store.editNote(note, body: "gift ideas\nbook\n")
        try mac.store.perform(.delete, on: todo)
        try mac.store.perform(.delete, on: note)
        try synced(mac, phone, with: server)
        #expect(try server.revisionCount(of: note.id) == 2)

        try mac.store.perform(.purge, on: todo)
        try mac.store.perform(.purge, on: note)
        // Gone from the Mac at once, before it syncs.
        #expect(try mac.store.record(todo)?.fields.isEmpty == true && mac.store.record(todo)?.purged == true)
        #expect(try mac.store.search("surprise").isEmpty && mac.store.search("gift").isEmpty)
        try synced(mac, phone, with: server)

        for ref in [todo, note] {
            #expect(try server.record(ref)?.fields.isEmpty == true && server.record(ref)?.purged == true)
            for op in try server.appliedOps() where op.record == ref { #expect(op == op.redacted) }
            #expect(try server.beforeImages(of: ref).allSatisfy { $0.values.allSatisfy(\.isNull) })
            #expect(try phone.store.record(ref)?.purged == true && phone.store.record(ref)?.fields.isEmpty == true)
        }
        #expect(try server.revisionCount(of: note.id) == 0)
        #expect(try phone.store.search("surprise").isEmpty && phone.store.search("book").isEmpty)
        let rows = try server.db.read { try String.fetchAll($0, sql: "SELECT op || before FROM oplog") }.joined()
        #expect(!rows.contains("Surprise") && !rows.contains("gift"))
    }

    @Test func aLateEditFromAnOfflineDeviceDoesntBringItBack() throws {
        let server = try ServerStore()
        let mac = try Device("mac"), phone = try Device("phone")
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Old", "state": "open"]), on: todo)
        try synced(mac, phone, with: server)
        // The phone goes offline and edits; the Mac deletes and purges, later by the clock and earlier.
        phone.wall.ms += 50_000
        try phone.store.perform(.set(["title": "Edited offline"]), on: todo)
        try phone.store.perform(.restore, on: todo)
        try mac.store.perform(.delete, on: todo)
        try mac.store.perform(.purge, on: todo)
        try mac.push(to: server)
        let results = try phone.push(to: server)
        #expect(results.values.allSatisfy { if case .superseded = $0 { true } else { false } })
        try synced(mac, phone, with: server)
        for d in [mac, phone] { #expect(try d.store.record(todo)?.purged == true && d.store.record(todo)?.fields.isEmpty == true) }
        #expect(try server.record(todo)?.fields.isEmpty == true)
        let rows = try server.db.read { try String.fetchAll($0, sql: "SELECT op FROM oplog") }.joined()
        #expect(!rows.contains("Edited offline"))
    }

    @Test func aPurgeArrivingElsewhereDropsWaitingEdits() throws {
        let server = try ServerStore()
        let mac = try Device("mac"), phone = try Device("phone")
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Draft", "state": "open"]), on: todo)
        try mac.store.perform(.delete, on: todo)
        try synced(mac, phone, with: server)
        try phone.store.perform(.set(["notes": "waiting to send"]), on: todo)
        try mac.store.perform(.purge, on: todo)
        try mac.push(to: server)
        try phone.pull(from: server)
        #expect(try phone.store.unconfirmedCount() == 0)
        #expect(try phone.store.record(todo)?.purged == true)
    }

    @Test func somethingNeverSyncedLeavesNoTrace() throws {
        let server = try ServerStore()
        let mac = try Device("mac")
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Typo", "state": "open"]), on: todo)
        try mac.store.perform(.delete, on: todo)
        try mac.store.perform(.purge, on: todo)
        #expect(try mac.store.record(todo) == nil && mac.store.unconfirmedCount() == 0)
        try synced(mac, with: server)
        #expect(try server.allRecords().isEmpty)
    }

    @Test func onlyWhatsInTheTrashAndOnlyMyDevices() throws {
        let server = try ServerStore()
        let mac = try Device("mac")
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Keep", "state": "open"]), on: todo)
        #expect(throws: OpError.invalid("only things in the Trash can be deleted for good")) { try mac.store.perform(.purge, on: todo) }
        try mac.store.perform(.delete, on: todo)
        try synced(mac, with: server)

        let clock = HLC(millis: 1_700_000_100_000, counter: 0, node: "server")
        let policy = AgentPolicy(name: "claude-code", permissions: Set(Permission.allCases), scope: .all)
        let byAgent = Op(actor: .agent(agent: "claude-code", session: "s"), record: todo, kind: .purge, clock: clock)
        let byJob = Op(actor: .system(job: "nightly"), record: todo, kind: .purge, clock: clock)
        let forbidden = OpResult.rejected(code: "forbidden", reason: "forbidden: only my devices can delete things for good")
        #expect(try server.push([byAgent], as: .agent(policy, session: "s"))[byAgent.id] == forbidden)
        #expect(try server.push([byJob], as: .system(job: "nightly"))[byJob.id] == forbidden)
        #expect(try server.record(todo)?.fields["title"] == "Keep")
    }

    @Test func aRestoreThatArrivedFirstWins() throws {
        let server = try ServerStore()
        let mac = try Device("mac"), phone = try Device("phone")
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Wanted", "state": "open"]), on: todo)
        try mac.store.perform(.delete, on: todo)
        try synced(mac, phone, with: server)
        try phone.store.perform(.restore, on: todo)
        try phone.push(to: server)
        try mac.store.perform(.purge, on: todo)
        #expect(try mac.store.record(todo)?.purged == true)
        try synced(mac, phone, with: server)
        for d in [mac, phone] { #expect(try d.store.record(todo)?.fields["title"] == "Wanted" && d.store.record(todo)?.deleted == false) }
    }
}
