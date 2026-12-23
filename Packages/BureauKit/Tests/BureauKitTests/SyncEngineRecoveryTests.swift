import BureauClient
import BureauCore
import BureauEngine
import Foundation
import Synchronization
import Testing
@testable import BureauKit

/// A transport around a `LocalTransport` with the misbehaviours the recovery tests need.
final class ScriptedTransport: SyncTransport {
    struct State {
        /// Each push is answered for at most this many ops; the rest the server never sees.
        var answerAtMost: Int?
        var pushes = 0
        /// The next wait runs this long without noticing cancellation, then answers, and arms `failNextCall`.
        var slowWaitMillis: Int?
        var waitStarted = false
        var failNextCall = false
        /// The next this many calls are refused with 429 and this `Retry-After`.
        var rateLimited = 0
        var retryAfter: Int?
        /// A push with more text than this in its ops is too big for the server.
        var maxText: Int?
        /// As a server from before reviews: one in a push makes it unreadable.
        var isOld = false
        /// The size of each push the server took.
        var sizes: [Int] = []
    }

    let base: LocalTransport
    let state = Mutex(State())

    init(server: ServerStore, device: String, scope: Scope = .all) {
        base = LocalTransport(server: server, principal: .device(name: device, scope: scope), control: TransportControl())
    }

    private func failIfArmed() throws {
        let limited: Int?? = state.withLock { s in
            guard s.rateLimited > 0 else { return nil }
            s.rateLimited -= 1
            return .some(s.retryAfter)
        }
        if let limited { throw SealedClient.Failure.rateLimited(retryAfter: limited) }
        let fail = state.withLock { s in defer { s.failNextCall = false }; return s.failNextCall }
        if fail { throw SealedClient.Failure.server(status: 500, error: nil) }
    }

    func push(_ request: PushRequest) async throws -> PushResponse {
        try failIfArmed()
        let text = request.ops.map { if case .create(let f) = $0.kind { f["title"]?.string?.count ?? 0 } else { 0 } }.reduce(0, +)
        if let most = state.withLock({ $0.maxText }), text > most { throw SealedClient.Failure.transport(status: 413) }
        if state.withLock({ $0.isOld }), request.ops.contains(where: { if case .review = $0.kind { true } else { false } }) {
            throw SealedClient.Failure.server(status: 400, error: "bad request body")
        }
        let limit = state.withLock { s in s.pushes += 1; s.sizes.append(request.ops.count); return s.answerAtMost }
        guard let limit else { return try await base.push(request) }
        return try await base.push(PushRequest(ops: Array(request.ops.prefix(limit)), seen: request.seen))
    }

    func pull(_ request: PullRequest) async throws -> PullResponse {
        try failIfArmed()
        return try await base.pull(request)
    }

    func wait(since: Int64) async throws -> WaitResponse {
        let slow = state.withLock { s in defer { s.slowWaitMillis = nil }; s.waitStarted = true; return s.slowWaitMillis }
        guard let slow else { return try await base.wait(since: since) }
        // Finishes even if cancelled meanwhile, like a response already on its way back.
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(slow)) { c.resume() }
        }
        state.withLock { $0.failNextCall = true }
        return WaitResponse(changed: true, seq: since)
    }
}

func scriptedEngine(_ store: ReplicaStore, _ transport: ScriptedTransport,
                    configure: (inout SyncEngine.Configuration) -> Void = { _ in }) -> SyncEngine {
    var configuration = SyncEngine.Configuration()
    configuration.watchesNetwork = false
    configuration.debounce = .milliseconds(1)
    configuration.sleep = { _ in try await Task.sleep(for: .milliseconds(5)) }
    configure(&configuration)
    return SyncEngine(store: store, transport: transport, configuration: configuration)
}

