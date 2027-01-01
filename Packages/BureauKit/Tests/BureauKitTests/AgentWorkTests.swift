import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// Giving to-dos to agents and getting them back, against a server engine.
@MainActor
@Suite struct AgentWorkTests {
    let server: ServerStore, library: Library
    let device = Principal.device(name: "mac", scope: .all)
    let agent = Actor.agent(agent: "claude-code", session: "s1")

    init() throws {
        server = try ServerStore()
        library = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac"))
    }

    func sync() throws {
        let request = try library.store.nextPush()
        try library.store.acknowledge(try server.push(request, as: device).results)
        try library.store.apply(try server.pull(try library.store.nextPull(), as: device))
        library.reload()
    }

    @discardableResult
    func act(_ kind: Op.Kind, on ref: RecordRef, _ permissions: Set<Permission> = Set(Permission.allCases), at later: UInt64 = 1) throws -> OpResult {
        let policy = AgentPolicy(name: "claude-code", permissions: permissions, scope: .all, limits: AgentAccess.limits)
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        let op = Op(actor: agent, record: ref, kind: kind, clock: HLC(millis: now + later, counter: 0, node: "agent"))
        return try server.push([op], as: .agent(policy, session: "s1"))[op.id]!
    }

    @Test func aToDoGoesToAnAgentAndComesBack() throws {
        let id = try #require(library.addTodo("Plan the offsite", at: .inbox))
        library.give(id, to: "claude-code")
        #expect(library.snapshot.todo(id)?.work == .given)
        try sync()
        let ref = RecordRef(.todo, id)
        try act(.set(["progress": "Looking for venues"]), on: ref)
        try sync()
        #expect(library.snapshot.todo(id)?.work == .working("Looking for venues"))

        try act(.set(["question": "May or June?", "reply": .null, "needsYou": true]), on: ref)
        try sync()
        #expect(library.snapshot.todo(id)?.work == .asking("May or June?"))
        #expect(library.snapshot.todo(id)?.needsYou == true)
        library.answer(id, " June ")
        #expect(library.snapshot.todo(id)?.work == .answered("June"))
        #expect(library.snapshot.todo(id)?.needsYou == false)
        try sync()
        try act(.set(["progress": "Asking for June prices"]), on: ref, at: 2)
        try sync()
        #expect(library.snapshot.todo(id)?.work == .working("Asking for June prices"))
        #expect(library.snapshot.todo(id)?.reply == "June", "kept for its next conversation")

        let note = RecordRef(.note, .v7())
        try act(.create(["kind": "note", "title": "Venues", "body": "Three."]), on: note)
        try act(.set(["state": "completed", "result": .ref(note.id)]), on: ref)
        try sync()
        #expect(library.snapshot.todo(id)?.work == .done(result: note.id))
        #expect(library.agentWork(of: "claude-code").first?.made == [note])
        #expect(library.agentWork(of: "claude-code").first?.changed == [ref])

        library.sendBack(id, "Only ones with parking")
        #expect(library.snapshot.todo(id)?.isOpen == true)
        #expect(library.snapshot.todo(id)?.work == .answered("Only ones with parking"))
        library.give(id, to: nil)
        #expect(library.snapshot.todo(id)?.work == nil)
        try sync()
        #expect(try library.store.rejected().isEmpty)
    }

    @Test func takenBackItNoLongerNeedsMe() throws {
        let id = try #require(library.addTodo("Find a dentist", at: .inbox))
        library.give(id, to: "claude-code")
        library.set(RecordRef(.todo, id), ["needsYou": true])
        #expect(library.snapshot.todo(id)?.needsMe == true)
        library.give(id, to: nil)
        #expect(library.snapshot.todo(id)?.needsMe == false, "or it would stay in Today")
    }

    @Test func whatAnAgentAddsIsInMyListsLikeMine() throws {
        library.addTodo("Mine", at: .inbox)
        try sync()
        let project = RecordRef(.project, .v7()), heading = RecordRef(.heading, .v7())
        #expect(try act(.create(["title": "From an agent", "state": "open"]), on: RecordRef(.todo, .v7())).seq != nil)
        #expect(try act(.create(["title": "Move house"]), on: project).seq != nil)
        #expect(try act(.create(["title": "Packing", "project": .ref(project.id)]), on: heading).seq != nil)
        let titles = ["Boxes", "Tape", "Van"]
        for t in titles { try act(.create(["title": .string(t), "state": "open", "project": .ref(project.id), "heading": .ref(heading.id)]), on: RecordRef(.todo, .v7())) }
        try sync()
        let inbox = library.list(.inbox)
        #expect(Set(inbox.allTodos.map(\.title)) == ["Mine", "From an agent"])
        #expect(inbox.suggested.isEmpty)
        #expect(inbox.allTodos.map(\.title) == ["Mine", "From an agent"], "last, as a new one of mine is")
        library.addTodo("Mine again", at: .inbox)
        #expect(library.list(.inbox).allTodos.map(\.title) == ["Mine", "From an agent", "Mine again"])
        #expect(inbox.allTodos.first { $0.title == "From an agent" }?.agentName == "claude-code")
        #expect(library.list(.project(project.id)).allTodos.map(\.title) == titles, "in the order it made them")
        #expect(try server.usage(of: "claude-code").suggestions == 6)
    }

