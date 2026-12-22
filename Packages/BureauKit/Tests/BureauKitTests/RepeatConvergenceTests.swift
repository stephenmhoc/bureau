import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// Two devices complete the same repeating to-do while apart. The next copy's id is derived from the original, so
/// both make the same record, and after sync there is one copy everywhere.
@MainActor
struct RepeatConvergenceTests {
    func sync(_ library: Library, _ server: ServerStore, as name: String) throws {
        let me = Principal.device(name: name, scope: .all)
        let store = library.store
        let ops = try store.pending()
        if !ops.isEmpty { try store.acknowledge(server.push(ops, as: me)) }
        var more = true
        while more {
            let page = try server.pull(PullRequest(since: try store.cursor()), as: me)
            try store.apply(page)
            more = page.more
        }
        library.reload()
    }

    func openCopies(_ library: Library) -> [Todo] { library.snapshot.todos.filter { $0.title == "water plants" && $0.isOpen } }

    @Test func completingOnTwoDevicesMakesOneCopy() throws {
        let server = try ServerStore()
        let mac = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac"))
        let phone = Library(store: try ReplicaStore(actor: .user(device: "phone"), node: "phone"))
        let rule = try #require(RepeatRule.parse("every 3 days"))
        let id = try #require(mac.addTodo("water plants", at: .today(evening: false), fields: ["repeat": rule.value]))
        try sync(mac, server, as: "mac")
        try sync(phone, server, as: "phone")
        #expect(phone.snapshot.todo(id) != nil)

        // Both complete it offline.
        mac.complete(id)
        phone.complete(id)
        #expect(openCopies(mac).map(\.id) == openCopies(phone).map(\.id))

        try sync(mac, server, as: "mac")
        try sync(phone, server, as: "phone")
        try sync(mac, server, as: "mac")

        let copies = try server.allRecords().filter { $0.ref.type == .todo && !$0.deleted && $0.fields["state"] == "open" }
        #expect(copies.count == 1)
        #expect(openCopies(mac).count == 1)
        #expect(openCopies(phone).count == 1)
        #expect(try phone.store.unconfirmedCount() == 0)
        #expect(try mac.store.rejected().isEmpty)
        // The phone's create of the copy reached a server that already had it. It changes nothing: the server keeps
        // the Mac's copy and the phone shows that, without calling it a refused change.
        #expect(try phone.store.rejected().isEmpty)
    }

    @Test func aDeviceThatAlreadyHasTheCopyDoesntMakeItAgain() throws {
        let server = try ServerStore()
        let mac = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac"))
        let phone = Library(store: try ReplicaStore(actor: .user(device: "phone"), node: "phone"))
        let rule = try #require(RepeatRule.parse("every day"))
        let id = try #require(mac.addTodo("water plants", at: .today(evening: false), fields: ["repeat": rule.value]))
        try sync(mac, server, as: "mac")
        try sync(phone, server, as: "phone")
        mac.complete(id)
        try sync(mac, server, as: "mac")
        try sync(phone, server, as: "phone")
        // The phone reopens and completes it again: the copy it pulled is untouched, so reopening takes it back and
        // completing brings the same record back.
        phone.reopen(id)
        #expect(openCopies(phone).map(\.id) == [id])
        phone.complete(id)
        try sync(phone, server, as: "phone")
        try sync(mac, server, as: "mac")
        #expect(openCopies(mac).count == 1)
        #expect(openCopies(phone).count == 1)
        #expect(try phone.store.rejected().isEmpty)
        #expect(mac.trash().allTodos.isEmpty)
    }
}

/// The other records two devices may both make while apart: tonight's note for Nightly, and Settings.
@MainActor
struct NightlyConvergenceTests {
    let server = try! ServerStore()
    let mac = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))
    let phone = Library(store: try! ReplicaStore(actor: .user(device: "phone"), node: "phone"))

    func syncAll() throws {
        let sync = RepeatConvergenceTests().sync
        for _ in 1...2 { try sync(mac, server, "mac"); try sync(phone, server, "phone") }
    }

    @Test func notesLeftOnTwoDevicesAreBothKept() throws {
        mac.leaveNightlyNote("Check the garden.")
        phone.leaveNightlyNote("Look at the invoices.")
        phone.leaveNightlyNote("Look at the invoices first.")
        try syncAll()
        let note = try #require(mac.nightlyNote)
        #expect(phone.nightlyNote?.body == note.body && mac.snapshot.notes.count == 1)
        let kept = try server.appliedOps().contains { if case .noteEdit(_, "Look at the invoices first.", _) = $0.kind { true } else { false } }
        #expect(note.body.contains("garden"))
        #expect(note.body.contains("invoices first") || kept, "in the note, or kept beside it")
        #expect(try mac.store.rejected().isEmpty && phone.store.rejected().isEmpty)
    }

    @Test func aTimeZoneIChooseWinsOverOneThatWasOnlyADefault() throws {
        mac.leaveNightlyNote("x")
        phone.setHomeTimeZone(TimeZone(identifier: "Asia/Tokyo")!)
        try syncAll()
        #expect(mac.homeTimeZone.identifier == "Asia/Tokyo" && phone.homeTimeZone.identifier == "Asia/Tokyo")
        phone.leaveNightlyNote("y")
        try syncAll()
        #expect(try server.timeZone()?.identifier == "Asia/Tokyo")
        #expect(try mac.store.rejected().isEmpty && phone.store.rejected().isEmpty)
    }
}
