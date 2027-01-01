import BureauClient
import BureauCore
import BureauEngine
import Foundation
import Synchronization
import Testing
@testable import BureauKit

/// M1's journeys (docs/IMPLEMENTATION_PLAN.md), end to end: two devices, each with its own token, replica, sync engine
/// and library, against the real server from `scripts/testenv.sh up` (never production). No mocks: a device goes
/// offline by dialling a port where nothing listens. `scripts/test-journeys.sh` runs these; or, with the server up:
///
///     set -a; . ../../.dev/testenv.env; set +a; swift test --filter Journeys
///
/// The server keeps its data between runs, so each journey looks only at records it made.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BUREAU_TEST_URL"] != nil), .serialized)
@MainActor
struct Journeys {
    @Test func offlineEditsOnTwoDevicesConverge() async throws {
        let (a, b) = try await JourneyDevice.pair()
        let area = try #require(a.library.addArea("Journey \(a.tag)"))
        let project = try #require(a.library.addProject("Project \(a.tag)", area: area))
        let shared = try #require(a.library.addTodo("shared \(a.tag)", at: .project(project)))
        let doomed = try #require(a.library.addTodo("doomed \(a.tag)", at: .area(area)))
        try await a.sync()
        try await b.sync()
        #expect(b.library.snapshot.todo(shared) != nil && b.library.snapshot.project(project) != nil)

        a.link.offline = true
        b.link.offline = true
        a.library.setDeadline(shared, a.library.today)
        a.library.setTags(shared, ["from-a"])
        let onA = try #require(a.library.addTodo("made on a \(a.tag)", at: .project(project)))
        b.library.rename(RecordRef(.todo, shared), "renamed on b \(a.tag)")
        b.library.complete(shared)
        b.library.delete(RecordRef(.todo, doomed))
        let onB = try #require(b.library.addTodo("made on b \(a.tag)", at: .project(project)))
        for d in [a, b] {
            await d.engine.syncNow()
            #expect(d.engine.currentStatus.phase == .offline)
            #expect(try d.store.unconfirmedCount() > 0, "kept until the server is back")
        }
        #expect(b.library.snapshot.todo(onA) == nil && a.library.snapshot.todo(onB) == nil)

        a.link.offline = false
        b.link.offline = false
        try await a.sync()
        try await b.sync()
        try await a.sync()
        for ref in [RecordRef(.area, area), RecordRef(.project, project)] + [shared, doomed, onA, onB].map({ RecordRef(.todo, $0) }) {
            let x = try #require(try a.store.record(ref)), y = try #require(try b.store.record(ref))
            #expect(x == y)
        }
        for d in [a, b] {
            let t = try #require(d.library.snapshot.todo(shared))
            #expect(t.title == "renamed on b \(a.tag)" && t.state == .completed && t.deadline == a.library.today && t.tags == ["from-a"])
            #expect(d.library.snapshot.todo(onA) != nil && d.library.snapshot.todo(onB) != nil && d.library.snapshot.todo(doomed) == nil)
            #expect(try d.store.unconfirmedCount() == 0 && d.store.rejected().isEmpty)
        }
    }

    @Test func aStaleOfflineWriteIsSupersededAndShowsInHistory() async throws {
        let (a, b) = try await JourneyDevice.pair()
        let id = try #require(a.library.addTodo("original \(a.tag)", at: .inbox)), ref = RecordRef(.todo, id)
        try await a.sync()
        try await b.sync()

        // Offline, B renames it and adds notes, then renames it again; A renames it afterwards, and gets there first.
        b.link.offline = true
        b.library.set(ref, ["title": .string("stale \(a.tag)"), "notes": "only b wrote these"])
        b.library.rename(ref, "staler \(a.tag)")
        let stale = try #require(try b.store.unsent(for: ref).first).id
        let waiting = HistoryModel(record: ref, library: b.library, fetch: b.history)
        await waiting.load()
        #expect(waiting.phase == .offline && waiting.items.map(\.notSynced) == [true, true])
        try await Task.sleep(for: .milliseconds(20))
        a.library.rename(ref, "newer \(a.tag)")
        try await a.sync()
        b.link.offline = false
        try await b.sync()
        try await a.sync()
        for d in [a, b] {
            #expect(d.library.snapshot.todo(id)?.title == "newer \(a.tag)" && d.library.snapshot.todo(id)?.notes == "only b wrote these")
        }

        for d in [a, b] {
            let history = HistoryModel(record: ref, library: d.library, fetch: d.history)
            await history.load()
            #expect(history.phase == .loaded && history.items.count == 4 && history.items.allSatisfy { !$0.notSynced })
            let lost = try #require(history.items.first { $0.id == stale })
            #expect(lost.superseded && lost.name == b.name && lost.isThisDevice == (d.name == b.name))
            #expect(lost.lines.map(\.text) == ["Renamed to “staler \(a.tag)”"])
            #expect(lost.lines[0].note?.hasPrefix("Didn't take effect: a newer change from \(a.name)") == true)
            let partly = try #require(history.items.first { $0.lines.count == 2 })
            #expect(!partly.superseded && partly.lines.map(\.status) == [.applied, .superseded])
            #expect(partly.lines.map(\.text) == ["Added notes", "Renamed to “stale \(a.tag)”"])
            #expect(history.items.contains { $0.lines.map(\.text) == ["Renamed from “original \(a.tag)” to “newer \(a.tag)”"] })
        }
    }

