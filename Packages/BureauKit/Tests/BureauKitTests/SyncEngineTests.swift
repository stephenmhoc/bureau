import BureauClient
import BureauCore
import BureauEngine
import Foundation
import GRDB
import Synchronization
import Testing
@testable import BureauKit

@Suite struct SyncEngineConvergence {
    @Test func createSetCompleteAndDeleteOnBothDevicesConverge() async throws {
        let server = try ServerStore()
        let mac = try SyncDevice("mac", server: server), phone = try SyncDevice("phone", server: server)
        let devices = [mac, phone]
        func syncAll() async { for _ in 0..<2 { for d in devices { await d.engine.syncNow() } } }

        let milk = RecordRef(.todo, .v7()), bread = RecordRef(.todo, .v7()), note = RecordRef(.note, .v7())
        try mac.store.perform(.create(["title": "Buy milk", "state": "open"]), on: milk)
        try phone.store.perform(.create(["title": "Buy bread", "state": "open"]), on: bread)
        try phone.store.perform(.create(["kind": "note", "body": "first\n"]), on: note)
        await syncAll()
        #expect(try syncConverged(devices, with: server))
        #expect(try phone.store.record(milk)?.fields["title"] == "Buy milk")

        try phone.store.perform(.set(["title": "Buy oat milk"]), on: milk)
        try mac.store.perform(.set(["state": "completed"]), on: milk)
        try mac.store.perform(.delete, on: bread)
        try phone.store.editNote(note, body: "first\nfrom phone\n")
        try mac.store.editNote(note, body: "from mac\nfirst\n")
        await syncAll()
        #expect(try syncConverged(devices, with: server))
        let shown = try #require(try mac.store.record(milk))
        #expect(shown.fields["title"] == "Buy oat milk" && shown.fields["state"] == "completed")
        #expect(try phone.store.record(bread)?.deleted == true)
        #expect(try phone.store.record(note)?.fields["body"] == "from mac\nfirst\nfrom phone\n")

        let status = mac.engine.currentStatus
        #expect(status.phase == .idle && status.unconfirmed == 0 && status.rejectedCount == 0 && status.lastSynced != nil)
    }

    @Test func offlineChangesArriveWhenTheNetworkReturns() async throws {
        let server = try ServerStore()
        let mac = try SyncDevice("mac", server: server), phone = try SyncDevice("phone", server: server)
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Plan trip", "state": "open"]), on: todo)
        await mac.engine.syncNow(); await phone.engine.syncNow()

        mac.control.offline = true
        try mac.store.perform(.set(["when": "2026-12-24"]), on: todo)
        try mac.store.perform(.create(["title": "Pack", "state": "open"]), on: RecordRef(.todo, .v7()))
        try phone.store.perform(.set(["title": "Plan the trip"]), on: todo)
        await mac.engine.syncNow()
        let offline = mac.engine.currentStatus
        #expect(offline.phase == .offline && offline.unconfirmed == 2 && offline.lastError == "No internet connection.")
        await phone.engine.syncNow()
        #expect(try server.allRecords().count == 1)

        mac.control.offline = false
        for _ in 0..<2 { await mac.engine.syncNow(); await phone.engine.syncNow() }
        #expect(try syncConverged([mac, phone], with: server))
        let fields = try #require(try server.record(todo)?.fields)
        #expect(fields["title"] == "Plan the trip" && fields["when"] == "2026-12-24")
    }

    /// The running loop, not `syncNow`: changes reach the other device through kick, push and the long poll, and a
    /// device that was offline catches up by itself.
    @Test func runningLoopsConverge() async throws {
        let server = try ServerStore()
        let mac = try SyncDevice("mac", server: server), phone = try SyncDevice("phone", server: server)
        let devices = [mac, phone]
        for d in devices { await d.engine.start() }
        defer { Task { for d in devices { await d.engine.stop() } } }

        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Call the bank", "state": "open"]), on: todo)
        await mac.engine.kick()
        try await syncEventually("the phone to see the new to-do") { try phone.store.record(todo) != nil }

        phone.control.offline = true
        try phone.store.perform(.set(["state": "completed"]), on: todo)
        await phone.engine.kick()
        try mac.store.perform(.set(["notes": "ask about fees"]), on: todo)
        await mac.engine.kick()
        try await syncEventually("the phone to notice it's offline") { phone.engine.currentStatus.phase == .offline }
        phone.control.offline = false
        try await syncEventually("both devices to converge") { try syncConverged(devices, with: server) }
        #expect(try server.record(todo)?.fields["state"] == "completed")
        #expect(try phone.store.record(todo)?.fields["notes"] == "ask about fees")

        try phone.store.perform(.delete, on: todo)
        await phone.engine.kick()
        try await syncEventually("the delete to reach the Mac") { try mac.store.record(todo)?.deleted == true }
        try await syncEventually("idle") { mac.engine.currentStatus.phase == .idle && phone.engine.currentStatus.phase == .idle }
    }

