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

    @Test func whatAnAgentFinishesGoesToItsOwnPartOfTheLogbook() throws {
        let session = ListSession(library: library)
        let day = TodoPlacement.today(evening: false)
        let mine = try #require(library.addTodo("Mine", at: day)), theirs = try #require(library.addTodo("Theirs", at: day))
        library.give(theirs, to: "claude-code")
        try sync()
        try act(.set(["state": "completed"]), on: RecordRef(.todo, theirs))
        try sync()
        library.complete(mine)
        for mode in ListSession.LogMode.allCases {
            session.logMode = mode
            #expect(session.content.allTodos.map(\.title) == ["Mine"], "mine stays a while, theirs doesn't")
        }
        let log = library.addingDatedProjects(to: library.list(.logbook), of: .logbook).content
        #expect(log.sections.map(\.kind) == [.finishedByAgents, .day(library.today)])
        #expect(log.sections[0].todos.map(\.id) == [theirs] && log.sections[1].todos.map(\.id) == [mine])

        // Opened again it's mine to finish, and back in Today.
        library.reopen(theirs)
        #expect(session.content.allTodos.contains { $0.id == theirs && $0.isOpen })
        library.complete(theirs)
        #expect(library.list(.logbook).sections.map(\.kind) == [.day(library.today)])
    }

    @Test func aFinishedProjectStaysBelowWhatAgentsFinished() throws {
        let id = try #require(library.addTodo("Theirs", at: .inbox)), project = try #require(library.addProject("Move house", area: nil))
        try sync()
        try act(.set(["state": "completed"]), on: RecordRef(.todo, id))
        try sync()
        library.completeProject(project)
        let log = library.addingDatedProjects(to: library.list(.logbook), of: .logbook)
        #expect(log.content.sections.map(\.kind) == [.finishedByAgents, .day(library.today)])
        #expect(log.projects[.day(library.today)]?.map(\.id) == [project])
    }

    @Test func aShortLogbookHasTheNewestOfBoth() throws {
        let ids = try (1...4).map { try #require(library.addTodo("\($0)", at: .inbox)) }
        for (i, id) in ids.enumerated() {
            library.set(RecordRef(.todo, id), ["state": "completed", "completedAt": .string("2026-12-0\(i + 1)T10:00:00Z"),
                                               "completedBy": .string(i == 0 || i == 3 ? agent.description : "user/mac")])
        }
        let short = library.list(.logbook).finishedLast(2)
        #expect(short.allTodos.map(\.title) == ["4", "3"])
        #expect(library.list(.logbook).finishedLast(9).count == 4)
    }

    @Test func theLogbookShowsTheLastFewThatAgentsFinished() throws {
        let ids = try (1...8).map { try #require(library.addTodo("\($0)", at: .inbox)) }
        for (i, id) in ids.enumerated() {
            library.set(RecordRef(.todo, id), ["state": "completed", "completedAt": .string("2026-12-0\(i + 1)T10:00:00Z"),
                                               "completedBy": .string(i == 0 ? "user/mac" : agent.description)])
        }
        let session = ListSession(library: library, list: .logbook)
        func shown(_ open: UUID? = nil) -> ListContent { session.folded(session.content, keeping: open) }
        #expect(shown().allTodos.map(\.title) == ["8", "7", "6", "5", "4", "1"] && shown().rest?.title == "2 more")
        #expect(shown(ids[1]).sections[0].todos.map(\.title) == ["8", "7", "6", "5", "4", "2"] && shown(ids[1]).rest?.title == "1 more")
        session.showsRest = true
        #expect(shown().count == 8 && shown().rest?.title == "Show fewer" && shown(ids[1]).rest == shown().rest)
        session.list = .today
        session.list = .logbook
        session.reveal([ids[2]])
        #expect(shown().count == 8, "it's in sight")
    }

    @Test func whatIsFinishedIsTheWorkOfWhoeverFinishedIt() throws {
        let id = try #require(library.addTodo("Mine, and given to nobody", at: .inbox)), ref = RecordRef(.todo, id)
        library.give(id, to: "codex")
        library.set(ref, ["state": "completed", "completedAt": "2026-12-01T10:00:00Z", "completedBy": .string(agent.description)])
        #expect(library.snapshot.todo(id)?.worker == agent.agentName)
        library.sendBack(id, "Again")
        #expect(library.snapshot.todo(id)?.assignee == agent.agentName)
        // Canceling what an agent finished is my doing.
        library.set(ref, ["state": "completed", "completedAt": "2026-12-01T10:00:00Z", "completedBy": .string(agent.description)])
        ListSession(library: library).complete([id], canceled: true)
        #expect(library.snapshot.todo(id)?.state == .canceled && library.snapshot.todo(id)?.completedBy?.isAgent == false)
        #expect(library.list(.logbook).sections.map(\.kind) != [.finishedByAgents])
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
