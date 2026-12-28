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

    private func agent(_ name: String, _ permissions: Set<Permission> = AgentAccess.work.permissions(journal: false), scope: Scope = .all, paused: Bool = false,
                       keys: Int = 1, kind: String? = nil) -> AgentInfo {
        AgentInfo(name: name, scope: scope, permissions: Array(permissions), paused: paused, createdAt: Date(), lastUsed: nil, keys: keys, expiresAt: nil, kind: kind)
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

    /// The server doesn't let agents place things, so theirs have no sort key.
    @Test func aNotificationsReplyAnswersOnlyItsOwnQuestion() throws {
        let notices = AgentNotices(app: AppModel(library: library), store: try #require(UserDefaults(suiteName: "news-\(UUID().uuidString)")))
        let id = UUID.v7(), ref = RecordRef(.todo, id)
        try pull([(ref, ["title": "Compare venues", "state": "open", "assignee": "claude-code", "question": "May or June?", "needsYou": true])])
        let old = try #require(library.snapshot.todo(id).flatMap(AgentNews.init)).key
        library.set(ref, ["question": "Shall I delete the rest?"])
        #expect(!notices.reply("Yes", to: id, key: old))
        #expect(library.snapshot.todo(id)?.work == .asking("Shall I delete the rest?"))
        #expect(notices.reply("No", to: id, key: library.snapshot.todo(id).flatMap(AgentNews.init)?.key))
        #expect(library.snapshot.todo(id)?.work == .answered("No"))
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
                     agent("reader", AgentAccess.look.permissions(journal: false))])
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

    @Test func aMixOfItsOwnIsKept() throws {
        let work = try #require(library.addArea("Work"))
        let mix: Set<Permission> = [.readTodos, .readJournal, .writeJournal, .flagNeedsYou]
        var draft = AgentAccessDraft(agent("nightly", mix), kind: .other)
        #expect(draft.step == nil && draft.readsJournal)
        draft.seesEverything(false, in: library.snapshot)
        #expect(draft.permissions == mix && draft.choice.scope == Scope(areas: [work], journal: true, unfiled: true), "all of them, to leave some out")
        draft.readsJournal = false
        #expect(draft.permissions == mix.subtracting([.readJournal]) && draft.choice.scope.journal, "it still writes there")
        draft.readsJournal = true
        draft.choose(.help)
        #expect(draft.step == .help && draft.readsJournal)
    }

    @Test func anyAgentMayBeLetIntoTheJournal() throws {
        let work = try #require(library.addArea("Work"))
        var draft = AgentAccessDraft(agent("muse", AgentAccess.help.permissions(journal: false)), kind: .muse)
        draft.writesJournal = true
        #expect(draft.step == .help && draft.writesJournal && !draft.readsJournal)
        draft.choose(.work)
        draft.seesEverything(false, in: library.snapshot)
        #expect(draft.step == .work && draft.writesJournal && draft.choice.scope == Scope(areas: [work], journal: true, unfiled: true))
        draft.writesJournal = false
        #expect(!draft.choice.scope.journal)
        // Out of its reach, neither comes on with the other.
        draft = AgentAccessDraft(agent("muse", AgentAccess.help.permissions(journal: true).union([.writeJournal]), scope: Scope(areas: [work])), kind: .muse)
        draft.readsJournal = true
        #expect(draft.readsJournal && !draft.writesJournal)
    }

    @Test func whatANewOneMayDoIsKeptUntilItsKey() throws {
        let suite = "drafts-\(UUID().uuidString)", store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let drafts = AgentDrafts(defaults: store)
        drafts.use(server: "https://a")
        var access = AgentAccessDraft(nil, kind: .muse)
        access.choose(.work)
        access.writesJournal = true
        drafts.keep("muse", access.kept)
        drafts.add("codex")
        let later = AgentDrafts(defaults: store)
        later.use(server: "https://a")
        #expect(later.names == ["codex", "muse"] && later["codex"] == nil)
        let again = AgentAccessDraft(try #require(later["muse"]))
        #expect(again.step == .work && again.writesJournal)
        later.add("muse")
        #expect(later["muse"] != nil, "naming it again keeps what it has")
        later.drop(["muse"])
        #expect(AgentDrafts(defaults: store).names == ["codex"])
        later.use(server: "https://b")
        #expect(later.names.isEmpty, "another server's")
    }

    @Test func settingsListsEveryAgentOnce() {
        let e = AgentsSettings.entries([agent("nightly"), agent("claude-code", kind: "claude-code"), agent("laptop", kind: "claude-code")], added: ["codex", "muse", "nightly"])
        #expect(e.map(\.name) == ["claude-code", "laptop", "claude-duet", "muse", "codex", "nightly"])
        #expect(e.map { $0.info != nil } == [true, true, false, false, false, true])
        #expect(AgentName.make("  My Códex 2! ") == "my-codex-2" && DeviceName.isValid(AgentName.make("Cursor")) && AgentName.make("—").isEmpty)
        #expect(["claude-code", "claude-duet", "my-codex", "Nightly"].map(AgentStyle.name) == ["Claude Code", "Claude Duet", "My codex", "Nightly"])
    }

    @Test func thePageSaysWhatIsInTheWay() {
        #expect(AgentPage.hints(nil, .muse, isOff: false).isEmpty)
        #expect(AgentPage.hints(agent("muse"), .muse, isOff: true).first?.contains("is off") == true)
        #expect(AgentPage.hints(agent("muse"), .muse, isOff: false).first?.contains("whole key") == true)
        #expect(AgentPage.hints(agent("claude-code"), .claudeCode, isOff: false).first?.contains("run the command above again") == true)
        #expect(AgentPage.hints(agent("claude-code", keys: 0), .claudeCode, isOff: false).first?.contains("new one") == true)
    }

    @Test func skillsAreSavedWithoutReplacingAnything() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let skill = try #require(AgentSkill.all.first), mine = folder.appending(path: "\(skill.id).zip")
        try Data("mine".utf8).write(to: mine)
        try AgentSkillsSection.saveAll(in: folder)
        #expect(try Data(contentsOf: mine) == Data("mine".utf8))
        #expect(try Data(contentsOf: folder.appending(path: "\(skill.id) 2.zip")) == skill.archive)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == AgentSkill.all.count + 1)
        #expect(AgentSkillsSection.file(skill, for: .muse).data == Data(skill.text.utf8))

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
