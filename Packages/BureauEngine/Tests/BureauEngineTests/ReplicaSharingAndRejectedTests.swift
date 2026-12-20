import BureauCore
import Foundation
import Testing
@testable import BureauEngine

/// `bureau` commands, `bureau mcp` and the app can open one replica file at the same time.
@Suite struct ReplicaSharedFile {
    func temporaryPath() -> String {
        FileManager.default.temporaryDirectory.appending(path: "bureau-replica-\(UUID().uuidString).sqlite").path
    }

    /// Two stores on one file with the same frozen wall clock, taking turns: each must pass the clock the other stored,
    /// so no clock repeats and none goes backwards.
    @Test func storesTakingTurnsNeverReuseAClock() throws {
        let path = temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let frozen: @Sendable () -> UInt64 = { 1_700_000_000_000 }
        let a = try ReplicaStore(path: path, actor: .user(device: "mac"), node: "n1", wallClock: frozen)
        let b = try ReplicaStore(path: path, actor: .user(device: "mac"), node: "n1", wallClock: frozen)
        let todo = RecordRef(.todo, .v7())
        try a.perform(.create(["title": "Shared", "state": "open"]), on: todo)
        var clocks: [HLC] = []
        for i in 0..<20 {
            let store = i.isMultiple(of: 2) ? b : a
            clocks.append(try store.perform(.set(["notes": .string("edit \(i)")]), on: todo).clock)
        }
        #expect(zip(clocks, clocks.dropFirst()).allSatisfy { $0 < $1 }, "each clock passes the one before, whichever store made it")
        let sent = try a.pending(limit: 100).map(\.clock)
        #expect(sent.count == 21 && zip(sent, sent.dropFirst()).allSatisfy { $0 < $1 })
    }

    /// Two stores writing at once from different threads: the busy timeout makes each wait for the other instead of
    /// failing, and the outbox's order is the clocks' order.
    @Test func concurrentWritersWaitAndKeepClocksInOrder() async throws {
        let path = temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let frozen: @Sendable () -> UInt64 = { 1_700_000_000_000 }
        let a = try ReplicaStore(path: path, actor: .user(device: "mac"), node: "n1", wallClock: frozen)
        let b = try ReplicaStore(path: path, actor: .user(device: "mac"), node: "n1", wallClock: frozen)
        let made = try await withThrowingTaskGroup(of: [HLC].self) { group in
            for store in [a, b] {
                group.addTask {
                    try (0..<50).map { i in
                        try store.perform(.create(["title": .string("item \(i)"), "state": "open"]), on: RecordRef(.todo, .v7())).clock
                    }
                }
            }
            return try await group.reduce(into: []) { $0 += $1 }
        }
        #expect(Set(made).count == 100, "no clock is issued twice")
        let sent = try a.pending(limit: 200).map(\.clock)
        #expect(sent.count == 100 && zip(sent, sent.dropFirst()).allSatisfy { $0 < $1 })
        #expect(try b.records(.todo).count == 100)
    }

    /// A store opened after another moved the clock on starts from the stored clock.
    @Test func aPullInOneStoreMovesTheOthersClock() throws {
        let path = temporaryPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let server = try ServerStore()
        let phone = try Device("phone")
        phone.wall.ms = 1_700_000_100_000
        let todo = RecordRef(.todo, .v7())
        try phone.store.perform(.create(["title": "From the phone", "state": "open"]), on: todo)
        try phone.push(to: server)

        let slow: @Sendable () -> UInt64 = { 1_700_000_000_000 }
        let a = try ReplicaStore(path: path, actor: .user(device: "mac"), node: "n1", wallClock: slow)
        let b = try ReplicaStore(path: path, actor: .user(device: "mac"), node: "n1", wallClock: slow)
        let page = try server.pull(PullRequest(since: 0, limit: 50), as: .device(name: "mac", scope: .all))
        try a.apply(page)
        let edit = try b.perform(.set(["title": "From the Mac"]), on: todo)
        #expect(edit.clock.millis >= 1_700_000_100_000, "b saw the clock a observed in the pull")
    }
}