@Suite struct SyncEngineRecovery {
    /// A server that answers only part of a batch gets the rest straight away, in the same pass.
    @Test func aPartlyAnsweredPushKeepsPushing() async throws {
        let server = try ServerStore()
        let store = try ReplicaStore(actor: .user(device: "mac"), node: "mac")
        let transport = ScriptedTransport(server: server, device: "mac")
        transport.state.withLock { $0.answerAtMost = 3 }
        let engine = scriptedEngine(store, transport) { $0.pushBatch = 5 }
        for i in 0..<7 { try store.perform(.create(["title": .string("todo \(i)"), "state": "open"]), on: RecordRef(.todo, .v7())) }

        await engine.syncNow()
        // 5 sent, 3 answered; then 4 sent, a short batch, 3 answered; then the last one.
        #expect(try server.allRecords().count == 7)
        #expect(try store.unconfirmedCount() == 0)
        #expect(transport.state.withLock { $0.pushes } == 3)
        #expect(engine.currentStatus.phase == .idle && engine.currentStatus.unconfirmed == 0)
    }

    /// A kick that lands after the long poll has already answered must not excuse the next real failure: it's reported
    /// and backed off like any other.
    @Test func aLateInterruptDoesntSwallowTheNextFailure() async throws {
        let server = try ServerStore()
        let store = try ReplicaStore(actor: .user(device: "mac"), node: "mac")
        let transport = ScriptedTransport(server: server, device: "mac")
        let recorder = SleepRecorder()
        let engine = scriptedEngine(store, transport) { c in
            c.sleep = { recorder.record($0); try await Task.sleep(for: .milliseconds(5)) }
        }
        await engine.syncNow()
        transport.state.withLock { $0.slowWaitMillis = 150; $0.waitStarted = false }
        let errors = Mutex<[String]>([])
        let watcher = Task {
            for await status in engine.statusUpdates { if let e = status.lastError { errors.withLock { $0.append(e) } } }
        }
        defer { watcher.cancel() }

        await engine.start()
        try await syncEventually("the slow wait") { transport.state.withLock { $0.waitStarted } }
        try await Task.sleep(for: .milliseconds(20))
        await engine.kick()
        try await syncEventually("the failure to back off") { recorder.count >= 1 }
        #expect(errors.withLock { $0.contains("The server answered with an error (500).") })
        try await syncEventually("recovery") { engine.currentStatus.phase == .idle && engine.currentStatus.lastError == nil }
        await engine.stop()
    }

    /// A 429 waits at least as long as the server's `Retry-After`, longer than the usual first backoff, then recovers.
    @Test func rateLimitingBacksOffForRetryAfter() async throws {
        let server = try ServerStore()
        let store = try ReplicaStore(actor: .user(device: "mac"), node: "mac")
        let transport = ScriptedTransport(server: server, device: "mac")
        transport.state.withLock { $0.rateLimited = 2; $0.retryAfter = 42 }
        let recorder = SleepRecorder()
        let engine = scriptedEngine(store, transport) { c in
            c.sleep = { recorder.record($0); try await Task.sleep(for: .milliseconds(5)) }
        }
        try store.perform(.create(["title": "x", "state": "open"]), on: RecordRef(.todo, .v7()))
        await engine.syncNow()
        #expect(engine.currentStatus.phase == .offline)
        #expect(engine.currentStatus.lastError == "The server asked Bureau to slow down; it will try again shortly.")

        await engine.start()
        try await syncEventually("recovery") { engine.currentStatus.phase == .idle && engine.currentStatus.lastError == nil }
        await engine.stop()
        #expect(recorder.all.first == .seconds(42))
        #expect(try store.unconfirmedCount() == 0)
    }

    @Test func stopWaitsForThePassInProgress() async throws {
        let server = try ServerStore()
        let mac = try SyncDevice("mac", server: server)
        try mac.store.perform(.create(["title": "x", "state": "open"]), on: RecordRef(.todo, .v7()))
        await mac.engine.start()
        await mac.engine.stop()
        let calls = mac.control.calls
        try await Task.sleep(for: .milliseconds(100))
        #expect(mac.control.calls == calls, "nothing is still syncing after stop returns")
        #expect(await !mac.engine.isRunning)
    }

