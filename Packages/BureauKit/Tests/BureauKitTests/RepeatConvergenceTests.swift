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

    /// The server makes the copy when an agent completes one, and it's the record my device makes.
    @Test func completingWithAnAgentMakesOneCopyThatsStillMine() throws {
        let server = try ServerStore(timeZone: .current, nextCopy: NextCopy.onServer)
        let mac = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac"))
        let rule = try #require(RepeatRule.parse("every 3 days"))
        let id = try #require(mac.addTodo("water plants", at: .today(evening: false), fields: ["repeat": rule.value, "assignee": "scout", "notes": "Not the cactus"]))
        try sync(mac, server, as: "mac")
        let scout = Principal.agent(AgentPolicy(name: "scout", permissions: Set(Permission.allCases), scope: .all), session: "s")
        var tick: UInt32 = 0
        func agent(_ kind: Op.Kind, _ id: UUID) throws -> OpResult? {
            tick += 1
            let op = Op(actor: .agent(agent: "scout", session: "s"), record: RecordRef(.todo, id), kind: kind,
                        clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000) + 10, counter: tick, node: "scout"))
            return try server.push([op], as: scout)[op.id]
        }
        func todos() throws -> [RecordState] { try server.allRecords().filter { $0.ref.type == .todo && !$0.deleted } }

        #expect(try agent(.set(["state": "completed"]), id)?.seq != nil)
        let copy = try #require(todos().first { $0.ref.id != id })
        #expect(try agent(.set(["state": "completed"]), copy.ref.id)?.seq == nil, "not before its day")
        // Completed here too, before hearing of it.
        mac.complete(id)
        let mine = try #require(openCopies(mac).first)
        #expect(copy.ref.id == mine.id && copy.fields["when"]?.string == mine.when?.description && copy.fields["sortKey"]?.string == mine.sortKey)
        try sync(mac, server, as: "mac")
        #expect(try todos().count == 2 && mac.store.rejected().isEmpty)
        let shown = try #require(openCopies(mac).first)
        #expect(shown.assignee == "scout" && shown.agentName == nil && shown.notes == "Not the cactus")

        // Taken back when I reopen it, and there again when the agent finishes it again.
        mac.reopen(id)
        try sync(mac, server, as: "mac")
        #expect(try todos().count == 1)
        #expect(try agent(.set(["state": "completed"]), id)?.seq != nil)
        #expect(try todos().filter { $0.fields["state"] == "open" }.map(\.ref) == [copy.ref])

        // Undoing the agent's session opens it again and takes the copy back too.
        _ = try mac.store.perform(.undoSession("s"), on: .session("s", of: "scout"))
        try sync(mac, server, as: "mac")
        #expect(try todos().filter { $0.fields["state"] == "open" }.map(\.ref.id) == [id])
    }

    /// Finishing its own and dating the copy back would otherwise add any number of them.
    @Test(arguments: [true, false]) func aCopyIsntFinishedTheDayItCameRound(mine: Bool) throws {
        let server = try ServerStore(timeZone: .current, nextCopy: NextCopy.onServer)
        let policy = AgentPolicy(name: "scout", permissions: Set(Permission.allCases), scope: .all)
        let rule = try #require(RepeatRule.parse("every day")), today = Day.today().description
        var tick: UInt32 = 0
        func agent(_ kind: Op.Kind, _ id: UUID) throws -> OpResult? {
            tick += 1
            let op = Op(actor: .agent(agent: "scout", session: "s"), record: RecordRef(.todo, id), kind: kind,
                        clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: tick, node: "scout"))
            return try server.push([op], as: .agent(policy, session: "s"))[op.id]
        }
        var id = UUID.v7(), finished = 0
        let first: Fields = ["title": "Look at the inbox", "state": "open", "when": .string(today), "repeat": rule.value]
        if mine {
            let op = Op(actor: .user(device: "mac"), record: RecordRef(.todo, id), kind: .create(first.merging(["assignee": "scout"]) { $1 }), clock: HLC(millis: 1, counter: 0, node: "mac"))
            #expect(try server.push([op], as: .device(name: "mac", scope: .all))[op.id]?.seq != nil)
        } else { #expect(try agent(.create(first), id)?.seq != nil) }
        while finished < 10, try agent(.set(["state": "completed"]), id)?.seq != nil {
            finished += 1
            id = try #require(try server.allRecords().first { $0.ref.type == .todo && $0.fields["state"] == "open" }).ref.id
            _ = try agent(.set(["when": .string(today)]), id)
        }
        #expect(finished == 1)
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