@Suite struct ReplicaRejectedChanges {
    @Test func describesRefusalsWithoutContent() throws {
        let d = try Device("mac")
        let todo = RecordRef(.todo, .v7())
        let op = try d.store.perform(.create(["title": "Secret plans", "state": "open"]), on: todo)
        _ = try d.store.pending()
        try d.store.acknowledge([op.id: .rejected(code: "invalid", reason: "invalid: title Secret plans is too long")])

        let changes = try d.store.rejectedChanges()
        #expect(changes.count == 1)
        let change = try #require(changes.first)
        #expect(change.id == op.id && change.record == todo && change.kind == .create && change.code == "invalid")
        #expect(!change.reason.contains("Secret") && !change.canRetry)
        #expect(change.made == Date(timeIntervalSince1970: Double(op.clock.millis) / 1000))
        #expect(throws: OpError.self) { try d.store.retryRejected(op.id) }

        try d.store.dismissRejected([op.id, UUID()])
        #expect(try d.store.rejectedChanges().isEmpty && d.store.rejected().isEmpty)
    }

    /// A change refused because this device's clock was ahead is sent again as a new op once the clock is right.
    @Test func retryingSendsANewOp() throws {
        let server = try ServerStore()
        let d = try Device("mac")
        let todo = RecordRef(.todo, .v7())
        try d.store.perform(.create(["title": "Water plants", "state": "open"]), on: todo)
        try d.push(to: server)
        try d.pull(from: server)

        let early = Date(timeIntervalSince1970: Double(d.wall.ms) / 1000 - 3600)
        let set = try d.store.perform(.set(["notes": "twice a week"]), on: todo)
        try d.store.acknowledge(server.push(d.store.pending(), as: d.principal, now: early))
        let change = try #require(try d.store.rejectedChanges().first)
        #expect(change.kind == .set && change.canRetry && change.reason.contains("clock"))
        #expect(try d.store.record(todo)?.fields["notes"] == nil)

        let again = try d.store.retryRejected(change.id)
        #expect(again.id != set.id && again.clock > set.clock && again.kind == set.kind)
        #expect(try d.store.rejectedChanges().isEmpty)
        #expect(try d.store.record(todo)?.fields["notes"] == "twice a week", "shown at once, like any local change")
        let results = try d.push(to: server)
        #expect(results[again.id]?.seq != nil)
        try d.pull(from: server)
        #expect(try server.record(todo)?.fields["notes"] == "twice a week" && d.store.unconfirmedCount() == 0)
    }

    @Test func editsToARecordThatLeftScopeExplainWhy() throws {
        let server = try ServerStore()
        let work = UUID(), home = UUID()
        let phone = try Device("phone")
        var workMac = try Device("work-mac")
        workMac.principal = .device(name: "work-mac", scope: Scope(areas: [work]))
        try phone.store.perform(.create(["title": "Work"]), on: RecordRef(.area, work))
        try phone.store.perform(.create(["title": "Home"]), on: RecordRef(.area, home))
        let todo = RecordRef(.todo, .v7())
        try phone.store.perform(.create(["title": "Roadmap", "state": "open", "area": .ref(work)]), on: todo)
        try phone.push(to: server)
        try workMac.pull(from: server)

        try workMac.store.perform(.set(["notes": "draft"]), on: todo)
        try phone.pull(from: server)
        try phone.store.perform(.set(["area": .ref(home)]), on: todo)
        try phone.push(to: server)
        try workMac.pull(from: server)

        let change = try #require(try workMac.store.rejectedChanges().first)
        #expect(change.record == todo && change.kind == .set && change.code == "not_found" && !change.canRetry)
        #expect(change.reason == "The item moved out of the areas this device syncs.")
    }
}
