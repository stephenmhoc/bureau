import BureauClient
import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
import UIKit
import UserNotifications
@testable import Bureau

/// Agents on the iPhone: giving to-dos and answering, what's said about them outside the app, and what they may do.
@Suite(.serialized) @MainActor
struct AgentTests {
    let library: Library
    let model: ScreenModel
    let undo = UndoManager()

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = ScreenModel(library: library)
        model.undo = undo
        AgentReplies.store = UserDefaults(suiteName: "AgentTests")
        AgentReplies.forget()
    }

    private func defaults() -> UserDefaults {
        let name = "AgentTests-\(UUID().uuidString)"
        return UserDefaults(suiteName: name)!
    }

    private func add(_ title: String = "Compare venues", _ fields: Fields = [:]) -> UUID { library.addTodo(title, at: .today(evening: false), fields: fields)! }
    private func todo(_ id: UUID) throws -> Todo { try #require(library.snapshot.todo(id)) }

    /// As an agent's changes arrive from the server.
    private func pull(_ records: [(RecordRef, Fields)], by: Actor) throws {
        try library.store.apply(PullResponse(records: records.enumerated().map { i, r in
            RecordState(ref: r.0, fields: r.1, clocks: [:], deleted: false, createdBy: by, updatedBy: by, seq: Int64(i + 1))
        }, cursor: Int64(records.count), more: false))
        library.reload()
    }

    @Test func givingSeveralIsOneUndoStep() throws {
        let ids = [add("One"), add("Two")]
        model.startSelecting()
        model.give(ids, to: "claude-code")
        #expect(try ids.map { try todo($0).assignee } == ["claude-code", "claude-code"])
        #expect(!model.isSelecting)
        model.undoLast()
        #expect(try ids.map { try todo($0).assignee } == [nil, nil])
        model.give([ids[0]], to: "muse")
        model.give(ids, to: nil)
        #expect(try todo(ids[0]).work == nil)
    }

    @Test func aQuestionOpensReadyToAnswer() throws {
        let id = add("Compare venues", ["assignee": "claude-code", "question": "May or June?", "needsYou": true])
        model.open(id)
        let card = try #require(model.card)
        #expect(card.focus == .reply)
        card.reply = "Ju"
        // Half an answer isn't sent by leaving, and isn't lost.
        model.close()
        #expect(try todo(id).isAsking)
        model.open(id)
        #expect(model.card?.reply == "Ju")
        model.card?.reply = "June"
        model.sendReply()
        #expect(try todo(id).work == .answered("June"))
        #expect(try !todo(id).needsYou)
        #expect(model.card?.reply == "" && AgentReplies[id] == "")
        model.undoLast()
        #expect(try todo(id).work == .asking("May or June?"))
    }

    @Test func anAnswerImChangingIsNoDraftUntilItDiffers() throws {
        let id = add("Compare venues", ["assignee": "claude-code", "question": "May or June?", "reply": "June"])
        model.open(id)
        model.card?.startReply("June")
        #expect(AgentReplies[id] == "")
        model.card?.reply = "Jun"
        #expect(AgentReplies[id] == "Jun")
        // Left half typed, it's there to see when the to-do is opened again.
        model.close()
        model.open(id)
        #expect(model.card?.isReplying == true && model.card?.reply == "Jun")
    }

    @Test func whatCameBackCanBeSentBack() throws {
        let id = add("Compare venues", ["assignee": "claude-code"])
        library.set(RecordRef(.todo, id), ["state": "completed", "completedAt": .string(Date.now.ISO8601Format()), "completedBy": .string(Actor.agent(agent: "claude-code", session: "s1").description)])
        model.go(to: .logbook)
        model.startSendingBack(id)
        #expect(model.card?.isReplying == true)
        model.card?.reply = "Only with parking"
        model.sendReply()
        #expect(try todo(id).isOpen)
        #expect(try todo(id).work == .answered("Only with parking"))
    }

    @Test func theirToDosDragAmongMine() throws {
        let mine = ["One", "Two"].map { library.addTodo($0, at: .inbox)! }
        let theirs = [UUID.v7(), .v7()]
        try pull(theirs.map { (RecordRef(.todo, $0), ["title": "Theirs", "state": "open"]) }, by: .agent(agent: "claude-code", session: "s"))
        model.go(to: .inbox)
        func order() -> [UUID] { model.content.allTodos.map(\.id) }
        #expect(Set(order()) == Set(mine + theirs))
        model.drop([theirs[0]], into: .plain, at: 4)
        #expect(order().last == theirs[0])
        model.drop([mine[1]], into: .plain, at: 0)
        #expect(order().first == mine[1])
        model.drop([theirs[1]], into: .plain, at: 3)
        #expect(order() == [mine[1], mine[0], theirs[1], theirs[0]])
    }

    @Test func whomToGiveToIsRememberedWithoutKeysOrThoseWhoCant() throws {
        func agent(_ name: String, _ p: Set<Permission>, paused: Bool = false, keys: Int = 1) -> AgentInfo {
            AgentInfo(name: name, scope: .all, permissions: Array(p), paused: paused, createdAt: .now, lastUsed: nil, keys: keys, expiresAt: nil)
        }
        let work = Set(Permission.allCases), store = defaults()
        let list = DeviceListResponse(devices: [], agents: [agent("muse", work), agent("claude-code", work), agent("looks", may("read.todos", "read.notes")),
                                                            agent("paused", work, paused: true), agent("expired", work, keys: 0)], pending: [], you: UUID())
        AgentRoster(store: store).learn(list)
        #expect(AgentRoster(store: store).names(in: library.snapshot) == ["claude-code", "muse"])
        // A device that may not ask goes by whom to-dos were given to.
        _ = add("x", ["assignee": "scout"])
        #expect(AgentRoster(store: defaults()).names(in: library.snapshot) == ["scout"])
    }

    /// What I'm told of, and once, is `AgentNewsTests`' in BureauKit.
    @Test func aNotificationAnswersOnlyItsOwnQuestion() throws {
        let notices = AgentNotices(app: AppModel(library: library), store: defaults())
        let id = add("Compare venues", ["assignee": "claude-code", "question": "May or June?", "needsYou": true])
        let request = AgentNotices.request(for: try #require(AgentNews(try todo(id))))
        #expect(request.identifier != id.uuidString, "it would replace the to-do's reminder")
        #expect((request.content.title, request.content.subtitle, request.content.body) == ("Claude Code asks", "Compare venues", "May or June?"))
        let key = request.content.userInfo[AgentNoticeContent.key] as? String
        library.set(RecordRef(.todo, id), ["question": "Shall I delete the rest?"])
        #expect(!notices.reply("Yes", to: id, key: key))
        #expect(try todo(id).work == .asking("Shall I delete the rest?") && AgentReplies[id] == "Yes")
        #expect(notices.reply("No", to: id, key: AgentNews(try todo(id))?.key))
        #expect(try todo(id).work == .answered("No") && AgentReplies[id] == "")
    }

    @Test func theProfileSaysWhichPushServiceItIs() {
        func profile(_ name: String) -> Data { Data([0x30, 0x82]) + Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Entitlements</key><dict><key>aps-environment</key><string>\(name)</string></dict></dict></plist>".utf8) + Data([0, 1]) }
        #expect(PushRegistration.environment(profile: profile("development")) == .sandbox)
        #expect(PushRegistration.environment(profile: profile("production")) == .production)
        #expect(PushRegistration.environment(profile: Data()) == .production)
    }

    @Test func aKeyStaysOnThisDeviceAndNotForLong() throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        AgentKeyClipboard.copy("bureau-key", to: board)
        #expect(board.string == "bureau-key")
    }

    @Test func aSkillReadsAsTextNotMarkdown() {
        let text = "---\nname: x\n---\n\n# Plan\n\nStart with\ncatch_up.\n\n1. Look\n   closely\n- Ask\n\n```\na\n  b\n```\n"
        #expect(SkillText.blocks(text) == [.heading("Plan", level: 1), .paragraph("Start with catch_up."), .item("Look closely", marker: "1.", depth: 0),
                                           .item("Ask", marker: "•", depth: 0), .code("a\n  b")])
    }

    // MARK: What it may do

    private func info(_ p: Set<Permission>, _ scope: Scope = .all) -> AgentInfo {
        AgentInfo(name: "claude-code", scope: scope, permissions: Array(p), paused: false, createdAt: .now, lastUsed: nil, keys: 1, expiresAt: nil)
    }

    @Test func quickChangesGoTogether() async throws {
        let area = try #require(library.addArea("Work"))
        var sent: [AgentAccess] = []
        let editor = AgentAccessEditor()
        editor.send = { sent.append($0) }
        editor.follow(info(may("read.todos")))
        editor.edit { $0.setJournal(true) }
        editor.edit { $0.set(.update(.notes, .yours), true) }
        editor.choose(Scope(areas: [area]))
        await editor.settle()
        let chosen: Set = may("read.todos", "read.notes.yours", "update.notes.yours")
        #expect(sent == [AgentAccess(chosen.union(journal), Scope(areas: [area], journal: true))])
    }

    @Test func whatANewOneMayDoIsKeptUntilItsKey() throws {
        let store = defaults(), drafts = AgentDrafts(defaults: store)
        drafts.use(server: "https://a")
        let editor = AgentAccessEditor()
        editor.kept = { drafts.keep("muse", .init(place: .cloud, access: $0)) }
        #expect(editor.access == .standard && editor.access.usesJournal)
        editor.edit { $0.set(.update(.todos, .yours), true) }
        let later = AgentAccessEditor(), kept = AgentDrafts(defaults: store)
        later.resume(try #require(kept["muse"]).access)
        #expect(later.access.may(.update(.todos, .yours)))
        // Emptying the lists and leaving isn't choosing all of them.
        later.choose(Scope(unfiled: true))
        later.choose(Scope())
        later.leaveLists()
        #expect(later.scope == Scope(journal: true, unfiled: true))
    }

    @Test func choosingListsDoesntShutItOut() async throws {
        var sent: [Scope] = []
        let editor = AgentAccessEditor()
        editor.send = { sent.append($0.scope) }
        editor.follow(info(AgentAccess.standard.permissions))
        editor.choose(Scope())
        await editor.settle()
        #expect(sent.isEmpty && editor.isMissingLists)
        // The list is read again every few seconds.
        editor.follow(info(AgentAccess.standard.permissions))
        #expect(editor.isMissingLists)
        editor.leaveLists()
        #expect(editor.scope == .all && editor.access.usesJournal)
        // What else was chosen just before isn't dropped with them.
        editor.edit { $0.setJournal(false) }
        editor.choose(Scope())
        editor.leaveLists()
        await editor.settle()
        #expect(sent == [.all] && !editor.access.usesJournal)
    }

    @Test func aRefusedChangeGoesBack() async {
        struct Refused: Error {}
        let editor = AgentAccessEditor()
        editor.send = { _ in throw Refused() }
        editor.follow(info(AgentAccess.standard.permissions))
        editor.edit { $0.set(.create(.todos), false) }
        await editor.settle()
        #expect(editor.access == .standard, "it can still do all it could")
        #expect(editor.error != nil)
    }

    /// As when a page is left and opened again on a slow server.
    @Test func whatIChoseShowsAtOnceAndArrivesInOrder() async throws {
        struct Refused: Error {}
        let muse = info(may("read.todos")), name = muse.name, admin = DeviceAdmin(list: DeviceListResponse(devices: [], agents: [muse], pending: [], you: UUID()))
        func has() -> AgentAccess? { admin.list?.agents.first { $0.name == name }.map { AgentAccess($0.permissions, $0.scope) } }
        let some: Set = may("read.todos", "read.notes"), more: Set = may("read.todos", "read.notes", "update.notes.yours", "update.notes.others")
        let one = AgentAccess(some, .all), two = AgentAccess(more, .all)
        var arrived: [AgentAccess] = []
        let first = Task { try await admin.setAccess(one, of: muse) { p, s in try await Task.sleep(for: .milliseconds(80)); arrived.append(AgentAccess(p, s)) } }
        while has() != one { await Task.yield() }
        let second = Task { try await admin.setAccess(two, of: muse) { p, s in arrived.append(AgentAccess(p, s)) } }
        while has() != two { await Task.yield() }
        try await first.value
        try await second.value
        #expect(arrived == [one, two] && has() == two)
        // Refused: as the server has it, and why.
        await #expect(throws: Refused.self) { try await admin.setAccess(one, of: muse) { _, _ in throw Refused() } }
        #expect(has() == two && admin.refused[name] != nil)
    }

    @Test func aChangeFromElsewhereWhileSendingIsntMissed() async {
        let editor = AgentAccessEditor(), theirs = info(may("read.todos", "update.todos.own", "complete.todos.own", "read.notes", "update.notes.yours", "update.notes.others"))
        editor.send = { _ in editor.follow(theirs) }
        editor.follow(info(may("read.todos")))
        editor.edit { $0.set(.complete(.yours), true) }
        #expect(await editor.settle())
        #expect(editor.access == AgentAccess(theirs.permissions, theirs.scope))
    }
}

/// Everything it may do with the journal.
private let journal: Set = may("create.journal", "read.journal", "update.journal", "delete.journal")
private extension AgentAccess {
    mutating func setJournal(_ on: Bool) { for permission in journal { set(permission, on) } }
}