    @Test func refusedChangesCanBeListedDismissedAndRetried() async throws {
        let server = try ServerStore()
        let mac = try SyncDevice("mac", server: server)
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Private title", "state": "open"]), on: todo)
        await mac.engine.syncNow()

        // Refused twice by hand: once for good, once only for now.
        let bad = try mac.store.perform(.set(["notes": "one"]), on: todo)
        let later = try mac.store.perform(.set(["notes": "two"]), on: todo)
        _ = try mac.store.pending()
        try mac.store.acknowledge([bad.id: .rejected(code: "forbidden", reason: "forbidden: Private title"),
                                   later.id: .rejected(code: "agent_paused", reason: "agent is paused")])
        await mac.engine.kick()
        #expect(mac.engine.currentStatus.rejectedCount == 2)
        let changes = try mac.engine.rejectedChanges()
        #expect(changes.map(\.id) == [bad.id, later.id])
        #expect(changes.map(\.canRetry) == [false, true])
        #expect(changes.allSatisfy { $0.record == todo && $0.kind == .set && !$0.reason.contains("Private") })

        try await mac.engine.dismissRejected([bad.id])
        #expect(mac.engine.currentStatus.rejectedCount == 1)
        try await mac.engine.retryRejected(later.id)
        #expect(mac.engine.currentStatus.rejectedCount == 0 && mac.engine.currentStatus.unconfirmed == 1)
        await mac.engine.syncNow()
        #expect(try server.record(todo)?.fields["notes"] == "two")
        #expect(try mac.engine.rejectedChanges().isEmpty)
    }
}

@Suite struct SyncEngineBackoff {
    /// After Sync Now gets through, the loop doesn't sleep out the rest of a long backoff: changes go at once. Also when
    /// it was stopped and started, with the first backoff ending after the second began.
    @Test(arguments: [false, true]) func syncNowEndsABackoff(restarted: Bool) async throws {
        let server = try ServerStore()
        let store = try ReplicaStore(actor: .user(device: "mac"), node: "mac")
        let transport = ScriptedTransport(server: server, device: "mac"), sleeps = Mutex(0)
        transport.state.withLock { $0.failNextCall = true }
        let engine = scriptedEngine(store, transport) { c in
            c.sleep = { _ in
                sleeps.withLock { $0 += 1 }
                try? await Task.sleep(for: .seconds(3600))
                // Takes a moment to notice it was cancelled.
                await withCheckedContinuation { k in DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { k.resume() } }
            }
        }
        func sleeping(_ n: Int) async throws { while sleeps.withLock({ $0 }) < n { try await Task.sleep(for: .milliseconds(2)) } }
        await engine.start()
        try await sleeping(1)
        if restarted {
            await engine.stop()
            transport.state.withLock { $0.failNextCall = true }
            await engine.start()
            try await sleeping(2)
            try await Task.sleep(for: .milliseconds(200))
        }
        await engine.syncNow()
        let todo = RecordRef(.todo, .v7())
        try store.perform(.create(["title": "Soon", "state": "open"]), on: todo)
        await engine.kick()
        for _ in 0..<200 where try server.record(todo) == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try server.record(todo) != nil)
        await engine.stop()
    }
}

@Suite struct SyncEngineRefusals {
    /// A batch over the server's size limit goes in smaller ones, and one change that's too big by itself doesn't
    /// hold up the rest, or disappear.
    @Test func bigPushesAreSplit() async throws {
        let server = try ServerStore()
        let store = try ReplicaStore(actor: .user(device: "mac"), node: "mac")
        let transport = ScriptedTransport(server: server, device: "mac")
        transport.state.withLock { $0.maxText = 300 }
        for i in 0..<20 {
            try store.perform(.create(["title": .string(String(repeating: "x", count: i == 7 ? 400 : 50)), "state": "open"]), on: RecordRef(.todo, .v7()))
        }
        let engine = scriptedEngine(store, transport)
        await engine.syncNow()
        #expect(engine.currentStatus.phase == .idle && engine.currentStatus.rejectedCount == 1)
        #expect(try server.allRecords().count == 19 && store.records(.todo).count == 20)
        #expect(transport.state.withLock { $0.sizes.max() ?? 0 } > 1)
        #expect(try store.rejectedChanges().first?.reason == "The change is too big to send.")
    }

