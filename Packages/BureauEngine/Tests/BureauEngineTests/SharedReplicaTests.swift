import BureauCore
import Foundation
import Testing
@testable import BureauEngine

/// One replica opened twice, as an iOS app and its extensions open the file in their app group. One at a
/// time, since suspending reaches every shared replica in the process.
@Suite(.serialized) struct SharedReplicaTests {
    let path = FileManager.default.temporaryDirectory.appending(path: "shared-\(UUID().uuidString).sqlite").path

    private func open(wallClock: @escaping @Sendable () -> UInt64 = HybridClock.systemMillis) throws -> ReplicaStore {
        try ReplicaStore(path: path, actor: .user(device: "phone"), node: "phone", shared: true, wallClock: wallClock)
    }

    private func add(_ title: String, to store: ReplicaStore) throws -> Op {
        try store.perform(.create(["title": .string(title), "state": "open"]), on: RecordRef(.todo, .v7()))
    }

    @Test func writingAtOnceNeverRepeatsAClockOrLosesAChange() async throws {
        // Both run on the same frozen time, so only the stored clock can keep them apart.
        let stores = [try open(wallClock: { 1_000 }), try open(wallClock: { 1_000 })]
        let clocks = try await withThrowingTaskGroup(of: [HLC].self) { group in
            for store in stores {
                group.addTask { try (0..<60).map { try add("to-do \($0)", to: store).clock } }
            }
            return try await group.reduce(into: []) { $0 += $1 }
        }
        #expect(Set(clocks).count == 120)
        for store in stores {
            #expect(try store.records(.todo).count == 120)
            #expect(try store.pending().count == 120)
        }
        #expect(try stores[0].pending().map(\.clock) == clocks.sorted())
    }

    #if canImport(Darwin)
    // Processes take turns through NSFileCoordinator, which only Apple platforms have, and only iOS shares a replica.
    @Test func openingAtOnceSetsTheFileUpOnce() async throws {
        let path = path
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<6 {
                group.addTask {
                    let store = try ReplicaStore(path: path, actor: .user(device: "phone"), node: "phone", shared: true)
                    _ = try store.perform(.create(["title": .string("\(i)"), "state": "open"]), on: RecordRef(.todo, .v7()))
                }
            }
            try await group.waitForAll()
        }
        #expect(try open().records(.todo).count == 6)
    }
    #endif

    @Test func aSuspendedReplicaReadsButTakesNoLocks() throws {
        let store = try open()
        let before = try add("before", to: store)
        ReplicaStore.suspendAll()
        #expect(throws: (any Error).self) { try add("while suspended", to: store) }
        #expect(try store.record(before.record) != nil)
        ReplicaStore.resumeAll()
        _ = try add("after", to: store)
        #expect(try store.records(.todo).count == 2)
    }

    @Test func aClosedReplicaLeavesItsChanges() throws {
        let store = try open()
        _ = try add("kept", to: store)
        try store.close()
        #expect(throws: (any Error).self) { try add("after closing", to: store) }
        #expect(try open().records(.todo).count == 1)
    }
}
