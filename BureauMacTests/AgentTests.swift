import AppKit
import BureauClient
import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
@testable import BureauMac

/// Giving to-dos to agents from a window, agents' own among mine, and what Settings › Agents makes of the server's list.
@MainActor
struct AgentTests {
    let library: Library
    let model: WindowModel
    let undo = UndoManager()

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = WindowModel(library: library)
        model.undo = undo
    }

    private func pull(_ records: [(RecordRef, Fields)], by actor: Actor = .agent(agent: "claude-code", session: "s")) throws {
        let states = records.enumerated().map { i, r in
            RecordState(ref: r.0, fields: r.1, clocks: [:], deleted: false, createdBy: actor, updatedBy: actor, seq: Int64(i + 1))
        }
        try library.store.apply(PullResponse(records: states, cursor: Int64(states.count), more: false))
        library.reload()
    }

    private func agent(_ name: String, _ permissions: Set<Permission> = AgentAccess.standard.permissions, scope: Scope = .all, paused: Bool = false,
                       keys: Int = 1, remote: Bool = false) -> AgentInfo {
        AgentInfo(name: name, scope: scope, permissions: Array(permissions), paused: paused, createdAt: Date(), lastUsed: nil, keys: keys, expiresAt: nil, remote: remote)
    }

    @Test func givingSeveralIsOneUndoStep() throws {
        let a = try #require(library.addTodo("a", at: .inbox)), b = try #require(library.addTodo("b", at: .inbox)), done = try #require(library.addTodo("c", at: .inbox))
        model.go(to: .inbox)
        library.complete(done)
        model.selection = [a, b, done]
        model.give(to: "claude-code")
        #expect([a, b, done].map { library.snapshot.todo($0)?.assignee } == ["claude-code", "claude-code", nil], "a finished one isn't given")
        #expect(undo.undoActionName == "Give to Claude Code" && model.canTakeBack)
        undo.undo()
        #expect(library.snapshot.todo(a)?.assignee == nil && library.snapshot.todo(b)?.assignee == nil)
    }

    @Test func aFinishedToDoGoesBackWithAComment() throws {
        let note = RecordRef(.note, .v7()), todo = RecordRef(.todo, .v7())
        try pull([(note, ["kind": "note", "title": "Venues", "body": "Three."]),
                  (todo, ["title": "Find venues", "state": "completed", "completedAt": "2026-12-01T10:00:00Z", "completedBy": "agent/claude-code/s", "assignee": "claude-code", "result": .ref(note.id)])])
        model.go(to: .logbook)
        model.beginSendingBack(todo.id)
        #expect(model.expanded == todo.id && model.sendingBack == todo.id)
        #expect(model.finishedTodo?.resultNote(in: library.snapshot)?.title == "Venues")
        model.agentWords[todo.id] = "Only ones with parking"
        model.sendBack(todo.id)
        #expect(library.snapshot.todo(todo.id)?.work == .answered("Only ones with parking"))
        model.sendBack(todo.id)
        #expect(library.snapshot.todo(todo.id)?.reply == "Only ones with parking", "twice is once")
        #expect(model.expanded == nil && model.sendingBack == nil && model.agentWords.isEmpty)
        undo.undo()
        #expect(library.snapshot.todo(todo.id)?.state == .completed)
    }

    @Test func whatIBeganToSayOutlivesTheCard() throws {
        let id = try #require(library.addTodo("Book", at: .inbox))
        library.set(RecordRef(.todo, id), ["assignee": "claude-code", "question": "One night?", "needsYou": true])
        model.go(to: .inbox)
        model.open(id)
        model.agentWords[id] = "Two"
        model.collapse()
        #expect(model.agentWords[id] == "Two")
        model.answer(id)
        #expect(library.snapshot.todo(id)?.work == .answered("Two") && library.snapshot.todo(id)?.needsYou == false)
    }

    @Test(arguments: [ListID.inbox, .today]) func severalWithoutASortKeyReorder(_ list: ListID) throws {
        let refs = (0..<4).map { _ in RecordRef(.todo, .v7()) }.sorted { $0.id.uuidString < $1.id.uuidString }
        let when: Value = list == .today ? .string(library.today.description) : .null
        try pull(refs.enumerated().map { ($1, ["title": .string("\($0)"), "state": "open", "when": when]) })
        library.addTodo("mine", at: list == .today ? .today(evening: false) : .inbox)
        model.go(to: list)
        func titles() -> [String] { model.content.allTodos.map(\.title) }
        var want = titles()
        func drop(_ title: String, at index: Int) throws {
            let id = try #require(model.content.allTodos.first { $0.title == title }?.id), from = try #require(want.firstIndex(of: title))
            #expect(model.drop([id], into: .plain, at: index))
            want.remove(at: from)
            want.insert(title, at: from < index ? index - 1 : index)
            #expect(titles() == want)
        }
        try drop("3", at: 1)
        try drop("0", at: 5)
        try drop("mine", at: 2)
        try drop("2", at: 0)
        model.selection = [try #require(model.content.allTodos.last?.id)]
        model.moveSelection(up: true)
        want.swapAt(3, 4)
        #expect(titles() == want)
    }

    @Test func onlyAgentsThatCouldDoItAreOffered() throws {
        let work = try #require(library.addArea("Work")), home = try #require(library.addArea("Home"))
        let mine = try #require(library.addTodo("a", at: .area(home)).flatMap(library.snapshot.todo))
        let defaults = try #require(UserDefaults(suiteName: "agent-roster-test"))
        defer { defaults.removePersistentDomain(forName: "agent-roster-test") }
        let roster = AgentRoster(defaults: defaults)
        roster.use(server: "https://a", device: "mac")
        roster.take([agent("muse", scope: Scope(areas: [work])), agent("claude-code"), agent("paused", paused: true), agent("expired", keys: 0),
                     agent("reader", may("read.todos", "read.notes"))])
        #expect(roster.agents.map(\.name) == ["claude-code", "muse"])
        #expect(roster.agents.map { $0.sees([mine], in: library.snapshot) } == [true, false])

        let later = AgentRoster(defaults: defaults)
        later.use(server: "https://b", device: "mac")
        #expect(later.agents.isEmpty, "another server's")
        later.use(server: "https://a", device: "mac")
        #expect(later.agents == roster.agents, "kept for when it can't be asked")
        later.forget()
        roster.use(server: "https://b", device: "mac")
        roster.use(server: "https://a", device: "mac")
        #expect(roster.agents.isEmpty)
    }

    @Test func onlySomeListsStartsFromAllOfThem() throws {
        let work = try #require(library.addArea("Work"))
        var draft = AgentAccessDraft(.standard)
        draft.seesEverything(false, in: library.snapshot)
        #expect(draft.access == AgentAccess(AgentAccess.standard.permissions, Scope(areas: [work], journal: true, unfiled: true)))
        var fewer = draft.choice
        fewer.unfiled = false
        draft.choose(fewer)
        draft.edit { $0.setJournal(false) }
        #expect(draft.access.scope == Scope(areas: [work]))
        // All, and back: the lists chosen before.
        draft.seesEverything(true, in: library.snapshot)
        #expect(draft.access.scope == .all && !draft.access.usesJournal)
        draft.seesEverything(false, in: library.snapshot)
        #expect(draft.access.scope == Scope(areas: [work]))
    }

    @Test func aNewOneIsKeptUntilItsKey() throws {
        let suite = "drafts-\(UUID().uuidString)", store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let drafts = AgentDrafts(defaults: store)
        drafts.use(server: "https://a")
        drafts.add("codex", .mac)
        drafts.add("muse", .mac)
        var access = AgentAccess.standard
        access.set(.update(.todos, .yours), true)
        drafts.keep("muse", .init(place: .cloud, access: access))
        let later = AgentDrafts(defaults: store)
        later.use(server: "https://a")
        #expect(later.names == ["codex", "muse"] && later["codex"] == .init(place: .mac, access: .standard))
        later.add("muse", .mac)
        #expect(later["muse"] == .init(place: .cloud, access: access), "naming it again keeps what it has")
        let e = AgentsSettings.entries([agent("nightly"), agent("codex")], drafts: later)
        #expect(e.map(\.name) == ["codex", "nightly", "muse"] && e.map { $0.info != nil } == [true, true, false])
        later.drop(["muse"])
        #expect(AgentDrafts(defaults: store).names == ["codex"])
        later.use(server: "https://b")
        #expect(later.names.isEmpty, "another server's")
    }

    /// An app signed in is as good as a key, and a code that's waiting isn't an agent that's locked out.
    @Test func signedInWithoutAKey() throws {
        func agent(signIns: Int = 0, codeUntil: Date? = nil, lastUsed: Date? = nil) -> AgentInfo {
            var a = AgentInfo(name: "claude", scope: .all, permissions: Array(AgentAccess.standard.permissions), paused: false, createdAt: .now, lastUsed: lastUsed, keys: 0, expiresAt: nil, remote: true)
            a.signIns = (0..<signIns).map { _ in AgentSignIn(id: UUID(), app: "Claude", host: "claude.ai", createdAt: .now) }
            a.codeUntil = codeUntil
            return a
        }
        let now = Date.now
        #expect(AgentStanding(agent()) == .noKey && AgentStanding(agent(codeUntil: now - 1, lastUsed: now)) == .noKey)
        #expect(AgentStanding(agent(codeUntil: now + 60)) == .waiting && AgentStanding(agent(signIns: 1)) == .waiting)
        #expect(AgentStanding(agent(signIns: 1, lastUsed: now)) == .connected(now))
        let sent = agent(signIns: 1, codeUntil: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(try JSONDecoder().decode(AgentInfo.self, from: JSONEncoder().encode(sent)).signIns.map(\.id) == sent.signIns.map(\.id))

        func offers(_ signsIn: Bool) -> [AgentSetupStep.Content] { AgentPlace.cloud.steps(address: "https://a/mcp", signsIn: signsIn).flatMap(\.contents) }
        #expect(offers(true).contains(.signInCode) && offers(true).contains(.key(.bare)))
        #expect(!offers(false).contains(.signInCode) && offers(false).contains(.key(.bare)), "a server from before it")
    }

    @Test func skillsAreSavedWithoutReplacingAnything() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let skill = try #require(AgentSkill.all.first), mine = folder.appending(path: "\(skill.id).zip")
        try Data("mine".utf8).write(to: mine)
        try AgentSkillsSection.saveAll(AgentSkill.all, in: folder)
        #expect(try Data(contentsOf: mine) == Data("mine".utf8))
        #expect(try Data(contentsOf: folder.appending(path: "\(skill.id) 2.zip")) == skill.archive)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == AgentSkill.all.count + 1)

        let text = SkillText("---\nname: x\ndescription: Use it: often.\n---\n\n# Hi\n\n---\nBye\n")
        #expect(text.description == "Use it: often." && text.body == "# Hi\n\n---\nBye")
        #expect(SkillText("Plain").body == "Plain")
    }

    @Test func aKeyIsMarkedConcealed() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setSecret("not a real key", onlyHere: true)
        #expect(board.string(forType: .string) == "not a real key")
        #expect(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true && board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
    }
}

/// Everything it may do with the journal.
private let journal: Set = may("create.journal", "read.journal", "update.journal", "delete.journal")
private extension AgentAccess {
    mutating func setJournal(_ on: Bool) { for permission in journal { set(permission, on) } }
}