    @Test func aKickBreaksOutOfTheLongPoll() async throws {
        let server = try ServerStore()
        let mac = try SyncDevice("mac", server: server)
        mac.control.state.withLock { $0.waitTimeout = .seconds(30) }
        await mac.engine.start()
        defer { Task { await mac.engine.stop() } }
        try await syncEventually("the first pass") { mac.engine.currentStatus.lastSynced != nil }
        try await Task.sleep(for: .milliseconds(50))

        let started = ContinuousClock.now
        try mac.store.perform(.create(["title": "Now", "state": "open"]), on: RecordRef(.todo, .v7()))
        await mac.engine.kick()
        try await syncEventually("the push", timeout: .seconds(5)) { try server.allRecords().count == 1 }
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test func statusStreamReportsChanges() async throws {
        let server = try ServerStore()
        let mac = try SyncDevice("mac", server: server)
        let stream = mac.engine.statusUpdates
        try mac.store.perform(.create(["title": "x", "state": "open"]), on: RecordRef(.todo, .v7()))
        await mac.engine.kick()
        await mac.engine.syncNow()
        var seen: [SyncStatus] = []
        for await status in stream {
            seen.append(status)
            if status.lastSynced != nil, status.phase == .idle { break }
        }
        #expect(seen.contains { $0.unconfirmed == 1 })
        #expect(seen.contains { $0.phase == .syncing })
        #expect(seen.last?.unconfirmed == 0)
    }
}

@Suite struct SyncEngineFailures {
    @Test func resyncRefetchesEverythingAndKeepsUnsentChanges() async throws {
        let server = try ServerStore()
        let mac = try SyncDevice("mac", server: server), phone = try SyncDevice("phone", server: server)
        let kept = RecordRef(.todo, .v7()), purged = RecordRef(.todo, .v7()), unsent = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Kept", "state": "open"]), on: kept)
        try mac.store.perform(.create(["title": "Purged", "state": "open"]), on: purged)
        await mac.engine.syncNow(); await phone.engine.syncNow()
        #expect(try phone.store.record(purged) != nil)

        // The server forgets a tombstone-old record, and the phone's cursor is too old for an incremental pull.
        try await server.db.write { try $0.execute(sql: "DELETE FROM record WHERE id = ?", arguments: [purged.id.uuidString]) }
        try phone.store.perform(.create(["title": "Unsent", "state": "open"]), on: unsent)
        phone.control.requireResync()
        await phone.engine.syncNow()

        #expect(try phone.store.record(purged) == nil)
        #expect(try phone.store.record(kept) != nil)
        #expect(try server.record(unsent) != nil)
        await phone.engine.syncNow()
        #expect(try syncConverged([phone], with: server))
        #expect(phone.engine.currentStatus.phase == .idle)
    }

    @Test func unauthorizedStopsTheLoopUntilStartedAgain() async throws {
        let server = try ServerStore()
        let recorder = SleepRecorder()
        let mac = try SyncDevice("mac", server: server) { c in c.sleep = { recorder.record($0) } }
        mac.control.status = 401
        await mac.engine.start()
        try await syncEventually("unauthorized") { mac.engine.currentStatus.phase == .unauthorized }
        #expect(await !mac.engine.isRunning)
        let calls = mac.control.calls
        try mac.store.perform(.create(["title": "x", "state": "open"]), on: RecordRef(.todo, .v7()))
        await mac.engine.kick()
        try await Task.sleep(for: .milliseconds(200))
        #expect(mac.control.calls == calls, "no more requests after a 401")
        #expect(recorder.count == 0, "no backoff either")
        #expect(mac.engine.currentStatus.lastError?.contains("bud_") == false)

        mac.control.status = nil
        await mac.engine.start()
        try await syncEventually("recovery") { try server.allRecords().count == 1 && mac.engine.currentStatus.phase == .idle }
        await mac.engine.stop()
    }

    @Test func updateRequiredStopsToo() async throws {
        let server = try ServerStore()
        let mac = try SyncDevice("mac", server: server)
        mac.control.status = 426
        await mac.engine.start()
        try await syncEventually("update required") { mac.engine.currentStatus.phase == .updateRequired }
        #expect(await !mac.engine.isRunning)
    }

