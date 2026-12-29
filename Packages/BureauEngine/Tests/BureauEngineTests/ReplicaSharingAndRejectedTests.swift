import BureauCore
import Foundation
import GRDB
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

    /// A paused agent's change can be sent again as a new op.
    @Test func retryingSendsANewOp() throws {
        let server = try ServerStore()
        let d = try Device("mac")
        let todo = RecordRef(.todo, .v7())
        try d.store.perform(.create(["title": "Water plants", "state": "open"]), on: todo)
        try d.push(to: server)
        try d.pull(from: server)

        let set = try d.store.perform(.set(["notes": "twice a week"]), on: todo)
        try d.store.acknowledge([set.id: .rejected(code: "agent_paused", reason: "agent paused")])
        let change = try #require(try d.store.rejectedChanges().first)
        #expect(change.kind == .set && change.canRetry && !change.kept)
        #expect(change.title == "Water plants" && change.text == "twice a week")
        #expect(try d.store.record(todo)?.fields["notes"] == nil)

        let again = try d.store.retryRejected(change.id)
        #expect(again.id != set.id && again.clock > set.clock && again.kind == set.kind)
        #expect(try d.store.rejectedChanges().isEmpty)
        #expect(try d.store.record(todo)?.fields["notes"] == "twice a week", "shown at once, like any local change")
        #expect(try d.push(to: server)[again.id]?.seq != nil)
    }

    /// What's sent again after the device is allowed more is newer than everything that came with the news.
    @Test func changesSentAgainAreNewerThanWhatCameWithTheWiderScope() throws {
        let server = try ServerStore()
        let work = UUID(), home = UUID()
        let phone = try Device("phone")
        var workMac = try Device("work-mac", scope: Scope(areas: [work]))
        try phone.store.perform(.create(["title": "Work"]), on: RecordRef(.area, work))
        try phone.store.perform(.create(["title": "Home"]), on: RecordRef(.area, home))
        try phone.push(to: server)
        try workMac.pull(from: server)
        let todo = RecordRef(.todo, .v7())
        try workMac.store.perform(.create(["title": "Dentist", "state": "open", "area": .ref(home)]), on: todo)
        try workMac.push(to: server)
        #expect(try workMac.store.pending().isEmpty)

        phone.wall.ms += 60_000
        let later = try phone.store.perform(.set(["title": "House"]), on: RecordRef(.area, home))
        try phone.push(to: server)
        workMac.principal = .device(name: "work-mac", scope: .all)
        try workMac.pull(from: server)
        let again = try #require(try workMac.store.pending().first { $0.record == todo })
        #expect(again.clock > later.clock)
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

/// A record the server refuses to create exists only here, so it stays until I do something about it.
@Suite struct ReplicaRefusedCreates {
    let work = UUID()

    /// A server with the Work area, and a device that syncs only that.
    func limited(_ scope: Scope? = nil) throws -> (ServerStore, Device) {
        let server = try ServerStore()
        let owner = try Device("owner")
        try owner.store.perform(.create(["title": "Work"]), on: RecordRef(.area, work))
        try owner.push(to: server)
        let mac = try Device("work-mac", scope: scope ?? Scope(areas: [work]))
        try mac.pull(from: server)
        return (server, mac)
    }

    @Test func theDeviceLearnsItsScope() throws {
        let (_, mac) = try limited()
        #expect(try mac.store.scope() == Scope(areas: [work]))
        #expect(try Device("new").store.scope() == nil)
        // From a server that doesn't say, or to a client that doesn't know.
        let old = try JSONDecoder().decode(PullResponse.self, from: Data(#"{"records":[],"hidden":[],"cursor":3,"more":false,"resyncRequired":false}"#.utf8))
        #expect(old.scope == nil)
        try mac.store.apply(old)
        #expect(try mac.store.scope() == Scope(areas: [work]))
    }

    /// What's in a refused folder was refused with it, and goes when it does: the folder before those in it, whichever was made first.
    @Test func aRefusedFolderGoesWithWhatsInIt() throws {
        let (server, mac) = try limited()
        let inner = RecordRef(.folder, .v7()), outer = RecordRef(.folder, .v7()), note = RecordRef(.note, .v7())
        try mac.store.perform(.create(["title": "Inner"]), on: inner)
        try mac.store.perform(.create(["title": "Outer"]), on: outer)
        try mac.store.perform(.set(["folder": .ref(outer.id)]), on: inner)
        try mac.store.perform(.create(["title": "Idea", "kind": "note", "body": "", "folder": .ref(inner.id)]), on: note)
        try mac.push(to: server); try mac.pull(from: server)
        try mac.push(to: server); try mac.pull(from: server)
        #expect(try [inner, outer, note].allSatisfy { try server.record($0) == nil } && Set(mac.store.rejectedChanges().map(\.record)) == [inner, outer, note])
        #expect(try mac.store.rejectedChanges().contains { $0.record == outer && $0.text == "Outer" })
        try mac.store.perform(.set(["area": .ref(work)]), on: outer)
        try mac.push(to: server); try mac.pull(from: server)
        #expect(try mac.store.rejectedChanges().isEmpty)
        #expect(try server.record(inner)?.fields["folder"] == .ref(outer.id) && server.record(note)?.fields["folder"] == .ref(inner.id))
    }

    @Test func aRefusedCreateStaysAndMovingItSyncsIt() throws {
        let (server, mac) = try limited()
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Idea", "state": "open"]), on: todo)
        try mac.push(to: server); try mac.pull(from: server)
        #expect(try mac.store.record(todo)?.fields["title"] == "Idea")
        #expect(try mac.store.search("idea") == [todo])
        let change = try #require(try mac.store.rejectedChanges().first)
        #expect(change.kept && change.title == "Idea" && change.kind == .create && !change.reason.contains("Idea"))

        // Editing it where it is sends it again, once, and it stays.
        try mac.store.perform(.set(["notes": "more"]), on: todo)
        try mac.push(to: server)
        #expect(try mac.store.unconfirmedCount() == 0 && mac.store.rejectedChanges().map(\.text) == ["Idea\nmore"])

        try mac.store.perform(.set(["area": .ref(work)]), on: todo)
        try mac.push(to: server); try mac.pull(from: server)
        let stored = try #require(try server.record(todo))
        #expect(stored.fields["title"] == "Idea" && stored.fields["notes"] == "more" && !stored.deleted)
        #expect(try mac.store.rejected().isEmpty && mac.store.unconfirmedCount() == 0)
        #expect(try mac.store.record(todo) == stored)
    }

    /// Made in the Inbox and moved before the first sync: the server refuses the create for where it began.
    @Test(arguments: [false, true]) func movedBeforeItWasRefused(whileSending: Bool) throws {
        let (server, mac) = try limited()
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Idea", "state": "open"]), on: todo)
        if whileSending {
            let results = try server.push(mac.store.pending(), as: mac.principal)
            try mac.store.perform(.set(["area": .ref(work)]), on: todo)
            try mac.store.acknowledge(results)
        } else {
            try mac.store.perform(.set(["area": .ref(work)]), on: todo)
            try mac.push(to: server)
        }
        #expect(try mac.store.rejected().isEmpty)
        try mac.push(to: server); try mac.pull(from: server)
        #expect(try server.record(todo)?.fields["area"] == .ref(work))
        #expect(try mac.store.unconfirmedCount() == 0 && mac.store.rejected().isEmpty)
    }

    @Test func aProjectTakesItsRefusedTodosWithIt() throws {
        let (server, mac) = try limited()
        let project = RecordRef(.project, .v7()), todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Loose", "status": "open"]), on: project)
        try mac.store.perform(.create(["title": "In it", "state": "open", "project": .ref(project.id)]), on: todo)
        try mac.push(to: server)
        #expect(try mac.store.rejectedChanges().count == 2)
        try mac.store.perform(.set(["area": .ref(work)]), on: project)
        try mac.push(to: server); try mac.pull(from: server)
        #expect(try server.record(todo) != nil && server.record(project) != nil)
        #expect(try mac.store.rejected().isEmpty && mac.store.unconfirmedCount() == 0)
    }

    @Test func deletingGoesToTheTrashAndPurgingLeavesNothing() throws {
        let (server, mac) = try limited()
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Idea", "state": "open"]), on: todo)
        try mac.push(to: server)
        try mac.store.perform(.delete, on: todo)
        #expect(try mac.store.record(todo)?.deleted == true && mac.store.rejectedChanges().isEmpty)
        #expect(try mac.store.unconfirmedCount() == 0, "nothing worth sending")
        try mac.store.perform(.restore, on: todo)
        try mac.push(to: server)
        #expect(try mac.store.record(todo)?.deleted == false && mac.store.rejectedChanges().count == 1)

        try mac.store.perform(.delete, on: todo)
        try mac.store.perform(.purge, on: todo)
        #expect(try mac.store.record(todo) == nil && mac.store.rejected().isEmpty && mac.store.unconfirmedCount() == 0)
    }

    @Test func aWiderScopeSendsThemByItself() throws {
        var (server, mac) = try limited()
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Idea", "state": "open"]), on: todo)
        try mac.push(to: server)
        mac.principal = .device(name: "work-mac", scope: .all)
        // Any later change brings a pull, and the scope with it.
        try mac.pull(from: server)
        try mac.push(to: server)
        #expect(try server.record(todo) != nil && mac.store.rejected().isEmpty)
    }

    /// Captures an earlier version refused and hid come back into view.
    @Test func upgradingBringsBackHiddenOnes() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "bureau-upgrade-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let todo = RecordRef(.todo, .v7())
        let op = Op(actor: .user(device: "mac"), record: todo, kind: .create(["title": "Lost", "state": "open"]), clock: HLC(millis: 5, counter: 0, node: "n"))
        do {
            let db = try DatabaseQueue(path: path)
            try ReplicaStore.migrator.migrate(db, upTo: "v2")
            try db.write { try $0.execute(sql: "INSERT INTO rejected (op_id, op, code, reason) VALUES (?, ?, 'not_found', 'out of scope')",
                                          arguments: [op.id.uuidString, JSON.encode(op)]) }
        }
        let store = try ReplicaStore(path: path, actor: .user(device: "mac"), node: "n")
        #expect(try store.record(todo)?.fields["title"] == "Lost")
        #expect(try store.rejectedChanges().map(\.kept) == [true])
    }
}

/// A device whose clock was wrong for a while.
@Suite struct ReplicaClockRecovery {
    let real: UInt64 = 1_800_000_000_000
    var now: Date { Date(timeIntervalSince1970: Double(real) / 1000) }

    func sync(_ d: Device, _ server: ServerStore) throws {
        for _ in 0..<2 { try d.store.acknowledge(server.push(d.store.pending(), as: d.principal, now: now)) }
        try d.pull(from: server)
    }

    @Test func recoversOnceTheClockIsRight() throws {
        let server = try ServerStore()
        let mac = try Device("mac"), phone = try Device("phone")
        mac.wall.ms = real; phone.wall.ms = real
        let shared = RecordRef(.todo, .v7()), early = RecordRef(.todo, .v7()), late = RecordRef(.todo, .v7())
        try phone.store.perform(.create(["title": "Shared", "state": "open"]), on: shared)
        try sync(phone, server); try sync(mac, server)

        mac.wall.ms = real + 86_400_000
        try mac.store.perform(.create(["title": "Made while wrong", "state": "open"]), on: early)
        try mac.store.perform(.set(["title": "Mine"]), on: shared)
        // Refused while the clock is still wrong: held and shown, not refused.
        #expect(try mac.store.acknowledge(server.push(mac.store.pending(), as: mac.principal, now: now)))
        #expect(try mac.store.rejected().isEmpty && mac.store.pending().count == 2)

        mac.wall.ms = real + 1000
        try mac.store.perform(.set(["title": "Made while wrong, then edited"]), on: early)
        try mac.store.perform(.create(["title": "Made after", "state": "open"]), on: late)
        let before = try mac.store.records().map(\.fields)
        try sync(mac, server)
        #expect(try mac.store.records().map(\.fields) == before)
        #expect(try mac.store.unconfirmedCount() == 0 && mac.store.rejected().isEmpty)
        #expect(try server.record(early)?.fields["title"] == "Made while wrong, then edited")
        #expect(try server.record(shared)?.fields["title"] == "Mine" && server.record(late) != nil)
        #expect(try server.appliedOps().allSatisfy { $0.clock.millis <= real + HybridClock.maxSkewMillis })

        // And from then on, the right time, still after what other devices wrote.
        try sync(phone, server)
        let edit = try phone.store.perform(.set(["title": "Theirs"]), on: shared)
        try sync(phone, server); try sync(mac, server)
        let last = try mac.store.perform(.set(["title": "Mine again"]), on: shared)
        #expect(last.clock > edit.clock && last.clock.millis < real + 60_000)
        try sync(mac, server)
        #expect(try server.record(shared)?.fields["title"] == "Mine again")
    }

    /// Clocks that jump ahead and back while devices edit the same things, with replies lost: everything still
    /// arrives and every replica ends up the same.
    @Test(arguments: 1...UInt64(histories(30))) func devicesConvergeThroughClockErrors(seed: UInt64) throws {
        var rng = Rng(state: seed &* 0x9E37_79B9_7F4A_7C15)
        let server = try ServerStore()
        let devices = try (0..<3).map { try Device("d\($0)") }
        var time = real, made = 0
        func push(_ d: Device, loseReply: Bool = false) throws {
            let results = try server.push(d.store.pending(), as: d.principal, now: Date(timeIntervalSince1970: Double(time) / 1000))
            if !loseReply { try d.store.acknowledge(results) }
        }
        for step in 0..<150 {
            time += UInt64.random(in: 0...20_000, using: &rng)
            let d = devices[Int.random(in: 0..<3, using: &rng)]
            // Mostly right, sometimes hours ahead.
            d.wall.ms = time + (Int.random(in: 0..<4, using: &rng) == 0 ? 3_600_000 * UInt64.random(in: 1...30, using: &rng) : 0)
            let todos = try d.store.records(.todo).map(\.ref)
            switch Int.random(in: 0..<6, using: &rng) {
            case 0, 1:
                try d.store.perform(.create(["title": .string("t\(step)"), "state": "open"]), on: RecordRef(.todo, .v7()))
                made += 1
            case 2 where !todos.isEmpty, 3 where !todos.isEmpty:
                try d.store.perform(.set(["title": .string("\(d.name) \(step)")]), on: todos.randomElement(using: &rng)!)
            case 4: try push(d, loseReply: true)
            default: try push(d); try d.pull(from: server)
            }
        }
        for _ in 0..<3 { for d in devices { d.wall.ms = time; try push(d); try d.pull(from: server) } }
        let truth = try server.allRecords().sorted { $0.ref.id.uuidString < $1.ref.id.uuidString }
        #expect(truth.count == made)
        for d in devices {
            #expect(try d.store.unconfirmedCount() == 0 && d.store.rejected().isEmpty)
            #expect(try d.store.records().map(\.fields) == truth.map(\.fields))
        }
    }

    /// Note edits aren't applied twice, and typing continues.
    @Test func noteEditsSurviveIt() throws {
        let server = try ServerStore()
        let mac = try Device("mac")
        mac.wall.ms = real
        let note = RecordRef(.note, .v7())
        try mac.store.perform(.create(["kind": "note", "body": "one\n"]), on: note)
        try sync(mac, server)
        mac.wall.ms = real + 86_400_000
        try mac.store.editNote(note, body: "one\ntwo\n")
        try mac.store.acknowledge(server.push(mac.store.pending(), as: mac.principal, now: now))
        mac.wall.ms = real
        try mac.store.editNote(note, body: "one\ntwo\nthree\n")
        try sync(mac, server)
        #expect(try server.record(note)?.fields["body"] == "one\ntwo\nthree\n")
        #expect(try mac.store.record(note)?.fields["body"] == "one\ntwo\nthree\n")
    }
}
