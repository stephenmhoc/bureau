import BureauClient
import BureauCore
import BureauEngine
import BureauKit
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Testing
@testable import BureauAgent
@testable import BureauCLIKit

/// The server's store, reached as an agent's key reaches it.
final class LocalServer: AgentTransport, @unchecked Sendable {
    var store: ServerStore
    var policy: AgentPolicy
    let session: String
    var pushes = 0, losesNextAnswer = false
    /// Every request, in order.
    var requests: [String] = [], isRevoked = false
    private func note(_ what: String) throws {
        requests.append(what)
        if isRevoked { throw SealedClient.Failure.server(status: 401, error: "unauthorized") }
    }

    init(_ store: ServerStore, _ policy: AgentPolicy, session: String) { (self.store, self.policy, self.session) = (store, policy, session) }

    var principal: Principal { .agent(policy, session: session) }
    func push(_ request: PushRequest) async throws -> PushResponse {
        pushes += 1
        try note("push")
        let response = try store.push(request, as: principal)
        if losesNextAnswer { losesNextAnswer = false; throw URLError(.networkConnectionLost) }
        return response
    }
    func pull(_ request: PullRequest) async throws -> PullResponse {
        try note("pull")
        do { return try store.pull(request, as: principal) } catch PullError.agentPaused { throw SealedClient.Failure.server(status: 423, error: "paused") }
    }
    func wait(since: Int64) async throws -> WaitResponse { fatalError() }
    func revisions(_ request: RevisionsRequest) async throws -> RevisionsResponse { try store.revisions(request, as: principal) }
    func revision(_ request: RevisionRequest) async throws -> RevisionResponse { try store.revision(request, as: principal) }
    /// What an attachment's download gives.
    var files: [UUID: Data] = [:]
    func download(attachment: UUID) async throws -> Data {
        guard let file = files[attachment] else { throw SealedClient.Failure.server(status: 404, error: "not_found") }
        return file
    }
    var rules: String?
    func agentSelf() async throws -> AgentSelf {
        try note("me")
        if policy.paused { throw SealedClient.Failure.server(status: 423, error: "paused") }
        return AgentSelf(name: policy.name, permissions: policy.permissions, scope: policy.scope, limits: policy.limits,
                  today: try store.usage(of: policy.name), timeZone: try store.timeZone()?.identifier, rules: rules)
    }
}

@MainActor
struct MCPTests {
    let store: ServerStore
    let server: LocalServer
    let mcp: MCPServer
    let link: AgentLink
    /// The owner's device.
    let mac: ReplicaStore

    init() throws { try self.init(Set(Permission.allCases)) }

    init(_ permissions: Set<Permission>, scope: Scope = .all) throws {
        store = try ServerStore(nextCopy: NextCopy.onServer)
        server = LocalServer(store, AgentPolicy(name: "scout", permissions: permissions, scope: scope), session: "s1")
        link = try AgentLink(transport: server, session: "s1")
        mcp = MCPServer(host: AgentTools(link))
        mac = try ReplicaStore(actor: .user(device: "mac"), node: "mac")
    }

    func syncMac() throws {
        let me = Principal.device(name: "mac", scope: .all)
        while case let ops = try mac.pending(), !ops.isEmpty { _ = try mac.acknowledge(try store.push(ops, as: me)) }
        while true { let page = try store.pull(try mac.nextPull(), as: me); try mac.apply(page); if !page.more { break } }
    }

    static let meta: Value = .object(["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": .object([:])])

    func rpc(_ method: String, _ params: Fields = [:], meta: Value? = meta) async throws -> Fields {
        var params = params
        params["_meta"] = meta
        guard case .object(let m) = Value(json: try JSONSerialization.jsonObject(with: Data(await mcp.answer(id: 7, method: method, params: params).utf8))) else { return [:] }
        #expect(m["id"] == 7 && m["jsonrpc"] == "2.0")
        return m
    }

    func tools() async throws -> [String] {
        guard case .array(let tools)? = try await rpc("tools/list")["result"]?["tools"] else { return [] }
        return tools.compactMap { $0["name"]?.string }
    }

