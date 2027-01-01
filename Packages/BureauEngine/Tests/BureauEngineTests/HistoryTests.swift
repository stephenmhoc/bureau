import BureauCore
import Foundation
import Testing
@testable import BureauEngine

/// Reading a record's history from the op log: what each op did, what lost and to whom, paging, purging and scope.
@Suite struct EngineHistory {
    let server: ServerStore
    let mac: Device, phone: Device
    let todo = RecordRef(.todo, .v7())

    init() throws {
        server = try ServerStore()
        mac = try Device("mac")
        phone = try Device("phone")
    }

    func sync(_ devices: Device...) throws {
        for d in devices { try d.push(to: server); try d.pull(from: server) }
    }

    func history(_ ref: RecordRef? = nil, before: Int64? = nil, limit: Int = 50, as p: Principal? = nil) throws -> HistoryResponse {
        try server.history(HistoryRequest(record: ref ?? todo, before: before, limit: limit), as: p ?? mac.principal)
    }

    @Test func aStaleOfflineWriteShowsWhatItLostTo() throws {
        try mac.store.perform(.create(["title": "Draft", "state": "open"]), on: todo)
        try sync(mac, phone)
        // The phone, offline, changes the title, the notes and marks it open (which it is); the Mac renames it later.
        phone.wall.ms += 1_000
        try phone.store.perform(.set(["title": "From the phone", "notes": "Kept", "state": "open"]), on: todo)
        try phone.store.perform(.set(["title": "Phone again"]), on: todo)
        mac.wall.ms += 60_000
        try mac.store.perform(.set(["title": "From the Mac"]), on: todo)
        try sync(mac, phone, mac)
        #expect(try mac.store.record(todo)?.fields["title"] == "From the Mac")

        let page = try history()
        #expect(page.next == nil && !page.purged)
        #expect(page.entries.map(\.seq) == page.entries.map(\.seq).sorted(by: >))
        let kept = HistoryAuthor(actor: .user(device: "mac"), made: Date(timeIntervalSince1970: Double(mac.wall.ms) / 1000))
        #expect(page.entries.count == 4)
        #expect(page.entries[0].actor == .user(device: "phone"))
        #expect(page.entries[0].changes == [HistoryChange(field: "title", to: "Phone again", outcome: .superseded, newer: kept)])
        // Part of the other one took effect.
        #expect(page.entries[1].changes == [
            HistoryChange(field: "notes", from: .null, to: "Kept"),
            HistoryChange(field: "state", to: "open", outcome: .unchanged),
            HistoryChange(field: "title", to: "From the phone", outcome: .superseded, newer: kept),
        ])
        #expect(page.entries[1].made == Date(timeIntervalSince1970: Double(phone.wall.ms) / 1000))
        #expect(page.entries[2].changes == [HistoryChange(field: "title", from: "Draft", to: "From the Mac")])
        #expect(page.entries[3].kind == .create)
        // Nothing is lost on the way to the device, not even that a field had no value.
        #expect(try JSONDecoder().decode(HistoryResponse.self, from: JSONEncoder().encode(page)) == page)
    }

    @Test func sayingTheSameAgainIsntSuperseded() throws {
        try mac.store.perform(.create(["title": "T", "state": "open"]), on: todo)
        try sync(mac, phone)
        try phone.store.perform(.set(["state": "completed"]), on: todo)
        mac.wall.ms += 5_000
        try mac.store.perform(.set(["state": "completed"]), on: todo)
        try sync(mac, phone)
        #expect(try history().entries[0].changes == [HistoryChange(field: "state", to: "completed", outcome: .unchanged)])
    }

    @Test func deletingRestoringAndAStaleRestore() throws {
        try mac.store.perform(.create(["title": "T", "state": "open"]), on: todo)
        try mac.store.perform(.delete, on: todo)
        try sync(mac, phone)
        phone.wall.ms += 1_000
        try phone.store.perform(.restore, on: todo)
        mac.wall.ms += 2_000
        try mac.store.perform(.restore, on: todo)
        try mac.store.perform(.delete, on: todo)
        try sync(mac, phone)
        let entries = try history().entries
        #expect(entries.map(\.kind) == [.restore, .delete, .restore, .delete, .create])
        #expect(entries[0].changes[0].outcome == .superseded && entries[0].changes[0].newer?.actor == .user(device: "mac"))
        #expect(entries[1].changes == [HistoryChange(field: Schema.deleted, from: false, to: true)])
    }

    @Test func pagesCoverEverythingOnce() throws {
        try mac.store.perform(.create(["title": "0", "state": "open"]), on: todo)
        for i in 1...10 { try mac.store.perform(.set(["title": .string("\(i)")]), on: todo) }
        try sync(mac)
        var seen: [HistoryEntry] = [], before: Int64?
        repeat {
            let page = try history(before: before, limit: 4)
            #expect(page.entries.count <= 4)
            seen += page.entries
            before = page.next
        } while before != nil
        #expect(seen == (try history(limit: 200)).entries && seen.count == 11)
        // What an op replaced is right even when the op before it is on another page.
        #expect(seen[3].changes[0].from == "6")

        // Long values end a page early, but never leave one empty.
        let long = String(repeating: "x", count: ServerStore.historyPageBytes * 2 / 3)
        for i in 0..<3 { try mac.store.perform(.set(["notes": .string(long + "\(i)")]), on: todo) }
        try sync(mac)
        let page = try history()
        #expect(page.entries.count == 1 && page.next == page.entries[0].seq)
        #expect(try history(before: page.next).entries.count == 1)
    }

    @Test func aPurgedRecordTellsWhoAndWhenButNotWhat() throws {
        try mac.store.perform(.create(["title": "Surprise party", "state": "open"]), on: todo)
        try sync(mac, phone)
        phone.wall.ms += 1_000
        try phone.store.perform(.set(["title": "Surprise late"]), on: todo)
        mac.wall.ms += 2_000
        try mac.store.perform(.set(["title": "Surprise dinner"]), on: todo)
        try mac.store.perform(.delete, on: todo)
        try mac.push(to: server)
        try mac.pull(from: server)
        try mac.store.perform(.purge, on: todo)
        try mac.push(to: server)
        try phone.push(to: server)
        let page = try history()
        #expect(page.purged && page.entries.map(\.kind) == [.set, .purge, .delete, .set, .create])
        #expect(page.entries[0].changes[0].outcome == .superseded, "it came after the purge")
        #expect(page.entries[3].changes == [HistoryChange(field: "title", from: .null, to: .null)])
        #expect(!String(decoding: try JSONEncoder().encode(page), as: UTF8.self).contains("Surprise"))
        // Where it was filed is gone, so nobody with a scope can ask.
        #expect(throws: OpError.outOfScope) { try history(as: .device(name: "work", scope: Scope(unfiled: true))) }
    }

    @Test func agentsAndScopedDevicesFollowTheRulesForReading() throws {
        let work = UUID.v7(), home = UUID.v7()
        let workRef = RecordRef(.area, work), homeRef = RecordRef(.area, home), private_ = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Work"]), on: workRef)
        try mac.store.perform(.create(["title": "Home"]), on: homeRef)
        try mac.store.perform(.create(["title": "W", "state": "open", "area": .ref(work)]), on: todo)
        try mac.store.perform(.create(["title": "H", "state": "open", "area": .ref(home)]), on: private_)
        try sync(mac)
        let scope = Scope(areas: [work])
        func agent(_ permissions: Set<Permission>, paused: Bool = false, revoked: Bool = false) -> Principal {
            .agent(AgentPolicy(name: "scout", permissions: permissions, scope: scope, paused: paused, revoked: revoked), session: "s")
        }
        for p in [agent(may("read.todos")), .device(name: "work", scope: scope)] {
            #expect(try history(as: p).entries.count == 1)
            #expect(try history(workRef, as: p).entries.count == 1)
            // Out of scope and missing look the same.
            for ref in [private_, homeRef, RecordRef(.todo, .v7())] {
                #expect(throws: OpError.outOfScope) { try history(ref, as: p) }
            }
        }
        #expect(throws: OpError.outOfScope) { try history(as: agent(may("create.todos"))) }
        #expect(throws: PullError.agentPaused) { try history(as: agent(may("read.todos"), paused: true)) }
        #expect(throws: PullError.revoked) { try history(as: agent(may("read.todos"), revoked: true)) }
        #expect(throws: OpError.self) { try history(RecordRef(.note, .v7())) }
        #expect(throws: OpError.self) { try history(RecordRef(.settings, .v7())) }
    }

    @Test func whatARecordSaidWhilePrivateStaysPrivate() throws {
        let work = UUID.v7(), home = UUID.v7(), moving = RecordRef(.project, .v7()), inProject = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Work"]), on: RecordRef(.area, work))
        try mac.store.perform(.create(["title": "Home"]), on: RecordRef(.area, home))
        try mac.store.perform(.create(["title": "Secret one", "state": "open", "area": .ref(home)]), on: todo)
        try mac.store.perform(.create(["title": "Secret plan", "area": .ref(home)]), on: moving)
        try mac.store.perform(.create(["title": "Secret step", "state": "open", "project": .ref(moving.id)]), on: inProject)
        try sync(mac, phone)
        // Made offline while it was private; it arrives after the move.
        try phone.store.perform(.set(["title": "Secret late"]), on: todo)
        mac.wall.ms += 1_000
        try mac.store.perform(.set(["title": "Public one"]), on: todo)
        try mac.store.perform(.set(["area": .ref(work)]), on: todo)
        try mac.store.perform(.set(["title": "Public step"]), on: inProject)
        try mac.store.perform(.set(["title": "Public plan"]), on: moving)
        try mac.store.perform(.set(["area": .ref(work)]), on: moving)
        for ref in [todo, moving, inProject] { try mac.store.perform(.set(["notes": "after"]), on: ref) }
        try sync(mac, phone)

        let scoped = Principal.device(name: "work", scope: Scope(areas: [work]))
        for ref in [todo, moving, inProject] {
            let page = try history(ref, as: scoped)
            #expect(page.entries.map { $0.changes.map(\.field) } == [["notes"]])
            #expect(!String(decoding: try JSONEncoder().encode(page), as: UTF8.self).contains("Secret"))
            #expect(try history(ref).entries.count > 2, "my own devices see all of it")
        }
        // Leaving that project doesn't bring its past back, and what the project does later doesn't hide more.
        try mac.store.perform(.set(["project": .null, "area": .ref(work)]), on: inProject)
        try mac.store.perform(.set(["notes": "later"]), on: inProject)
        try mac.store.perform(.set(["area": .ref(home)]), on: moving)
        try mac.store.perform(.set(["notes": "last"]), on: inProject)
        try sync(mac)
        let page = try history(inProject, as: scoped)
        #expect(!String(decoding: try JSONEncoder().encode(page), as: UTF8.self).contains("Secret"))
        #expect(page.entries.prefix(2).allSatisfy { $0.changes.map(\.field) == ["notes"] } && page.entries.count >= 2)
    }

    @Test func aLostMoveDoesntNameAPrivateListAndJoiningOneHidesNothing() throws {
        let work = UUID.v7(), home = UUID.v7(), plan = RecordRef(.project, .v7())
        try mac.store.perform(.create(["title": "Work"]), on: RecordRef(.area, work))
        try mac.store.perform(.create(["title": "Home"]), on: RecordRef(.area, home))
        try mac.store.perform(.create(["title": "Plan", "area": .ref(home)]), on: plan)
        try mac.store.perform(.create(["title": "T", "state": "open", "area": .ref(work)]), on: todo)
        try sync(mac, phone)
        phone.wall.ms += 1_000
        try phone.store.perform(.set(["area": .ref(home)]), on: todo)
        try phone.store.perform(.set(["area": .ref(home), "notes": "kept"]), on: todo)
        mac.wall.ms += 2_000
        try mac.store.perform(.set(["area": .null]), on: todo)
        try mac.store.perform(.set(["area": .ref(work)]), on: todo)
        try mac.store.perform(.set(["area": .ref(work)]), on: plan)
        try sync(mac, phone, mac)
        let scoped = Principal.device(name: "work", scope: Scope(areas: [work], unfiled: true))
        let page = try history(as: scoped)
        #expect(!String(decoding: try JSONEncoder().encode(page), as: UTF8.self).lowercased().contains(home.uuidString.lowercased()))
        #expect(page.entries.count == 4 && page.entries[0].changes.map(\.field) == ["notes"])
        #expect(try history().entries.count == 5)
        // Into a project that was private until before it joined: nothing it said was ever private.
        try mac.store.perform(.set(["area": .null, "project": .ref(plan.id)]), on: todo)
        try sync(mac)
        #expect(try history(as: scoped).entries.count == 5)
    }

    @Test func aPurgedHeadingDoesntOpenUpWhatWasUnderIt() throws {
        let work = UUID.v7(), home = UUID.v7(), plan = RecordRef(.project, .v7()), heading = RecordRef(.heading, .v7())
        try mac.store.perform(.create(["title": "Work"]), on: RecordRef(.area, work))
        try mac.store.perform(.create(["title": "Home"]), on: RecordRef(.area, home))
        try mac.store.perform(.create(["title": "Plan", "area": .ref(home)]), on: plan)
        try mac.store.perform(.create(["title": "H", "project": .ref(plan.id)]), on: heading)
        try mac.store.perform(.create(["title": "Secret", "state": "open", "heading": .ref(heading.id)]), on: todo)
        try mac.store.perform(.set(["title": "Public"]), on: todo)
        try mac.store.perform(.set(["heading": .null, "area": .ref(work)]), on: todo)
        try mac.store.perform(.set(["notes": "after"]), on: todo)
        try mac.store.perform(.delete, on: heading)
        try sync(mac)
        try mac.store.perform(.purge, on: heading)
        try sync(mac)
        let page = try history(as: .device(name: "work", scope: Scope(areas: [work], unfiled: true)))
        #expect(page.entries.map { $0.changes.map(\.field) } == [["notes"]])
    }

    @Test func unsentOpsForOneRecord() throws {
        try mac.store.perform(.create(["title": "T", "state": "open"]), on: todo)
        try sync(mac)
        #expect(try mac.store.unsent(for: todo).isEmpty)
        let a = try mac.store.perform(.set(["title": "A"]), on: todo), b = try mac.store.perform(.set(["title": "B"]), on: todo)
        try mac.store.perform(.create(["title": "Other", "state": "open"]), on: RecordRef(.todo, .v7()))
        #expect(try mac.store.unsent(for: todo) == [b, a])
    }
}
