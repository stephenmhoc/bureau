import BureauClient
import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
@testable import BureauMac

/// Setting up an agent and giving it a to-do, from this app against a real server, with the agent's side played by its key.
/// Needs a server of its own to make keys on, so only with TEST_RUNNER_BUREAU_TEST_URL, _KEY_CONFIG, _TOKEN and _DEVICE:
/// never a server in use.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BUREAU_TEST_URL"] != nil), .serialized, .timeLimit(.minutes(2)))
struct AgentJourney {
    private final class Kept: ConnectionKeeping {
        var connection: Connection?
        init(_ c: Connection) { connection = c }
        func load() throws -> Connection? { connection }
        func save(_ c: Connection) throws { connection = c }
        func delete() throws { connection = nil }
    }

    private func until(_ what: String, _ done: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !done() {
            try #require(ContinuousClock.now - start < .seconds(20), "never came: \(what)")
            try await Task.sleep(for: .milliseconds(50))
        }
        print("AgentJourney: \(what) after \(ContinuousClock.now - start)")
    }

    @Test func setUpAskedAndFinished() async throws {
        let env = ProcessInfo.processInfo.environment
        let me = Connection(serverURL: try #require(env["BUREAU_TEST_URL"].flatMap(URL.init(string:))), keyConfig: try #require(env["BUREAU_TEST_KEY_CONFIG"].flatMap { Data(base64Encoded: $0) }),
                            token: try #require(env["BUREAU_TEST_TOKEN"]), deviceName: try #require(env["BUREAU_TEST_DEVICE"]))
        let app = AppModel(keychain: Kept(me)), admin = DeviceAdmin()
        // Without erasing, which would go on to what the app keeps of its own.
        defer { app.disconnect(eraseLocalData: false) }
        let library = try #require(app.library)
        let watching = Task { await admin.watch(app) }
        defer { watching.cancel() }
        try await until("the list of agents") { admin.list != nil }
        #expect(admin.canMakeAgents)
        for kind in [AgentKind.claudeCode, .muse] { try await journey(kind, me, app, admin, library) }
    }

    private func journey(_ kind: AgentKind, _ me: Connection, _ app: AppModel, _ admin: DeviceAdmin, _ library: Library) async throws {
        let name = kind.agentName
        func info() -> AgentInfo? { admin.list?.agents.first { $0.name == name } }

        // One click makes its key, and the page then waits by itself.
        let access = AgentAccessDraft(nil, kind: kind)
        let key = try await admin.makeKey(kind, name: name, permissions: access.permissions, scope: access.choice.scope, app)
        #expect(AgentStanding(info()) == .waiting)
        admin.isAdding = true
        let session = "journey-\(UUID().uuidString.prefix(8).lowercased())", actor = Actor.agent(agent: name, session: session)
        var agent = try Connection(serverURL: me.serverURL, keyConfig: me.keyConfig, token: key, deviceName: name).client()
        agent.agentSession = session
        _ = try await agent.agentSelf()
        try await until("connected") { if case .connected = AgentStanding(info()) { true } else { false } }
        admin.isAdding = false

        // Only some lists, and back.
        var some = AgentAccessDraft(info(), kind: kind)
        some.seesEverything(false, in: library.snapshot)
        try await admin.setAccess(some.permissions, scope: some.choice.scope, of: try #require(info()), app)
        #expect(info().map(some.matches) == true)
        some.seesEverything(true, in: library.snapshot)
        try await admin.setAccess(some.permissions, scope: some.choice.scope, of: try #require(info()), app)
        #expect(info()?.scope == .all)

        // Given, asked, answered, finished with a note.
        let window = WindowModel(library: library)
        let id = try #require(library.addTodo("Find a venue", at: .inbox)), todo = RecordRef(.todo, id)
        window.go(to: .inbox)
        window.selection = [id]
        window.give(to: name)
        func pulled() async throws -> RecordState? {
            var cursor: Int64 = 0, found: RecordState?
            while true {
                let page = try await agent.pull(PullRequest(since: cursor))
                found = page.records.last { $0.ref == todo } ?? found
                cursor = page.cursor
                if !page.more { return found }
            }
        }
        var seen: RecordState?
        for _ in 0..<100 where seen?.fields["assignee"]?.string != name { seen = try await pulled(); try await Task.sleep(for: .milliseconds(100)) }
        #expect(seen?.fields["assignee"]?.string == name, "the agent sees it's given")

        func push(_ ref: RecordRef, _ kind: Op.Kind) async throws {
            let op = Op(actor: actor, record: ref, kind: kind, clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: 0, node: "journey"))
            let result = try await agent.push(PushRequest(ops: [op])).results[op.id]
            if case .rejected(_, let why)? = result { Issue.record("refused: \(why)") }
        }
        try await push(todo, .set(["question": "For how many?", "needsYou": true]))
        try await until("its question") { library.snapshot.todo(id)?.work == .asking("For how many?") }
        window.agentWords[id] = "Twelve"
        window.answer(id)
        for _ in 0..<100 where seen?.fields["reply"]?.string != "Twelve" { seen = try await pulled(); try await Task.sleep(for: .milliseconds(100)) }
        #expect(seen?.fields["reply"]?.string == "Twelve" && seen?.fields["needsYou"]?.bool != true, "the agent sees the answer")

        let note = RecordRef(.note, .v7())
        try await push(note, .create(["kind": "note", "title": "Venues", "body": "The old mill."]))
        try await push(todo, .set(["state": "completed", "result": .ref(note.id)]))
        try await until("its result") { library.snapshot.todo(id).flatMap { $0.resultNote(in: library.snapshot) }?.title == "Venues" }

        // Its session, undone in one go.
        try await until("its session") { library.agentWork(of: name).contains { $0.made.contains(note) && $0.changed.contains(todo) } }
        let work = try #require(library.agentWork(of: name).first { $0.made.contains(note) })
        library.undoSession(work.session.id)
        try await until("the undoing") { library.agentWork(of: name).first { $0.id == work.id }?.session.undoneAt != nil }
        try await until("the to-do open again") { library.snapshot.todo(id)?.isOpen == true && library.snapshot.note(note.id) == nil }

        admin.revoke(try #require(info()), app)
        try await until("revoked") { info() == nil }
        await #expect(throws: (any Error).self) { try await agent.agentSelf() }
    }
}