    @Test func aRepeatingToDoRollsOverOnce() async throws {
        let (a, b) = try await JourneyDevice.pair()
        let title = "water plants \(a.tag)"
        let rule = try #require(RepeatRule.parse("every 3 days"))
        let first = try #require(a.library.addTodo(title, at: .today(evening: false), fields: ["repeat": rule.value]))
        try await a.sync()
        try await b.sync()
        func open(_ d: JourneyDevice) -> [Todo] { d.library.snapshot.todos.filter { $0.title == title && $0.isOpen } }
        func done(_ d: JourneyDevice) -> [Todo] { d.library.snapshot.todos.filter { $0.title == title && $0.state == .completed } }

        // Completed on one device: the next copy reaches the other.
        a.library.complete(first)
        try await a.sync()
        try await b.sync()
        let second = try #require(open(b).first)
        #expect(open(a).map(\.id) == [second.id] && open(b).count == 1 && second.id != first)
        #expect(second.when == a.library.today.adding(days: 3, calendar: a.library.calendar))

        // Completed on both while offline: still one next copy.
        a.link.offline = true
        b.link.offline = true
        a.library.complete(second.id)
        b.library.complete(second.id)
        #expect(open(a).count == 1 && open(b).count == 1)
        a.link.offline = false
        b.link.offline = false
        try await a.sync()
        try await b.sync()
        try await a.sync()
        #expect(open(a).count == 1 && open(a) == open(b))
        #expect(Set(done(a).map(\.id)) == [first, second.id] && Set(done(b).map(\.id)) == [first, second.id])
        for d in [a, b] { #expect(try d.store.unconfirmedCount() == 0 && d.store.rejected().isEmpty) }
    }

    @Test func anImageSyncsBetweenTwoDevices() async throws {
        let (a, b) = try await JourneyDevice.pair()
        let folder = FileManager.default.temporaryDirectory.appending(path: "journey-\(a.tag)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let onA = try AttachmentStore(library: a.library, folder: folder.appending(path: "a"), transport: a.link)
        let onB = try AttachmentStore(library: b.library, folder: folder.appending(path: "b"), transport: b.link)
        let note = try #require(a.library.addNote("Pictures \(a.tag)"))
        try await a.sync()
        a.link.offline = true
        let photo = picture(1200, 800, .jpeg, location: true)
        let added = try await onA.addImage(photo, to: note, alt: "Harbour")
        let session = try #require(a.library.noteSession(note))
        session.edit(text: "Look:\n\n\(added.markdown)\n")
        session.save()
        try await Task.sleep(for: .milliseconds(100))
        #expect(onA.isSending)
        a.link.offline = false
        try await a.sync()
        onA.kick()
        try await syncEventually("the upload") { onA.state(of: added.attachment.id) == .stored }

        try await b.sync()
        let body = try #require(b.library.snapshot.note(note)?.body)
        #expect(AttachmentLink.ids(in: body) == [added.attachment.id])
        let there = try await onB.data(for: added.attachment.id), here = try await onA.data(for: added.attachment.id)
        #expect(there == here && there != photo, "the same picture, without where it was taken")
        #expect(try await onB.thumbnail(for: added.attachment.id, maxPixels: 120)?.width == 120)
        b.link.offline = true
        #expect(try await onB.data(for: added.attachment.id) == there, "kept for when it's offline")
    }

    /// From the made-up tablet folder that `testenv.sh` puts beside the server.
    @Test func aHandwrittenPageArrives() async throws {
        let (a, b) = try await JourneyDevice.pair()
        let folder = FileManager.default.temporaryDirectory.appending(path: "journey-\(a.tag)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for d in [a, b] {
            func pages() -> [Note] { d.library.snapshot.notes.filter { $0.kind == .handwritten && $0.scan?.document == "Allotment" }.sorted { $0.scan!.page < $1.scan!.page } }
            for _ in 0..<30 where d.library.snapshot.notes.count(where: { $0.kind == .handwritten }) < 8 {
                try await d.sync()
                if pages().count < 2 || d.library.snapshot.notes.count(where: { $0.kind == .handwritten }) < 8 { try await Task.sleep(for: .seconds(1)) }
            }
            let found = pages()
            #expect(found.map(\.scan?.page) == [1, 2] && found.allSatisfy { $0.scan?.pages == 2 && $0.scan?.folder == ["Home"] }, "each once, however often the server started")
            #expect(found.first?.body.contains("Beans along the south fence") == true && found.first?.scan?.reader == "scribe")
            #expect(found.last?.body == "" && found.last?.scan?.reader == nil, "not read yet")
            let store = try AttachmentStore(library: d.library, folder: folder.appending(path: d.name), transport: d.link)
            let picture = try await store.data(for: #require(found.first?.scan).image)
            #expect(picture.starts(with: [0x89, 0x50, 0x4E, 0x47]) && picture.count > 1000)
            #expect(!d.library.snapshot.notes.contains { $0.scan?.document == "Diary" || $0.scan?.document == "Go further" }, "left out")
            // Two notebooks of the same name, only one of which has its own file in the folder.
            let days = d.library.snapshot.notes.filter { $0.kind == .handwritten && $0.body.contains("on the 26th") }
            #expect(Set(days.map(\.body)) == ["At home on the 26th.\n", "At work on the 26th.\n"] && days.count == 2 && days.contains { $0.scan?.document == "10/26" && $0.scan?.folder == ["Work"] })
            #expect(d.library.snapshot.notes.count { $0.kind == .handwritten } == 8)
            // One page of it was written on, and that took the other's text out of the folder.
            #expect(d.library.snapshot.notes.filter { $0.scan?.document == "Shed" }.map(\.body).sorted() == ["", "Hooks for the spades, on a rail.\n"])
            #expect(d.library.snapshot.notes.filter { $0.scan?.document == "Ledger" }.sorted { $0.scan!.page < $1.scan!.page }.map(\.body) == ["The first page.\n", "The second page.\n"])
            #expect(try d.store.records(.todo).filter { $0.fields["title"] == "Order bean poles" && $0.fields["source"]?.string?.hasPrefix("scan:") == true }.count == 1)
        }
    }

    /// Two devices with the same note, both offline.
    private func noteOnBoth(_ body: String) async throws -> (a: JourneyDevice, b: JourneyDevice, note: UUID) {
        let (a, b) = try await JourneyDevice.pair()
        let note = try #require(a.library.addNote("Note \(a.tag)", body: body))
        try await a.sync()
        try await b.sync()
        a.link.offline = true
        b.link.offline = true
        return (a, b, note)
    }

    private func type(_ text: String, in note: UUID, on d: JourneyDevice) throws {
        let session = try #require(d.library.noteSession(note))
        session.edit(text: text)
        session.save()
    }

    private func reconnect(_ a: JourneyDevice, _ b: JourneyDevice) async throws {
        a.link.offline = false
        b.link.offline = false
        try await a.sync()
        try await b.sync()
        try await a.sync()
    }

    @Test func offlineEditsToANoteMerge() async throws {
        let (a, b, note) = try await noteOnBoth("one\n\ntwo\n\nthree\n")
        try type("one, from a\n\ntwo\n\nthree\n", in: note, on: a)
        try type("one\n\ntwo\n\nthree, from b\n", in: note, on: b)
        try await reconnect(a, b)
        for d in [a, b] {
            #expect(d.library.snapshot.note(note)?.body == "one, from a\n\ntwo\n\nthree, from b\n")
            #expect(try d.store.unconfirmedCount() == 0 && d.store.rejected().isEmpty)
        }
        #expect(try await a.link.client.revisions(RevisionsRequest(note: note)).revisions.allSatisfy { $0.kind == .edit })
    }

    @Test func conflictingEditsKeepBoth() async throws {
        let (a, b, note) = try await noteOnBoth("one\ntwo\nthree\n")
        try type("one\ntwo from a\nthree\n", in: note, on: a)
        try type("one\ntwo from b\nthree\n", in: note, on: b)
        try await reconnect(a, b)
        #expect(a.library.snapshot.note(note)?.body == "one\ntwo from a\nthree\n" && b.library.snapshot.note(note) == a.library.snapshot.note(note))
        for d in [a, b] {
            #expect(try d.store.record(RecordRef(.note, note))?.fields[Schema.conflicts] == 1)
            let history = NoteHistoryModel(note: note, library: d.library, source: d.link.client)
            await history.load()
            let copy = try #require(history.items.first { $0.revision.kind == .conflict })
            let diff = try await history.diff(for: copy.id)
            #expect(diff.lines.filter { $0.kind != .same }.map(\.text) == ["two from a", "two from b"])
        }
        // Dealt with: it no longer waits for me.
        let history = NoteHistoryModel(note: note, library: a.library, source: a.link.client)
        await history.load()
        history.keep(try #require(history.items.first { $0.revision.kind == .conflict }).id)
        try await reconnect(a, b)
        #expect(try b.store.record(RecordRef(.note, note))?.fields[Schema.conflicts] == nil)
    }

    @Test func editingADeletedNoteBringsItBack() async throws {
        let (a, b, note) = try await noteOnBoth("draft\n")
        a.library.deleteNotes([note])
        try type("draft\nand a thought\n", in: note, on: b)
        try await reconnect(a, b)
        for d in [a, b] { #expect(d.library.snapshot.note(note)?.body == "draft\nand a thought\n") }
    }

    @Test func anAgentsEditIsReviewedAndUndone() async throws {
        let (a, b, note) = try await noteOnBoth("one\ntwo\nthree\n")
        a.link.offline = false
        b.link.offline = false
        let agent = "journey-\(a.tag)", owner = a.link.client
        let key = try await owner.createAgentKey(CreateAgentKeyRequest(name: agent, permissions: may("read.notes", "update.notes.yours", "update.notes.others", "create.todos"), scope: .all)).key
        let client = SealedClient(baseURL: owner.baseURL, keyConfig: owner.keyConfig, token: key, agentSession: "s-\(a.tag)")
        #expect(try await client.agentSelf().permissions == may("read.notes", "update.notes.yours", "update.notes.others", "create.todos"))
        var clock = HybridClock(node: "agent")
        func act(_ kind: Op.Kind, on ref: RecordRef) async throws {
            let op = Op(actor: .agent(agent: agent, session: "s-\(a.tag)"), record: ref, kind: kind, clock: clock.now())
            guard case .applied? = try await client.push(PushRequest(ops: [op])).results[op.id] else { Issue.record("refused"); return }
        }
        let ref = RecordRef(.note, note), todo = RecordRef(.todo, .v7())
        try await act(.noteEdit(baseRevision: 0, body: "one\nTWO\nthree\n"), on: ref)
        try await act(.noteEdit(baseRevision: 1, body: "one\nTWO\nTHREE\n"), on: ref)
        try await act(.create(["title": .string("suggested \(a.tag)"), "state": "suggested"]), on: todo)
        try await a.sync()
        #expect(try a.store.record(ref)?.fields[Schema.unreviewed] == 2)

        // Reviewed offline: kept one, undid the other.
        let history = NoteHistoryModel(note: note, library: a.library, source: a.link.client)
        await history.load()
        #expect(history.items.map(\.review) == [.unreviewed, .unreviewed, nil])
        a.link.offline = true
        history.keep(2)
        history.undo(1)
        #expect(history.items.map(\.review) == [.kept, .undone, nil], "shown at once")
        a.link.offline = false
        try await a.sync()
        try await b.sync()
        #expect(a.library.snapshot.note(note)?.body == "one\ntwo\nTHREE\n" && b.library.snapshot.note(note)?.body == "one\ntwo\nTHREE\n")

        // And the rest of what it did, from the other device.
        let session = try #require(b.library.agentSessions().first { $0.agent == agent })
        b.library.undoSession(session.id)
        try await b.sync()
        try await a.sync()
        #expect(try a.store.record(todo)?.deleted == true && a.library.snapshot.note(note)?.body == "one\ntwo\nTHREE\n")
        let done = try #require(a.library.agentSessions().first { $0.id == session.id })
        #expect(done.undone == 1 && done.skipped.map(\.record) == [ref])
        try await owner.revoke(agent: agent)
    }

    @Test func searchWorksOffline() async throws {
        let (a, b) = try await JourneyDevice.pair()
        // A word of its own, since the server's other to-dos are here too.
        let word = "zebra" + a.tag
        let byTitle = try #require(a.library.addTodo("Paint the \(word)", at: .inbox))
        let byNotes = try #require(a.library.addTodo("Buy brushes", at: .inbox, fields: ["notes": .string("for the \(word)")]))
        try await a.sync()
        try await b.sync()

        b.link.offline = true
        await b.engine.syncNow()
        #expect(b.engine.currentStatus.phase == .offline)
        #expect(b.library.search(String(word.dropLast(2))).map(\.id) == [byTitle, byNotes], "titles first, by prefix")
        // Changes made offline are found at once.
        b.library.rename(RecordRef(.todo, byTitle), "Paint the fence")
        let new = try #require(b.library.addTodo("Another \(word)", at: .inbox))
        #expect(Set(b.library.search(word).map(\.id)) == [byNotes, new])
    }
}

/// The real sealed client, and the same client pointed at a port where nothing listens, for being offline.
final class JourneyLink: SyncTransport, AttachmentTransport {
    private let online: SealedClient, unreachable: SealedClient
    private let state = Mutex(false)

    init(_ connection: Connection) throws {
        online = try connection.client()
        var nowhere = connection
        nowhere.serverURL = URL(string: "http://127.0.0.1:9")!
        unreachable = try nowhere.client()
    }

    var offline: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
    var client: SealedClient { offline ? unreachable : online }

    func push(_ request: PushRequest) async throws -> PushResponse { try await client.push(request) }
    func pull(_ request: PullRequest) async throws -> PullResponse { try await client.pull(request) }
    func wait(since: Int64) async throws -> WaitResponse { try await client.wait(since: since) }
    func upload(_ ciphertext: Data, for attachment: UUID) async throws { try await client.upload(ciphertext, for: attachment) }
    func download(attachment: UUID) async throws -> Data { try await client.download(attachment: attachment) }
}

@MainActor
struct JourneyDevice {
    let name: String
    /// Marks this journey's records.
    let tag: String
    let store: ReplicaStore
    let library: Library
    let link: JourneyLink
    let engine: SyncEngine
    var history: HistoryModel.Fetch { { [link] in try await link.client.history($0) } }

    init(_ connection: Connection, tag: String) throws {
        name = connection.deviceName
        self.tag = tag
        store = try ReplicaStore(actor: connection.actor, node: connection.nodeID)
        library = Library(store: store)
        link = try JourneyLink(connection)
        engine = SyncEngine(store: store, transport: link)
    }

    /// Two new devices on the test server: the one `testenv.sh` made, and a second added with a setup code.
    static func pair() async throws -> (JourneyDevice, JourneyDevice) {
        let tag = String(UUID().uuidString.prefix(8)).lowercased()
        let first = try owner()
        return (try JourneyDevice(first, tag: tag), try JourneyDevice(await second.value, tag: tag))
    }

    private static func owner() throws -> Connection {
        let env = ProcessInfo.processInfo.environment
        return Connection(serverURL: try #require(env["BUREAU_TEST_URL"].flatMap(URL.init(string:))),
                          keyConfig: try #require(env["BUREAU_TEST_KEY_CONFIG"].flatMap { Data(base64Encoded: $0) }),
                          token: try #require(env["BUREAU_TEST_DEVICE_TOKEN"]), deviceName: "testenv")
    }

    /// Registered once per run, since the server lets an address register only a few devices a minute.
    private static let second = Task { @MainActor () throws -> Connection in
        let owner = try JourneyDevice.owner(), client = try owner.client()
        // Those of earlier runs.
        for d in try await client.devices().devices where d.name.hasPrefix("journey-") && d.createdAt < Date().addingTimeInterval(-3600) {
            try await client.revoke(device: d.id)
        }
        let invitation = Invitation(serverURL: owner.serverURL, keyConfig: owner.keyConfig, code: try await client.invite().code)
        let pending = try await DeviceRegistration.register(invitation, name: "journey-" + UUID().uuidString.prefix(8).lowercased(), platform: .cli)
        try await client.approve(ApproveRequest(registration: pending.registration, scope: .all))
        return try await DeviceRegistration.waitForApproval(pending, interval: .milliseconds(200))
    }

    /// One push and pull, which must work.
    func sync() async throws {
        await engine.syncNow()
        let status = engine.currentStatus
        #expect(status.phase == .idle, "\(status.lastError ?? "")")
        library.reload()
    }
}