    @Test func backoffGrowsToItsCapAndResetsOnSuccess() async throws {
        let server = try ServerStore()
        let recorder = SleepRecorder()
        let mac = try SyncDevice("mac", server: server) { c in
            c.random = { 0.5 }
            c.sleep = { recorder.record($0); try await Task.sleep(for: .milliseconds(1)) }
        }
        mac.control.offline = true
        await mac.engine.start()
        try await syncEventually("ten retries") { recorder.count >= 10 }
        let first = recorder.all.prefix(10).map(\.components.seconds)
        #expect(first == [1, 2, 4, 8, 16, 32, 60, 60, 60, 60])
        #expect([.offline, .syncing].contains(mac.engine.currentStatus.phase) && mac.engine.currentStatus.lastError != nil)

        mac.control.offline = false
        try await syncEventually("back online") { mac.engine.currentStatus.phase == .idle }
        let before = recorder.count
        mac.control.offline = true
        try await syncEventually("the next failure") { recorder.count > before }
        #expect(recorder.all[before] == .seconds(1), "a success resets the backoff")
        await mac.engine.stop()
        #expect(await !mac.engine.isRunning)
    }

    @Test(arguments: 1...12)
    func backoffIsBounded(attempt: Int) {
        for random in [0.0, 0.3, 0.999, 1.0] {
            let d = SyncEngine.backoffDelay(attempt: attempt, minimum: .seconds(1), maximum: .seconds(60), random: random)
            #expect(d >= .seconds(1) && d <= .seconds(60))
            let base = min(60.0, pow(2, Double(attempt - 1)))
            let s = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
            #expect(s >= max(1, base * 0.75) - 1e-9 && s <= min(60, base * 1.25) + 1e-9)
        }
    }

    @Test func errorsAreClassifiedWithoutContent() {
        #expect(SyncEngine.classify(SealedClient.Failure.server(status: 401, error: "bad token bud_x")).0 == .unauthorized)
        #expect(SyncEngine.classify(SealedClient.Failure.server(status: 426, error: nil)).0 == .updateRequired)
        #expect(SyncEngine.classify(SealedClient.Failure.server(status: 500, error: "secret title")) == (.offline, "The server answered with an error (500)."))
        #expect(SyncEngine.classify(SealedClient.Failure.transport(status: 0)).0 == .offline)
        #expect(SyncEngine.classify(URLError(.timedOut)) == (.offline, "Can't reach the server."))
    }
}

/// The server is replaced by one restored from a backup while the devices' engines run.
@Suite struct SyncEngineRestore {
    final class Swapped: SyncTransport {
        let server: Mutex<ServerStore>, principal: Principal
        init(_ server: ServerStore, _ name: String) { self.server = Mutex(server); principal = .device(name: name, scope: .all) }
        private var now: LocalTransport { LocalTransport(server: server.withLock { $0 }, principal: principal, control: TransportControl()) }
        func push(_ request: PushRequest) async throws -> PushResponse { try await now.push(request) }
        func pull(_ request: PullRequest) async throws -> PullResponse { try await now.pull(request) }
        func wait(since: Int64) async throws -> WaitResponse { try await now.wait(since: since) }
    }

    @Test func enginesPutBackWhatTheServerLost() async throws {
        let first = try ServerStore()
        let stores = try ["mac", "phone"].map { try ReplicaStore(actor: .user(device: $0), node: $0) }
        let transports = [Swapped(first, "mac"), Swapped(first, "phone")]
        let engines = zip(stores, transports).map { SyncEngine(store: $0, transport: $1) }
        let note = RecordRef(.note, .v7()), todo = RecordRef(.todo, .v7())
        try stores[0].perform(.create(["kind": "note", "body": "one\n"]), on: note)
        for e in engines { await e.syncNow() }
        let url = FileManager.default.temporaryDirectory.appending(path: "bureau-kit-restore-\(UUID().uuidString).sqlite")
        try await first.db.writeWithoutTransaction { try $0.execute(sql: "VACUUM INTO ?", arguments: [url.path]) }
        try stores[0].editNote(note, body: "one\ntwo\n")
        try stores[0].perform(.create(["title": "Milk", "state": "open"]), on: todo)
        for e in engines { await e.syncNow() }

        let second = try ServerStore(path: url.path)
        try second.beginAfterRestore()   // as `admin restored`
        for t in transports { t.server.withLock { $0 = second } }
        try stores[1].editNote(note, body: "one\ntwo\nthree\n")
        for e in engines + engines { await e.syncNow() }
        #expect(try second.record(note)?.fields["body"] == "one\ntwo\nthree\n" && second.record(todo)?.fields["title"] == "Milk")
        for (s, e) in zip(stores, engines) {
            #expect(try s.record(note)?.fields["body"] == "one\ntwo\nthree\n" && s.unconfirmedCount() == 0 && !s.isRejoining())
            #expect(e.currentStatus.phase == .idle && e.currentStatus.rejectedCount == 0)
        }
    }
}