    @Test func aChangeAnOldServerCantReadDoesntHoldUpTheRest() async throws {
        let server = try ServerStore(), store = try ReplicaStore(actor: .user(device: "mac"), node: "mac")
        let transport = ScriptedTransport(server: server, device: "mac"), note = RecordRef(.note, .v7())
        transport.state.withLock { $0.isOld = true }
        try store.perform(.create(["kind": "note", "body": "a"]), on: note)
        try store.perform(.review(revision: 0, decision: .keep), on: note)
        try store.perform(.create(["title": "after", "state": "open"]), on: RecordRef(.todo, .v7()))
        let engine = scriptedEngine(store, transport)
        await engine.syncNow()
        #expect(engine.currentStatus.phase == .idle && engine.currentStatus.rejectedCount == 1)
        #expect(try server.allRecords().count == 2)
        #expect(try store.rejectedChanges().first?.reason == "The server needs an update before it can take this change.")
    }

    final class Clock: Sendable {
        let ms = Mutex(HybridClock.systemMillis())
        func add(_ d: Int64) { ms.withLock { $0 = UInt64(Int64($0) + d) } }
    }

    /// While this device's clock is wrong, changes wait here and the engine gives up rather than spinning; once it's
    /// right they go by themselves.
    @Test func aWrongClockHoldsChangesUntilItsRight() async throws {
        let server = try ServerStore(), clock = Clock()
        clock.add(86_400_000)
        let store = try ReplicaStore(actor: .user(device: "mac"), node: "mac", wallClock: { clock.ms.withLock { $0 } })
        let transport = ScriptedTransport(server: server, device: "mac")
        let engine = scriptedEngine(store, transport)
        let todo = RecordRef(.todo, .v7())
        try store.perform(.create(["title": "Kept", "state": "open"]), on: todo)
        await engine.syncNow()
        #expect(engine.currentStatus.phase == .offline && engine.currentStatus.lastError?.contains("clock") == true)
        #expect(engine.currentStatus.rejectedCount == 0 && engine.currentStatus.unconfirmed == 1)
        #expect(transport.state.withLock { $0.pushes } == 2)
        #expect(try store.record(todo) != nil)

        clock.add(-86_400_000)
        await engine.syncNow()
        #expect(engine.currentStatus.phase == .idle && engine.currentStatus.unconfirmed == 0)
        #expect(try server.record(todo) != nil)
    }

    /// The review's case: a work Mac without the Inbox. New things go to a list it syncs, and what it can't send stays.
    @MainActor @Test func aLimitedDeviceFilesNewThingsWhereTheySync() async throws {
        let server = try ServerStore()
        let owner = Library(store: try ReplicaStore(actor: .user(device: "owner"), node: "owner"))
        let work = try #require(owner.addArea("Work")), home = try #require(owner.addArea("Home"))
        try owner.store.acknowledge(server.push(owner.store.pending(), as: .device(name: "owner", scope: .all)))

        let library = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac"))
        let engine = scriptedEngine(library.store, ScriptedTransport(server: server, device: "mac", scope: Scope(areas: [work])))
        #expect(library.unfiledHome == nil, "not known yet")
        let early = try #require(library.addTodo("Before the first sync", at: .inbox))
        await engine.syncNow()
        library.reload()
        #expect(library.snapshot.todo(early) != nil && engine.currentStatus.rejectedCount == 1)
        #expect(library.unfiledHome == .area(work) && library.unfiledHomeTitle == "Work")
        #expect(library.syncedLists().map(\.title) == ["Work"] && library.snapshot.areas.allSatisfy { $0.id != home })

        let idea = try #require(library.addTodo("Idea", at: .inbox)), today = try #require(library.addTodo("Now", at: .today(evening: false)))
        let project = try #require(library.addProject("Launch", area: nil))
        library.move([early], to: .area(work))
        await engine.syncNow()
        #expect(engine.currentStatus.rejectedCount == 0 && engine.currentStatus.unconfirmed == 0)
        for id in [idea, today, early] { #expect(try server.record(RecordRef(.todo, id))?.fields["area"] == .ref(work)) }
        #expect(try server.record(RecordRef(.project, project)) != nil)
        #expect(library.list(.today).allTodos.map(\.id) == [today])
    }
}