    @Test func rulesReachEveryAgent() throws {
        #expect(try server.agentRules() == nil)
        library.setAgentRules("Use British spelling.")
        try sync()
        #expect(try server.agentRules() == "Use British spelling.")
        #expect(library.agentRules == "Use British spelling.")
    }

    @Test func whatNeedsAnotherPermissionBringsItAndGoesWithIt() {
        var a = AgentAccess.standard
        #expect(a.permissions.isSuperset(of: may("read.todos", "read.notes", "read.journal", "create.todos", "create.notes", "create.journal", "ask")))
        #expect(!AgentPolicy(name: "a", permissions: a.permissions, scope: .all).changesOthers, "what's mine is only read, until I say")
        a.set(.read(.todos, .yours), false)
        #expect(a.may(.update(.todos, .own)) && a.may(.read(.todos, .others)))
        a.set(.delete(.todos, .yours), true)
        #expect(a.may(.read(.todos, .yours)) && !a.may(.update(.todos, .yours)) && !a.may(.complete(.yours)))
        a.set(.read(.todos, .yours), false)
        #expect(!a.may(.delete(.todos, .yours)))
        a.set(.read(.todos, .own), false)
        #expect(a.permissions.isDisjoint(with: may("update.todos.own", "complete.todos.own", "delete.todos.own")) && a.may(.create(.todos)))
    }

    /// One that only deleted is listed too, or there'd be no undoing it.
    @Test func whatItDeletedIsListedUntilItsPutBack() throws {
        let id = try #require(library.addTodo("Wash the car", at: .inbox))
        try sync()
        let draft = RecordRef(.note, .v7())
        try act(.create(["kind": "note", "title": "Draft", "body": "x"]), on: draft)
        try act(.delete, on: draft, at: 2)
        try act(.delete, on: RecordRef(.todo, id))
        try sync()
        let work = try #require(library.agentWork(of: "claude-code").first)
        #expect(work.deleted == [.init(ref: RecordRef(.todo, id), title: "Wash the car")] && work.made.isEmpty && work.changed.isEmpty)
        library.undoSession(work.id)
        try sync()
        #expect(library.snapshot.todo(id)?.isOpen == true && library.agentWork(of: "claude-code").first?.isEmpty == true)
    }

    /// From an app that doesn't know of Focus, or an agent that may not change it.
    @Test func whatLeavesTodayLeavesFocus() throws {
        let id = try #require(library.addTodo("Pay", at: .inbox)), ref = RecordRef(.todo, id)
        library.setFocus([id], true)
        try sync()
        try library.store.perform(.set(["when": .string(library.today.description), "evening": false]), on: ref)
        try sync()
        #expect(library.snapshot.todo(id)?.focus == true)
        try library.store.perform(.set(["when": .string(library.today.adding(days: 2, calendar: library.calendar).description)]), on: ref)
        try sync()
        #expect(library.snapshot.todo(id)?.focus == false)
    }

    @Test func theJournalNeverComesOnByItself() {
        let work = UUID()
        var a = AgentAccess.standard
        a.choose(Scope(areas: [work]))
        #expect(a.may(.create(.journal)) && a.scope == Scope(areas: [work], journal: true))
        for one in [Permission.create(.journal)] + Permission.Owner.allCases.map({ .read(.journal, $0) }) { a.set(one, false) }
        #expect(!a.scope.journal && !a.may(.create(.journal)) && !a.may(.update(.journal, .own)))
        a.choose(.all)
        #expect(!a.may(.read(.journal, .yours)))
        // Allowed on the server, and out of its reach.
        for change in [{ $0.choose(.all) }, { $0.set(.update(.todos, .yours), true) }] as [(inout AgentAccess) -> Void] {
            var b = AgentAccess(AgentAccess.standard.permissions, Scope(areas: [work]))
            #expect(!b.may(.read(.journal, .yours)))
            change(&b)
            #expect(!b.may(.read(.journal, .yours)))
        }
    }

    @Test func agentsAreNamedAsIType() {
        #expect(AgentName.make("  My Códex 2! ") == "my-codex-2" && AgentName.make("—").isEmpty)
        #expect(["claude-code", "my-codex", "Nightly"].map(AgentName.title) == ["Claude Code", "My Codex", "Nightly"])
    }
}