    /// The structured result, or the words of the failure under `error`.
    func call(_ name: String, _ arguments: Fields = [:]) async throws -> Value {
        let r = try #require(try await rpc("tools/call", ["name": .string(name), "arguments": .object(arguments)])["result"])
        guard case .array(let content)? = r["content"], let text = content.first?["text"]?.string else { Issue.record("no content"); return .null }
        if r["isError"] == true { return .object(["error": .string(text)]) }
        #expect(Value(json: try JSONSerialization.jsonObject(with: Data(text.utf8))) == r["structuredContent"])
        return r["structuredContent"] ?? .null
    }

    // MARK: Protocol

    @Test func speaksTheCurrentProtocol() async throws {
        let d = try await rpc("server/discover")["result"]
        #expect(d?["resultType"] == "complete" && d?["cacheScope"] == "private" && d?["capabilities"] == .object(["tools": .object([:])]))
        #expect(d?["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == "bureau")
        #expect(try await rpc("tools/list", meta: nil)["error"]?["code"] == -32602)
        let old = try await rpc("tools/list", meta: .object(["io.modelcontextprotocol/protocolVersion": "1900-01-01", "io.modelcontextprotocol/clientCapabilities": .object([:])]))
        #expect(old["error"]?["code"] == -32022 && old["error"]?["data"]?["requested"] == "1900-01-01")
        #expect(try await rpc("resources/list")["error"]?["code"] == -32601)
        #expect(try await rpc("tools/call", ["name": "nope"])["error"]?["code"] == -32602)
        #expect(try await rpc("ping")["error"]?["code"] == -32601, "gone from this version")
    }

    @Test func speaksTheHandshakeProtocolsToo() async throws {
        let i = try await rpc("initialize", ["protocolVersion": "2025-06-18", "capabilities": .object([:])], meta: nil)["result"]
        #expect(i?["protocolVersion"] == "2025-06-18" && i?["serverInfo"]?["name"] == "bureau" && i?["resultType"] == nil)
        #expect(try await rpc("ping", meta: nil)["result"] == .object([:]))
        guard case .array(let tools)? = try await rpc("tools/list", meta: nil)["result"]?["tools"] else { Issue.record("no tools"); return }
        #expect(tools.count == 25 && tools.allSatisfy { $0["inputSchema"]?["type"] == "object" && $0["title"]?.string?.isEmpty == false })
        #expect(try await rpc("initialize", ["protocolVersion": "2030-01-01"], meta: nil)["result"]?["protocolVersion"] == "2025-11-25")
    }

    @Test func readsMessages() {
        func kind(_ s: String) -> String {
            switch MCPServer.read(Data(s.utf8)) {
            case .request(let id, let m, _): "\(m) \(id)"
            case .cancel(let id): "cancel \(id)"
            case .ignored: "ignored"
            case .bad(let answer): answer.contains("-32700") ? "parse" : answer.contains("-32600") ? "invalid" : "?"
            }
        }
        #expect(kind(#"{"jsonrpc":"2.0","id":"a","method":"x","params":{"n":1.5,"b":true}}"#) == "x \"a\"")
        #expect(kind(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == "ignored")
        #expect(kind(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3}}"#) == "cancel 3")
        #expect(kind("{nope") == "parse" && kind("[]") == "invalid" && kind(#"{"jsonrpc":"2.0","id":null,"method":"x"}"#) == "invalid")
        #expect(kind(#"{"jsonrpc":"2.0","id":1,"result":{}}"#) == "ignored")
    }

    /// Its one tool finishes when told to.
    final class SlowHost: ToolHost {
        let instructions = ""
        var gate: CheckedContinuation<Void, Never>?
        var started: (() -> Void)?
        func tools() async throws -> [Tool] { [Tool(name: "slow", description: "", input: .object(["type": "object"]), readOnly: true)] }
        func call(_ name: String, _ arguments: Fields) async throws -> Value {
            await withCheckedContinuation { gate = $0; started?() }
            return .object([:])
        }
    }

