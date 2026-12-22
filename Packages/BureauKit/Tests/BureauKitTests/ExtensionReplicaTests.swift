import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// What an app extension does with the app's replica: reading only what's open, and sending what it changed.
@MainActor
struct ExtensionReplicaTests {
    private func library(doneSince: Date? = nil, store: ReplicaStore) -> Library { Library(store: store, doneSince: doneSince) }

    @Test func onlyOpenAndJustDoneToDosAreRead() throws {
        let store = try ReplicaStore(actor: .user(device: "phone"), node: "phone")
        let all = library(store: store)
        let project = try #require(all.addProject("Garden", area: nil))
        let open = try #require(all.addTodo("open", at: .project(project)))
        let old = try #require(all.addTodo("old", at: .inbox)), recent = try #require(all.addTodo("recent", at: .inbox))
        all.now = { Date(timeIntervalSinceNow: -7 * 86_400) }
        all.complete(old)
        all.now = { Date() }
        all.complete(recent)

        let since = Date(timeIntervalSinceNow: -60)
        let snapshot = try LibrarySnapshot.open(in: store, doneSince: since)
        #expect(Set(snapshot.todos.map(\.id)) == [open, recent])
        #expect(snapshot.projects.map(\.id) == [project])
        #expect(library(doneSince: since, store: store).snapshot == snapshot)
        #expect(all.snapshot.todos.count == 3)
    }

    @Test func aRepeatingToDoCompletedWithTheLogbookLeftOutMakesItsNextCopy() throws {
        let store = try ReplicaStore(actor: .user(device: "phone"), node: "phone")
        let small = library(doneSince: Date(timeIntervalSinceNow: -60), store: store)
        let rule = try #require(RepeatRule.parse("every day")?.value)
        let id = try #require(small.addTodo("water", at: .today(evening: false), fields: ["repeat": rule]))
        small.complete(id)
        let open = library(store: store).snapshot.todos.filter(\.isOpen)
        #expect(open.map(\.title) == ["water"])
        #expect(open.first?.when == small.today.adding(days: 1))
    }

    @Test func sendingEmptiesTheOutboxAndLeavesTheCursorAlone() async throws {
        let server = try ServerStore()
        let device = try SyncDevice("phone", server: server)
        let transport = LocalTransport(server: server, principal: .device(name: "phone", scope: .all), control: device.control)
        let id = try #require(library(store: device.store).addTodo("from the share sheet", at: .inbox))
        try await device.store.sendOutbox(to: transport)
        #expect(try server.allRecords().map(\.ref.id) == [id])
        #expect(try device.store.pending().isEmpty)
        #expect(try device.store.cursor() == 0)
        // The app's next sync finds nothing left to do.
        await device.engine.syncNow()
        #expect(try syncConverged([device], with: server))
    }

    @Test func whatCannotBeSentStaysForTheApp() async throws {
        let server = try ServerStore()
        let device = try SyncDevice("phone", server: server)
        device.control.offline = true
        let transport = LocalTransport(server: server, principal: .device(name: "phone", scope: .all), control: device.control)
        library(store: device.store).addTodo("offline", at: .inbox)
        await #expect(throws: URLError.self) { try await device.store.sendOutbox(to: transport) }
        device.control.offline = false
        await device.engine.syncNow()
        #expect(try syncConverged([device], with: server))
    }
}