    @Test func servesInOrderAndDropsWhatsCancelled() async throws {
        let host = SlowHost(), mcp = MCPServer(host: host), (start, started) = AsyncStream.makeStream(of: Void.self)
        host.started = { started.finish() }
        // While the first call runs, the second is cancelled, and so is the first; the third waits its turn.
        var said = [#""id":1,"method":"initialize","params":{}"#, #""id":2,"method":"tools/call","params":{"name":"slow"}"#,
                    #""id":3,"method":"tools/call","params":{"name":"slow"}"#, #""id":4,"method":"ping""#,
                    #""method":"notifications/cancelled","params":{"requestId":3}"#, #""method":"notifications/cancelled","params":{"requestId":2}"#]
        let lines = AsyncStream<Data> { @MainActor in
            if said.count == 2 { for await _ in start {} }
            // Asking for more, it has taken in the last.
            guard !said.isEmpty else { host.gate?.resume(); host.gate = nil; return nil }
            return Data((#"{"jsonrpc":"2.0","# + said.removeFirst() + "}").utf8)
        }
        var sent: [String] = []
        await mcp.serve(lines) { sent.append($0) }
        #expect(sent.count == 2 && sent[0].contains(#""id":1"#) && sent[1].contains(#""id":4"#))
    }

    // MARK: Permissions

    @Test func offersOnlyWhatTheKeyAllows() async throws {
        let all = try await tools()
        #expect(all.count == 25 && all.first == "catch_up" && all.contains("add_todo"))
        server.policy.permissions = may("read.todos", "create.todos")
        #expect(try await tools() == ["catch_up", "skill", "today", "list", "projects", "find", "read_todo", "view_images", "activity", "add_todo", "add_todos", "add_project"])
        #expect(try await rpc("tools/call", ["name": "write_journal", "arguments": .object(["title": "a", "body": "b"])])["error"]?["code"] == -32602)
        server.policy.permissions = may("create.todos")
        #expect(try await tools() == ["catch_up", "skill", "add_todo", "add_todos", "add_project"])
        let made = try await call("add_todo", ["title": "Blind"])
        #expect(made["done"] == true && made["id"] != nil, "says so without being able to read it")
    }

    // MARK: To-dos

    @Test func addsOnceAndFinishesItsOwn() async throws {
        let area = RecordRef(.area, .v7()), mine = RecordRef(.todo, .v7())
        try mac.perform(.create(["title": "Home"]), on: area)
        try mac.perform(.create(["title": "Mine", "state": "open", "when": "anytime"]), on: mine)
        try syncMac()
        let args: Fields = ["title": "Water plants", "list": "home", "deadline": "2027-01-05", "tags": .array(["@garden"])]
        let a = try await call("add_todo", args)
        #expect(a["state"] == "open" && a["area"]?["title"] == "Home" && a["deadline"] == "2027-01-05" && a["tags"] == .array(["garden"]))
        let b = try await call("add_todo", args)
        #expect(b["duplicate"] == true && b["id"] == a["id"])
        #expect(try await call("list", ["list": "Home"])["sections"]?[0]?["todos"]?[0]?["id"] == a["id"])

        let id = try #require(a["id"])
        #expect(try await call("update_todo", ["id": id, "deadline": "", "notes": "Weekly"])["deadline"] == nil)
        #expect(try await call("finish_todo", ["id": id])["state"] == "completed")
        server.policy.permissions.subtract(may("update.todos.yours", "update.todos.others", "complete.todos.yours", "complete.todos.others", "delete.todos.yours", "delete.todos.others", "delete.notes.yours", "delete.notes.others"))
        try await link.identify()
        for name in ["finish_todo", "update_todo"] {
            let r = try await call(name, ["id": .ref(mine.id)].merging(name == "update_todo" ? ["title": "x"] : [:]) { $1 })
            #expect(r["error"]?.string?.contains("doesn't let this agent") == true)
        }
        #expect(try await call("add_todo", ["title": "x", "when": "tomorrow 9am"])["error"] != nil, "agents can't set reminders")
        #expect(try await call("add_todo", ["title": "x", "nope": 1])["error"]?.string?.contains("nope") == true)
        #expect(try await call("add_todo", ["title": "x", "list": "nowhere"])["error"] != nil)
        #expect(try await call("flag_for_me", ["title": "Approve"])["needsYou"] == true)
        #expect(try await call("projects")["areas"]?[0]?["title"] == "Home")
        #expect(try await call("find", ["query": "wat"])["todos"]?[0]?["id"] == a["id"])
        #expect(try await call("activity", ["since": "1h"])["changes"]?[0]?["change"] == "created")
        #expect(try await call("activity", ["since": "soon"])["error"] != nil)
    }

    @Test func saysWhatItsLimitsAreAndWhenOneIsReached() async throws {
        server.policy.limits = AgentLimits(suggestions: 2, needsYou: 0)
        try store.setTimeZone(try #require(TimeZone(identifier: "Europe/London")))
        guard case .array(let tools)? = try await rpc("tools/list")["result"]?["tools"] else { Issue.record("no tools"); return }
        #expect(tools.first { $0["name"] == "add_todo" }?["description"]?.string?.contains("At most 2 new to-dos") == true)
        #expect(try await call("add_todo", ["title": "a"])["left_today"] == 1)
        #expect(try await call("add_todo", ["title": "b"])["left_today"] == 0)
        let refused = try await call("add_todo", ["title": "c"])["error"]?.string
        #expect(refused == "This agent has made all 2 of the new to-dos, projects and headings it may make today. The count starts again at midnight (Europe/London). Don't retry today, and don't add it another way.")
        #expect(try await call("flag_for_me", ["title": "d"])["error"] == "The owner lets this agent make no questions and flags. Don't retry.")
        #expect(try store.usage(of: "scout").blockedNeedsYou == 1)
    }

    @Test func asksTheServerNoMoreThanItNeeds() async throws {
        try await link.identify()
        _ = try await call("today")
        server.requests = []
        _ = try await call("today")
        #expect(server.requests == ["pull"])
        server.requests = []
        #expect(try await call("add_todo", ["title": "a"])["left_today"] == 19)
        #expect(server.requests == ["pull", "push", "pull"], "looks first whether it's there already")
        server.requests = []
        #expect(try await call("skill", ["name": "bureau"])["skill"]?.string?.hasPrefix("Bureau holds") == true && server.requests.isEmpty)
        #expect(try await call("write_journal", ["title": "t", "body": "b"])["left_today"] == 19)
        // Paused, and then revoked, it hears of it on the very next call, whichever that is.
        server.policy.paused = true
        for (tool, arguments) in [("today", [:]), ("add_todo", ["title": "b"]), ("write_note", ["title": "t", "body": "b"])] as [(String, Fields)] {
            #expect(try await call(tool, arguments)["error"]?.string?.contains("paused") == true, "\(tool)")
        }
        server.policy.paused = false
        _ = try await call("today")
        server.isRevoked = true
        #expect(try await call("add_todo", ["title": "c"])["error"]?.string?.contains("key") == true)
        #expect(try await call("today")["error"]?.string?.contains("key") == true)
    }

    @Test func newNotesHaveADailyLimitToo() async throws {
        server.policy.limits = AgentLimits(suggestions: 1, needsYou: 1, notes: 1)
        #expect(try await call("write_note", ["title": "t", "body": "b"])["left_today"] == 0)
        #expect(try await call("write_journal", ["title": "t", "body": "b"])["error"]?.string?.contains("new notes and journal entries") == true)
        #expect(try await call("write_note", ["title": "t", "body": .string(String(repeating: "x", count: AgentLimits.maxTextBytes + 1))])["error"]?.string?.contains("too long") == true)
    }

    @Test func todayIsTheOwnersWhereverItRuns() async throws {
        // Always a different day from the one here for part of the day, and from each other for all but an hour of it.
        for name in ["Pacific/Kiritimati", "Pacific/Pago_Pago"] {
            let zone = try #require(TimeZone(identifier: name))
            try store.setTimeZone(zone)
            try await link.identify()   // or it hears of it within a minute
            #expect(try await call("add_todo", ["title": .string(name), "deadline": "today"])["deadline"] == .string(LocalDay.of(Date(), in: zone)))
        }
    }

    @Test func aLostAnswerDoesntAddTwice() async throws {
        _ = try await call("today")
        server.losesNextAnswer = true
        #expect(try await call("add_todo", ["title": "Once"])["done"] == true)
        #expect(server.pushes == 2)
        #expect(try store.allRecords().count { $0.ref.type == .todo } == 1)
    }

    @Test func aScopedAgentFilesWhereItMay() async throws {
        let work = UUID.v7(), home = UUID.v7()
        let t = try MCPTests(may("read.todos", "create.todos"), scope: Scope(areas: [work]))
        try t.mac.perform(.create(["title": "Work"]), on: RecordRef(.area, work))
        try t.mac.perform(.create(["title": "Home"]), on: RecordRef(.area, home))
        try t.syncMac()
        #expect(try await t.call("add_todo", ["title": "x"])["area"]?["title"] == "Work")
        #expect(try await t.call("add_todo", ["title": "y", "list": "Home"])["error"] != nil)
    }

    // MARK: Notes

    @Test func editsANoteByReplacingWhatItRead() async throws {
        let note = RecordRef(.note, .v7())
        try mac.perform(.create(["kind": "note", "title": "Plan", "body": "one\ntwo\nthree\n"]), on: note)
        try syncMac()
        let read = try await call("read_note", ["id": .ref(note.id)]), seq = try #require(read["seq"])
        #expect(read["body"] == "one\ntwo\nthree\n" && seq == 0)
        func edit(_ old: Value, _ new: Value, seq: Value) async throws -> Value {
            try await call("edit_note", ["id": .ref(note.id), "base_seq": seq, "edits": .array([.object(["old_text": old, "new_text": new])])])
        }
        #expect(try await edit("four", "x", seq: seq)["error"]?.string?.contains("isn't in the note") == true)
        #expect(try await edit("e", "x", seq: seq)["error"]?.string?.contains("more than once") == true)
        #expect(try await edit("one", "one", seq: seq)["error"] != nil)
        #expect(try await edit("one", "x", seq: 9)["error"] != nil)
        #expect(server.pushes == 0, "nothing was sent")

        #expect(try await edit("two", "TWO", seq: seq)["seq"] == 1)
        // I change another line; the agent still edits from what it read.
        try syncMac()
        try mac.editNote(note, body: "one\nTWO\nthree, by me\n")
        try syncMac()
        let merged = try await edit("one", "ONE", seq: 1)
        #expect(merged["done"] == true && merged["conflicts"] == nil)
        #expect(try await call("read_note", ["id": .ref(note.id)])["body"] == "ONE\nTWO\nthree, by me\n")
        // And the same line: mine stays, its version is set aside.
        let clash = try await edit("three", "THREE", seq: 1)
        #expect(clash["conflicts"] == 1 && clash["message"]?.string?.contains("Don't retry") == true)
        #expect(try await call("read_note", ["id": .ref(note.id)])["body"] == "ONE\nTWO\nthree, by me\n")
        try syncMac()
        #expect(try mac.record(note)?.fields[Schema.unreviewed] == 2 && mac.record(note)?.fields[Schema.conflicts] == 1)
    }

    @Test func deletesOnlyWhatItWrote() async throws {
        server.policy.permissions.subtract(may("complete.todos.yours", "complete.todos.others", "delete.todos.yours", "delete.todos.others", "delete.notes.yours", "delete.notes.others"))
        let draft = try await call("write_note", ["title": "Draft", "body": "x"]), entry = try await call("write_journal", ["title": "Tonight", "body": "x"])
        for id in [draft["id"], entry["id"]] { #expect(try await call("delete_note", ["id": try #require(id)])["done"] == true) }
        #expect(try store.allRecords().filter { $0.ref.type == .note }.allSatisfy { $0.deleted && !$0.purged }, "in the Trash, where I can put them back")
        #expect(try await call("delete_note", ["id": try #require(draft["id"])])["error"]?.string?.contains("No note") == true)
        // Mine, and one of its own that I've changed.
        let mine = RecordRef(.note, .v7())
        try mac.perform(.create(["kind": "note", "title": "Mine", "body": "x"]), on: mine)
        let kept = try await call("write_note", ["title": "Kept", "body": "one\n"])
        try syncMac()
        let its = try #require(mac.records(.note).first { $0.fields["title"] == "Kept" }).ref
        try mac.editNote(its, body: "one, and mine\n")
        try syncMac()
        #expect(try await call("delete_note", ["id": .ref(mine.id)])["error"]?.string?.contains("the owner's notes") == true)
        #expect(try await call("delete_note", ["id": try #require(kept["id"])])["error"]?.string?.contains("the owner's") == true)
        #expect(try store.record(mine)?.deleted == false && store.record(its)?.deleted == false)
    }

    @Test func writesNotesAndTheJournal() async throws {
        let n = try await call("write_note", ["title": "Findings", "body": "# A\n"])
        #expect(n["kind"] == "note" && n["body"] == nil)
        #expect(try await call("list", ["list": "notes"])["notes"]?[0]?["title"] == "Findings")
        #expect(try await call("write_journal", ["title": "Tonight", "body": "Did things."])["kind"] == "journal")
        #expect(try await call("read_my_note_for_tonight")["note"] == .null)
        try mac.perform(.create(["kind": "nightly_note", "body": "Look at the build."]), on: RecordRef(.note, .v7()))
        try syncMac()
        #expect(try await call("read_my_note_for_tonight")["note"]?["body"] == "Look at the build.")
        // One from another night isn't tonight's.
        let old = Nightly.night(at: Date(timeIntervalSinceNow: -3 * 86_400), in: .current)
        try mac.perform(.create(["kind": "nightly_note", "body": "Old."]), on: RecordRef(.note, Nightly.noteID(old)))
        try syncMac()
        #expect(try await call("read_my_note_for_tonight")["note"]?["body"] == "Look at the build.")
        #expect(try await call("write_note", ["title": "No text"])["error"] == "body is missing.")
    }

    /// Filing a note needs the lists' names and nothing else of them.
    @Test func anAgentForNotesFilesThemByName() async throws {
        let t = try MCPTests(may("read.notes", "create.notes", "update.notes.own", "delete.notes.own"))
        let area = RecordRef(.area, .v7()), project = RecordRef(.project, .v7())
        try t.mac.perform(.create(["title": "Home"]), on: area)
        try t.mac.perform(.create(["title": "Garden", "area": .ref(area.id), "notes": "hidden words"]), on: project)
        try t.mac.perform(.create(["title": "hidden to-do", "state": "open", "project": .ref(project.id)]), on: RecordRef(.todo, .v7()))
        try t.syncMac()
        let lists = try await t.call("projects")
        #expect(lists["areas"]?[0]?["title"] == "Home" && lists["areas"]?[0]?["projects"]?[0]?["title"] == "Garden")
        #expect(try await t.call("write_note", ["title": "Beds", "body": "x", "list": "garden"])["project"]?["title"] == "Garden")
        let list = try await t.call("list", ["list": "Garden"])
        #expect(list["notes"]?[0]?["title"] == "Beds")
        #expect(!"\(lists)\(list)".contains("hidden"))
    }

    /// An app from before 0.7 made areas for notes alone. They're areas like any other now.
    @Test func whatWasAFolderIsAnArea() async throws {
        let folder = RecordRef(.area, .v7())
        try mac.perform(.create(["title": "Recipes", "holds": "notes"]), on: folder)
        try syncMac()
        #expect(try await call("projects")["areas"]?[0]?["title"] == "Recipes")
        #expect(try await call("write_note", ["title": "Soup", "body": "lentils", "list": "recipes"])["area"]?["title"] == "Recipes")
        #expect(try await call("list", ["list": "Recipes"])["notes"]?[0]?["title"] == "Soup")
        #expect(try await call("find", ["query": "lentils", "list": "Recipes"])["notes"]?[0]?["area"] == "Recipes")
        #expect(try await call("add_todo", ["title": "Buy lentils", "list": "Recipes"])["area"]?["title"] == "Recipes")
        #expect(try await call("list", ["list": "Agent Notes"])["error"] == nil, "as the owner calls the journal")
    }

    @Test func theInboxHasNotesToo() async throws {
        try mac.perform(.create(["title": "Work"]), on: RecordRef(.area, .v7()))
        try mac.perform(.create(["title": "Buy milk", "state": "open", "when": .string("2026-12-21")]), on: RecordRef(.todo, .v7()))
        try syncMac()
        let note = try await call("write_note", ["title": "Idea", "body": "x"])
        #expect(note["done"] == true && note["area"] == nil)
        #expect(try await call("write_note", ["title": "Other", "body": "x", "list": "Inbox"])["area"] == nil)
        let inbox = try await call("list", ["list": "inbox"])
        #expect(inbox["sections"]?[0]?["todos"]?[0]?["title"] == "Buy milk", "one with a date and no list")
        #expect(inbox["notes"]?[0]?["title"] != nil && inbox["notes"]?[1]?["title"] != nil)

        // One that may read only notes sees those, and none of the to-dos.
        let reader = try MCPTests(may("read.notes"))
        try reader.mac.perform(.create(["title": "Idea", "kind": "note", "body": "x"]), on: RecordRef(.note, .v7()))
        try reader.mac.perform(.create(["title": "Buy milk", "state": "open"]), on: RecordRef(.todo, .v7()))
        try reader.syncMac()
        let seen = try await reader.call("list", ["list": "Inbox"])
        #expect(seen["notes"]?[0]?["title"] == "Idea" && seen["sections"]?[0] == nil)
    }

    /// Work must never end up in Personal because nobody said.
    @Test func oneWithSeveralListsAndNoInboxHasToSayWhich() async throws {
        let home = RecordRef(.area, .v7()), work = RecordRef(.area, .v7())
        func limited(_ areas: [RecordRef]) throws -> MCPTests {
            let t = try MCPTests(Set(Permission.allCases), scope: Scope(everything: false, areas: Set(areas.map(\.id)), projects: [], journal: false, unfiled: false))
            try t.mac.perform(.create(["title": "Personal"]), on: home)
            try t.mac.perform(.create(["title": "Work"]), on: work)
            try t.syncMac()
            return t
        }
        let two = try limited([home, work])
        for (tool, args) in [("write_note", ["title": "Plan", "body": "x"]), ("add_todo", ["title": "Plan"]), ("add_todo", ["title": "Plan", "list": "inbox"]), ("add_project", ["title": "Plan"])] as [(String, Fields)] {
            let error = try await two.call(tool, args)["error"]?.string
            #expect(["Personal", "Work", "say which"].allSatisfy { error?.contains($0) == true })
        }
        #expect(two.link.library.snapshot.notes.isEmpty && two.link.library.snapshot.todos.isEmpty && two.link.library.snapshot.projects.isEmpty)
        #expect(try await two.call("write_note", ["title": "Plan", "body": "x", "list": "Work"])["area"]?["title"] == "Work")
        #expect(try await limited([work]).call("write_note", ["title": "Plan", "body": "x"])["area"]?["title"] == "Work", "with one there's nothing to ask")
    }

    /// The server is restored from a backup while an agent is at work: it reads what's there now, and its next change goes in.
    @Test func goesOnAfterARestore() async throws {
        #expect(try await call("write_note", ["title": "Kept", "body": "x"])["done"] == true)
        let path = FileManager.default.temporaryDirectory.appending(path: "mcp-restore-\(UUID().uuidString).sqlite").path
        defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + end) } }
        try await server.store.db.writeWithoutTransaction { try $0.execute(sql: "VACUUM INTO ?", arguments: [path]) }
        #expect(try await call("write_note", ["title": "Lost", "body": "x"])["done"] == true)
        server.store = try ServerStore(path: path)
        try server.store.beginAfterRestore()
        func titles() async throws -> [String] {
            guard case .array(let notes)? = try await call("list", ["list": "notes"])["notes"] else { return [] }
            return notes.compactMap { $0["title"]?.string }.sorted()
        }
        #expect(try await titles() == ["Kept"])
        #expect(try await call("write_note", ["title": "After", "body": "x"])["done"] == true)
        #expect(try await titles() == ["After", "Kept"])
    }

    // MARK: Text edits

    @Test func textEditsMatchExactlyOnce() throws {
        func apply(_ text: String, _ edits: (String, String)...) throws -> String { try TextEdit.apply(edits.map { TextEdit(old: $0.0, new: $0.1) }, to: text) }
        #expect(try apply("a b c", ("c", "C"), ("a", "b")) == "b b C", "looked for in the text as it was")
        #expect(throws: TextEdit.Failure.repeated(1)) { try apply("aaa", ("aa", "x")) }
        #expect(throws: TextEdit.Failure.overlapping(1, 2)) { try apply("abc", ("ab", "x"), ("bc", "y")) }
        #expect(throws: TextEdit.Failure.missing(2)) { try apply("abc", ("a", "x"), ("A", "y")) }
        #expect(throws: TextEdit.Failure.empty(1)) { try apply("abc", ("", "x")) }
        #expect(try apply("tea ☕️ é\r\n", ("☕️ é", "🍵")) == "tea 🍵\r\n")
        #expect(throws: TextEdit.Failure.missing(1)) { try apply("e\u{301}", ("\u{e9}", "x")) }
    }

    // MARK: Keys

    @Test func readsTheKeyFromTheEnvironment() throws {
        let env = CLIEnvironment(keychainService: "com.merimerimeri.bureau.tests.none", environment: [:]), key = "bur_" + String(repeating: "a", count: 40)
        let config = Envelope.KeyConfig(keyID: 1, publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey).encoded.base64EncodedString()
        let c = try AgentKey.load(env, environment: ["BUREAU_KEY": key, "BUREAU_SERVER": "https://example.com", "BUREAU_SERVER_KEY": config])
        #expect(c.token == key && c.serverURL.host() == "example.com")
        #expect(throws: CLIError.self) { try AgentKey.load(env, environment: ["BUREAU_KEY": "bud_x", "BUREAU_SERVER": "https://example.com", "BUREAU_SERVER_KEY": config]) }
        #expect(throws: CLIError.self) { try AgentKey.load(env, environment: ["BUREAU_KEY": key, "BUREAU_SERVER": "http://example.com", "BUREAU_SERVER_KEY": config]) }
        #expect(throws: CLIError.self) { try AgentKey.load(env, environment: ["BUREAU_KEY": key, "BUREAU_SERVER": "https://example.com"]) }
    }

    /// An agent's shell never gets to use my key when there's one of its own, however wrong.
    @Test func commandsUseTheAgentsKeyWhenThereIsOne() throws {
        let env = CLIEnvironment(keychainService: "com.merimerimeri.bureau.tests.acting-\(UUID().uuidString)", environment: [:])
        let key = "bur_" + String(repeating: "a", count: 40)
        let config = Envelope.KeyConfig(keyID: 1, publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey).encoded.base64EncodedString()
        let server = ["BUREAU_SERVER": "https://example.com", "BUREAU_SERVER_KEY": config]
        func token(_ environment: [String: String]) throws -> String? {
            switch try Acting.now(env, environment: environment.merging(server) { $1 }) {
            case .owner: nil
            case .agent(let c): c.token
            }
        }
        #expect(try token(["BUREAU_KEY": key]) == key)
        for bad in ["", "bud_mine", "bur_short"] { #expect(throws: CLIError.self) { try token(["BUREAU_KEY": bad]) } }
        #if canImport(Security)
        #expect(try token([:]) == nil)
        #expect(throws: CLIError.self, "no key of its own, and never mine") { try token(["CLAUDECODE": "1"]) }

        try env.agentKeychain.save(try AgentKey.connection(key: key, env, environment: server))
        defer { try? env.agentKeychain.delete() }
        #expect(try token(["CLAUDECODE": "1"]) == key && token(["CODEX_THREAD_ID": "x"]) == key)
        #expect(try token([:]) == nil && token(["CLAUDECODE": ""]) == nil, "a shell of mine")

        // Several: the one that's running, by name, and otherwise none.
        let saved = SavedAgents(env)
        func other(_ name: String, _ letter: String) throws -> String {
            var c = try AgentKey.connection(key: "bur_" + String(repeating: letter, count: 40), env, environment: server)
            c.deviceName = name
            try saved.save(c)
            return c.token
        }
        defer { for name in saved.names() { _ = try? saved.remove(name) } }
        let code = try other("claude-code", "b"), codex = try other("codex", "c")
        #expect(saved.names() == ["agent", "claude-code", "codex"])
        #expect(try token(["CLAUDECODE": "1"]) == code && token(["CODEX_CI": "1"]) == codex)
        for unsure in [["GEMINI_CLI": "1"], ["CLAUDECODE": "1", "CODEX_CI": "1"]] { #expect(throws: CLIError.self) { try token(unsure) } }
        #expect(try AgentKey.load(env, environment: [:]).token == key, "`bureau mcp` as it was set up before")
        #expect(try AgentKey.load(env, agent: "codex", environment: ["CLAUDECODE": "1"]).token == codex)
        #expect(throws: CLIError.self) { try AgentKey.load(env, agent: "nobody", environment: [:]) }
        #expect(try saved.remove("codex") && saved.names() == ["agent", "claude-code"] && !saved.remove("codex"))
        #else
        #expect(throws: CLIError.self) { try token([:]) }
        #endif
        #expect(AgentLink.commandSession(["CLAUDE_CODE_SESSION_ID": "ab-1"]) == "ab-1" && AgentLink.commandSession(["BUREAU_SESSION": "a\nb"]).hasPrefix("cli-"))
    }
}

extension Value {
    subscript(_ key: String) -> Value? { if case .object(let o) = self { o[key] } else { nil } }
    subscript(_ i: Int) -> Value? { if case .array(let a) = self, a.indices.contains(i) { a[i] } else { nil } }
}
