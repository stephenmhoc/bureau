import BureauCore
import Foundation
import GRDB
import Testing
@testable import BureauEngine

/// What agents and devices without the whole library can't reach or undo by accident.
@Suite struct AgentBounds {
    let server = try! ServerStore()
    let mac = try! Device("mac")
    let ticks = Wall()
    let work = RecordRef(.area, .v7()), home = RecordRef(.area, .v7())

    init() {
        mac.wall.ms = UInt64(Date().timeIntervalSince1970 * 1000)
        ticks.ms = 0
        for (ref, title) in [(work, "Work"), (home, "Home")] { try! mac.store.perform(.create(["title": .string(title)]), on: ref) }
        try! sync(mac)
    }

    func sync(_ d: Device) throws { try d.push(to: server); try d.pull(from: server) }

    /// Everything but changing, completing and deleting what's mine and other agents'.
    static let itsOwn = Set(Permission.allCases.filter { AgentPolicy(name: "", permissions: [$0], scope: .all).changesOthers == false })

    @discardableResult
    func act(_ kind: Op.Kind, on ref: RecordRef, scope: Scope = .all, permissions: Set<Permission> = AgentBounds.itsOwn.union(Permission.all(.update, .notes)), session: String = "s1",
             at now: Date = Date()) throws -> OpResult {
        ticks.ms += 1
        let op = Op(actor: .agent(agent: "scout", session: session), record: ref, kind: kind,
                    clock: HLC(millis: UInt64(now.timeIntervalSince1970 * 1000), counter: UInt32(ticks.ms), node: "agent"))
        return try #require(try server.push([op], as: .agent(AgentPolicy(name: "scout", permissions: permissions, scope: scope), session: session), now: now)[op.id])
    }

    func note(in area: RecordRef? = nil, _ body: String, kind: String = "note") throws -> RecordRef {
        let ref = RecordRef(.note, .v7())
        var f: Fields = ["kind": .string(kind), "title": "Plan", "body": .string(body)]
        if let area { f["area"] = .ref(area.id) }
        try mac.store.perform(.create(f), on: ref)
        try sync(mac)
        return ref
    }

    func image(of owner: RecordRef) throws -> RecordRef {
        let ref = RecordRef(.attachment, .v7())
        try mac.store.perform(.create(["owner": .string(owner.description), "blob": testBlob, "key": testKey, "size": 3, "mime": "image/png"]), on: ref)
        try sync(mac)
        return ref
    }

    func link(_ image: RecordRef) -> String { "![](\(AttachmentLink.url(image.id)))\n" }
    func text(_ ref: RecordRef) throws -> String { try server.record(ref)?.fields["body"]?.string ?? "" }
    func purge(_ ref: RecordRef) throws {
        try mac.store.perform(.delete, on: ref)
        try mac.store.perform(.purge, on: ref)
        try sync(mac)
    }

    // MARK: Tidying, and what's given in one go

    private func todo(_ f: Fields) throws -> RecordRef {
        let ref = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Mine", "state": "open"].merging(f) { $1 }), on: ref)
        try sync(mac)
        return ref
    }

    private func refused(_ r: OpResult) -> Bool { if case .rejected = r { true } else { false } }

    @Test func changingWhatsNotItsOwnIsCounted() throws {
        let all = Set(Permission.allCases), open = try todo([:]), done = try todo(["state": "completed"]), reminded = try todo(["when": "2026-12-24", "reminder": "2026-12-24T09:00:00Z"])
        #expect(!refused(try act(.set(["tags": .array([])]), on: open, permissions: all)))
        #expect(try server.usage(of: "scout").changes == 1)
        #expect(!refused(try act(.set(["when": "2027-06-01"]), on: done, permissions: all)))
        #expect(refused(try act(.set(["when": "2027-06-01"]), on: reminded, permissions: all)))
        #expect(!refused(try act(.set(["deadline": "2027-06-01"]), on: reminded, permissions: all)))
        for i in 0..<(AgentLimits.standard.changes - 3) { #expect(!refused(try act(.set(["deadline": .string(i % 2 == 0 ? "2027-06-02" : "2027-06-03")]), on: open, permissions: all))) }
        #expect(refused(try act(.set(["deadline": "2027-07-01"]), on: open, permissions: all)))
        #expect(try server.usage(of: "scout").blockedChanges == 1)
    }

    /// Any of mine, done ones too, but it's still me who completes, files and deletes them. It's counted, and undone with its session.
    @Test func editingMyToDosIsCountedAndCanBeUndone() throws {
        let edits: Set<Permission> = may("read.todos", "update.todos.yours", "update.todos.others"), mine = try todo(["notes": "Aisle 4"]), done = try todo(["state": "completed"])
        #expect(refused(try act(.set(["title": "x"]), on: mine)))
        #expect(!refused(try act(.set(["title": "Theirs", "notes": .null, "when": "2027-01-04"]), on: mine, permissions: edits)))
        #expect(!refused(try act(.set(["title": "Theirs"]), on: done, permissions: edits)))
        #expect(try server.usage(of: "scout").changes == 2)
        for f: Fields in [["state": "completed"], ["assignee": "scout"], ["sortKey": "V"], ["title": "x", "progress": "x"]] {
            #expect(refused(try act(.set(f), on: mine, permissions: edits)))
        }
        #expect(refused(try act(.delete, on: mine, permissions: edits)))
        let reminded = try todo(["when": "2027-01-05", "reminder": "2027-01-05T09:00:00Z"]), given = try todo(["assignee": "scout"])
        #expect(!refused(try act(.set(["title": "x", "when": "2027-01-05"]), on: reminded, permissions: edits)), "the day it has")
        #expect(refused(try act(.set(["when": "2027-01-06"]), on: reminded, permissions: edits)))
        #expect(!refused(try act(.set(["title": "x"]), on: given, permissions: may("read.todos", "update.todos.own"))))
        #expect(refused(try act(.set(["state": "completed"]), on: given, permissions: edits)))
        #expect(refused(try act(.set(["repeat": .object(["mode": "schedule", "interval": 1, "unit": "week"])]), on: done, permissions: edits)), "no next one would come")
        try mac.store.perform(.set(["state": "canceled"]), on: done)
        try sync(mac)
        #expect(refused(try act(.set(["title": "x"]), on: done, permissions: edits)), "I've dropped it")
        let session = try #require(try mac.store.records(.session).first { $0.fields["session"] == "s1" })
        try mac.store.perform(.undoSession("s1"), on: session.ref)
        try sync(mac)
        let back = try #require(try server.record(mine)?.fields)
        #expect(back["title"] == "Mine" && back["notes"] == "Aisle 4" && (back["when"] ?? .null).isNull)
    }

    /// Completed and deleted, counted, and all back when I undo the session. Deleting for good and the journal stay mine.
    @Test func completingAndDeletingMineIsCountedAndCanBeUndone() throws {
        let p: Set<Permission> = may("read.todos", "read.notes", "read.journal", "complete.todos.yours", "complete.todos.others", "delete.todos.yours", "delete.todos.others", "delete.notes.yours", "delete.notes.others"), all: Set<Permission> = Set(Permission.allCases)
        let done = try todo([:]), gone = try todo([:]), again = try todo([:]), other = try todo(["assignee": "duet"]), page = try note("Keep me"), entry = try note("Dear diary", kind: "journal")
        for (kind, ref) in [(Op.Kind.set(["state": "completed"]), done), (.delete, gone), (.delete, page)] {
            let reads: Set<Permission> = may("read.todos", "read.notes", "read.journal")
            for without in [Self.itsOwn, all.subtracting(p).union(reads)] {
                #expect(refused(try act(kind, on: ref, permissions: without)), "editing isn't deleting")
            }
            #expect(!refused(try act(kind, on: ref, permissions: p)))
        }
        #expect(!refused(try act(.set(["state": "completed"]), on: other, permissions: p)))
        #expect(!refused(try act(.delete, on: again, permissions: p)))
        #expect(try server.usage(of: "scout").changes == 5)
        #expect(try server.record(done)?.fields["completedBy"] == "agent/scout/s1")
        for (kind, ref) in [(Op.Kind.delete, entry), (.purge, gone), (.purge, page), (.restore, gone), (.set(["state": "canceled"]), other), (.set(["state": "open"]), done)] {
            #expect(refused(try act(kind, on: ref, permissions: all)), "\(kind)")
        }
        try sync(mac)
        // One I put back, and then deleted myself.
        try mac.store.perform(.restore, on: again)
        try sync(mac)
        try mac.store.perform(.delete, on: again)
        try sync(mac)
        let session = try #require(try mac.store.records(.session).first { $0.fields["session"] == "s1" })
        try mac.store.perform(.undoSession("s1"), on: session.ref)
        try sync(mac)
        #expect(try server.record(again)?.deleted == true)
        #expect(try server.record(done)?.fields["state"] == "open" && server.record(gone)?.deleted == false && server.record(page)?.deleted == false)
        #expect(try text(page) == "Keep me")
    }

    @Test func aHeadingIsCountedAndHasToBeInTheToDosProject() throws {
        let (a, b) = (RecordRef(.project, .v7()), RecordRef(.project, .v7())), all = Set(Permission.allCases)
        for p in [a, b] { try mac.store.perform(.create(["title": "P"]), on: p) }
        try sync(mac)
        let heading = RecordRef(.heading, .v7()), before = try server.usage(of: "scout").suggestions
        #expect(!refused(try act(.create(["title": "Later", "project": .ref(b.id)]), on: heading, permissions: all)))
        #expect(try server.usage(of: "scout").suggestions == before + 1)
        let t = try todo(["project": .ref(a.id)])
        #expect(refused(try act(.set(["heading": .ref(heading.id)]), on: t, permissions: all)))
        #expect(!refused(try act(.set(["project": .ref(b.id), "heading": .ref(heading.id)]), on: t, permissions: all)))
    }

    @Test func whenAndByWhomATodoWasFinishedIsTheServersToSay() throws {
        let t = try todo(["assignee": "scout"])
        #expect(!refused(try act(.set(["state": "completed"]), on: t)))
        let done = try #require(try server.record(t)?.fields)
        #expect(done["completedBy"] == "agent/scout/s1" && done["completedAt"]?.string?.hasPrefix("20") == true)
        try sync(mac)
        let session = try #require(try mac.store.records(.session).first { $0.fields["session"] == "s1" })
        try mac.store.perform(.undoSession("s1"), on: session.ref)
        try sync(mac)
        let back = try #require(try server.record(t)?.fields)
        #expect(back["state"] == "open" && (back["completedAt"] ?? .null).isNull && (back["completedBy"] ?? .null).isNull)
    }

    @Test func whatsDroppedRepeatsOrIsAnothersIsLeftAlone() throws {
        for f: Fields in [["state": "canceled", "assignee": "scout"], ["assignee": "scout", "repeat": .object(["every": 1])]] {
            let t = RecordRef(.todo, .v7())
            do { try mac.store.perform(.create(["title": "Mine", "state": "open"].merging(f) { $1 }), on: t) } catch { Issue.record(error); continue }
            try sync(mac)
            #expect(refused(try act(.set(["state": "completed"]), on: t)))
        }
        let its = RecordRef(.todo, .v7())
        try act(.create(["title": "Its own", "state": "open"]), on: its)
        try sync(mac)
        try mac.store.perform(.set(["assignee": "duet"]), on: its)
        try sync(mac)
        #expect(refused(try act(.set(["progress": "On it"]), on: its)))
    }

    /// What I've changed in a project keeps its project when the session that made both is undone.
    @Test func undoingASessionKeepsWhatIveChangedWhereItIs() throws {
        let project = RecordRef(.project, .v7()), t = RecordRef(.todo, .v7()), other = RecordRef(.todo, .v7())
        try act(.create(["title": "Move house"]), on: project)
        try act(.create(["title": "Pack", "state": "open", "project": .ref(project.id)]), on: t)
        try act(.create(["title": "Paint", "state": "open", "project": .ref(project.id)]), on: other)
        try sync(mac)
        try mac.store.perform(.set(["title": "Pack the books"]), on: t)
        try sync(mac)
        let session = try #require(try mac.store.records(.session).first { $0.fields["session"] == "s1" })
        try mac.store.perform(.undoSession("s1"), on: session.ref)
        try sync(mac)
        #expect(try server.record(t)?.deleted == false && server.record(project)?.deleted == false)
        #expect(try server.record(other)?.deleted == true)
    }

    @Test func whatIsHandedOverIsANoteTheAgentMayRead() throws {
        let t = try todo(["assignee": "scout", "area": .ref(work.id)]), secret = try note(in: home, "secret"), plan = try note(in: work, "plan"), scope = Scope(areas: [work.id])
        #expect(refused(try act(.set(["result": .ref(UUID.v7())]), on: t, scope: scope)))
        #expect(refused(try act(.set(["result": .ref(secret.id)]), on: t, scope: scope)))
        #expect(!refused(try act(.set(["result": .ref(plan.id)]), on: t, scope: scope)))
    }

    @Test func anotherAgentsToDoWithTheSameTitleIsOnlyTheSameIfItSaysNoMore() throws {
        func add(_ agent: String, _ f: Fields) throws -> OpResult {
            ticks.ms += 1
            let op = Op(actor: .agent(agent: agent, session: agent), record: RecordRef(.todo, .v7()), kind: .create(["title": "Call the bank", "state": "open"].merging(f) { $1 }),
                        clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: UInt32(ticks.ms), node: agent))
            return try #require(try server.push([op], as: .agent(AgentPolicy(name: agent, permissions: Set(Permission.allCases), scope: .all), session: agent))[op.id])
        }
        #expect(!refused(try add("duet", ["notes": "About the mortgage"])))
        #expect(refused(try add("muse", [:])))
        #expect(!refused(try add("muse", ["notes": "Cancel the stolen card", "deadline": "2026-12-26"])))
    }

    /// An agent that reads only its own gets a to-do of mine with what's attached to it, and loses both when I take it back.
    @Test func whatIsAttachedComesAndGoesWithTheToDo() throws {
        let t = try todo(["notes": "secret"]), image = try image(of: t), scout = Principal.agent(AgentPolicy(name: "scout", permissions: [.read(.todos, .own)], scope: .all), session: "s")
        try mac.store.perform(.set(["notes": "plan"]), on: t)
        try sync(mac)
        let before = try server.pull(PullRequest(since: 0, limit: 1000), as: scout)
        #expect(!before.records.contains { $0.ref == t || $0.ref == image })
        try mac.store.perform(.set(["assignee": "scout"]), on: t)
        try sync(mac)
        let given = try server.pull(PullRequest(since: before.cursor, limit: 1000), as: scout)
        #expect(Set(given.records.map(\.ref)).isSuperset(of: [t, image]))
        let history = try server.history(HistoryRequest(record: t), as: scout)
        #expect(history.entries.count == 1, "only from when it was given")
        try mac.store.perform(.set(["assignee": .null]), on: t)
        try sync(mac)
        let taken = try server.pull(PullRequest(since: given.cursor, limit: 1000), as: scout)
        #expect(Set(taken.hidden).isSuperset(of: [t, image]) && !taken.records.contains { $0.ref == image })
    }

    @Test func anotherAgentsChangeDoesntMakeAToDoMine() throws {
        let t = RecordRef(.todo, .v7())
        try act(.create(["title": "x", "state": "open"]), on: t)
        let op = Op(actor: .agent(agent: "muse", session: "m"), record: t, kind: .set(["tags": .array(["x"])]),
                    clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: 900, node: "muse"))
        #expect(!refused(try #require(try server.push([op], as: .agent(AgentPolicy(name: "muse", permissions: Set(Permission.allCases), scope: .all), session: "m"))[op.id])))
        #expect(!refused(try act(.set(["title": "y"]), on: t)))
        try sync(mac)
        try mac.store.perform(.set(["title": "z"]), on: t)
        try sync(mac)
        #expect(refused(try act(.set(["title": "w"]), on: t)))
    }

    /// As Nightly has it.
    @Test func notifyingMeIsEnoughToAddOneThatNeedsMe() throws {
        let permissions: Set<Permission> = Permission.all(.read, .todos).union([.ask])
        #expect(!refused(try act(.create(["title": "x", "state": "open", "needsYou": true]), on: RecordRef(.todo, .v7()), permissions: permissions)))
        #expect(refused(try act(.create(["title": "y", "state": "open"]), on: RecordRef(.todo, .v7()), permissions: permissions)))
    }

    // MARK: What an edit is based on

    @Test func anAgentsWordForWhatItReadIsNotTaken() throws {
        let note = try note("one\ntwo\n")
        try mac.store.editNote(note, body: "one\ntwo\nmine\n")
        try sync(mac)
        // It read the first version, but says it read this one, so that dropping my line looks meant.
        try act(.noteEdit(baseRevision: 0, body: "ONE\ntwo\n", baseBody: "one\ntwo\nmine\n"), on: note)
        #expect(try text(note) == "ONE\ntwo\nmine\n")
    }

    /// For an agent and a device alike: naming a version from before the note was theirs does exactly what naming one
    /// that never was does.
    @Test func aVersionFromBeforeItWasTheirsIsAsUnknownAsNone() throws {
        let scope = Scope(areas: [work.id])
        func outcome(_ principal: Principal, base: Int64) throws -> (OpResult, String) {
            let note = try note(in: home, "secret\nplan\n")
            try mac.store.editNote(note, body: "plan\n")
            try sync(mac)
            try mac.store.perform(.set(["area": .ref(work.id)]), on: note)
            try sync(mac)
            ticks.ms += 1
            let op = Op(actor: principal.actor, record: note, kind: .noteEdit(baseRevision: base, body: "secret\nplan\nmore\n"),
                        clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: UInt32(ticks.ms), node: "x"))
            return (try #require(try server.push([op], as: principal)[op.id]), try text(note))
        }
        for principal in [Principal.agent(AgentPolicy(name: "scout", permissions: Set(Permission.allCases), scope: scope), session: "s"), .device(name: "work", scope: scope)] {
            for base: Int64 in [0, 77] {
                let (result, body) = try outcome(principal, base: base)
                guard case .merged(_, conflicts: 1) = result else { Issue.record("\(result)"); continue }
                #expect(body == "plan\n")
            }
        }
    }

    // MARK: Attachments of notes deleted for good

    @Test func anImageGoesOnlyToANoteItsReadersCouldAlreadySeeItThrough() throws {
        let diary = try note(in: home, "x\n"), shot = try image(of: diary)
        let memo = try note(in: work, link(shot))
        try purge(diary)
        #expect(try server.record(shot)?.purged == true)
        #expect(try text(memo) == link(shot))

        let first = try note(in: work, "x\n"), plan = try image(of: first), second = try note(in: work, link(plan))
        try purge(first)
        #expect(try server.record(plan)?.fields["owner"] == .string(second.description))
        // Journals are apart, wherever else a scope reaches.
        let entry = try note("x\n", kind: "journal"), photo = try image(of: entry)
        _ = try note(link(photo))
        try purge(entry)
        #expect(try server.record(photo)?.purged == true)
    }

    /// Seeing to-dos is one permission and seeing notes another.
    @Test func whatATodoHeldGoesWithIt() throws {
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "x", "state": "open", "area": .ref(work.id)]), on: todo)
        let shot = try image(of: todo)
        _ = try note(in: work, link(shot))
        try purge(todo)
        #expect(try server.record(shot)?.purged == true)
    }

    @Test func anImageIsNeverGivenAwayBecauseAnAgentWroteItsLink() throws {
        let a = try note(in: work, "x\n"), shot = try image(of: a), b = try note(in: work, "y\n")
        try act(.noteEdit(baseRevision: 0, body: "y\n" + link(shot)), on: b)
        // Writing around it doesn't make the link mine.
        try sync(mac)
        try mac.store.editNote(b, body: "y\nmore\n" + link(shot))
        try purge(a)
        #expect(try server.record(shot)?.purged == true)
        // Keeping the agent's edit does.
        let c = try note(in: work, "x\n"), kept = try image(of: c), d = try note(in: work, "y\n")
        try act(.noteEdit(baseRevision: 0, body: "y\n" + link(kept)), on: d)
        try sync(mac)
        try mac.store.perform(.review(revision: 1, decision: .keep), on: d)
        try sync(mac)
        try purge(c)
        #expect(try server.record(kept)?.fields["owner"] == .string(d.description))
    }

    /// The tidy gives an image to nobody, so whoever's text shows it, it stays. An edit of an agent's that I undid shows nothing.
    @Test func anImageGoesOnceNothingShowsIt() throws {
        let a = try note(in: work, "x\n"), shown = try image(of: a), dropped = try image(of: a), b = try note(in: work, "y\n")
        try act(.noteEdit(baseRevision: 0, body: "y\n" + link(dropped)), on: b)
        try sync(mac)
        try mac.store.perform(.review(revision: 1, decision: .undo), on: b)
        try sync(mac)
        try act(.noteEdit(baseRevision: 2, body: "y\n" + link(shown)), on: b)
        let start = Date(), day = 86_400.0
        _ = try server.sweepBlobs(files: { [:] }, now: start) { _ in }
        _ = try server.sweepBlobs(files: { [:] }, now: start + 91 * day) { _ in }
        #expect(try server.record(dropped)?.purged == true)
        #expect(try server.record(shown)?.purged == false)
    }

    /// The files are listed before anything is locked, so one may be stored, or named, while the tidy is at work.
    @Test func whatArrivesDuringTheTidyStays() throws {
        let day = 86_400.0, start = Date(), id = testBlob.string!, late = String(repeating: "cd", count: 32), owner = try note("x\n")
        var disk = [id: 3], removed: [String] = []
        func sweep(_ at: Date, meanwhile: () throws -> Void = {}) throws -> Int {
            try server.sweepBlobs(files: { let list = disk; try meanwhile(); return list }, size: { disk[$0] }, now: at) { disk[$0] = nil; removed.append($0) }
        }
        _ = try sweep(start)
        // Its row is there and its file isn't on the list.
        _ = try sweep(start + day) { try server.blobStored(late, bytes: 9, now: start + day) { disk[late] = 9; return true } }
        #expect(try server.blobBytes() == 12)
        // Long unused, and named again just in time.
        _ = try sweep(start + 2 * day)
        #expect(try sweep(start + 33 * day) { _ = try image(of: owner) } == 1)
        #expect(removed == [late] && disk == [id: 3])
        // Gone from the disk behind the server's back: said so, so it can be sent again.
        disk = [:]
        _ = try sweep(start + 34 * day)
        #expect(try server.blobBytes() == 0)
    }

    // MARK: Sessions

    @Test func withoutASessionANewOneStartsAfterHalfAnHour() throws {
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 86_400).rounded())
        func suggest(_ title: String, _ minutes: Double) throws -> RecordRef {
            let ref = RecordRef(.todo, .v7())
            #expect(try act(.create(["title": .string(title), "state": "suggested"]), on: ref, session: "default", at: start + minutes * 60).seq != nil)
            return ref
        }
        let a = try suggest("a", 0), b = try suggest("b", 29), c = try suggest("c", 57), d = try suggest("d", 88)
        try sync(mac)
        func session(_ ref: RecordRef) throws -> String { try #require(try server.record(ref)?.createdBy.sessionID) }
        #expect(try session(a) == session(b) && session(b) == session(c) && session(c) != session(d))
        try mac.store.perform(.undoSession(try session(d)), on: .session(try session(d), of: "scout"))
        try sync(mac)
        #expect(try server.record(d)?.deleted == true && server.record(a)?.deleted == false)
        // One it names itself lasts as long as it likes.
        try act(.create(["title": "e", "state": "suggested"]), on: RecordRef(.todo, .v7()), session: "mine", at: start)
        let f = RecordRef(.todo, .v7())
        try act(.create(["title": "f", "state": "suggested"]), on: f, session: "mine", at: start + 3 * 3600)
        #expect(try session(f) == "mine")
    }

    @Test func aRetryAfterTheSessionTurnedGetsTheSameAnswer() throws {
        let policy = AgentPolicy(name: "scout", permissions: Set(Permission.allCases), scope: .all), now = Date()
        let op = Op(actor: .agent(agent: "scout", session: "default"), record: RecordRef(.todo, .v7()), kind: .create(["title": "a", "state": "suggested"]),
                    clock: HLC(millis: UInt64(now.timeIntervalSince1970 * 1000) - 7_200_000, counter: 0, node: "x"))
        let first = try server.push([op], as: .agent(policy, session: "default"), now: now - 7200)[op.id]
        #expect(first?.seq != nil)
        #expect(try server.push([op], as: .agent(policy, session: "default"), now: now)[op.id] == first)
        var other = policy
        other.name = "other"
        #expect(try server.push([op], as: .agent(other, session: "default"), now: now)[op.id]?.seq == nil)
    }

    @Test func whatFollowsAnUndoneSessionIsAnother() throws {
        let a = RecordRef(.todo, .v7()), b = RecordRef(.todo, .v7())
        try act(.create(["title": "a", "state": "suggested"]), on: a, session: "default", at: Date() - 60)
        try sync(mac)
        let session = try #require(try server.record(a)?.createdBy.sessionID)
        try mac.store.perform(.undoSession(session), on: .session(session, of: "scout"))
        try sync(mac)
        try act(.create(["title": "b", "state": "suggested"]), on: b, session: "default")
        #expect(try server.record(b)?.createdBy.sessionID != session)
    }

    // MARK: To-dos it made

    @Test func aSuggestionIsItsOwnOnlyUntilIAcceptIt() throws {
        func suggested() throws -> RecordRef {
            let ref = RecordRef(.todo, .v7())
            #expect(try act(.create(["title": .string("idea \(ref.id)"), "state": "suggested"]), on: ref).seq != nil)
            #expect(try act(.set(["title": "better idea"]), on: ref).seq != nil)
            try sync(mac)
            return ref
        }
        let todo = try suggested()
        try mac.store.perform(.set(["state": "open", "notes": "mine"]), on: todo)
        try sync(mac)
        for kind in [Op.Kind.set(["title": "x"]), .set(["notes": .null]), .set(["when": "someday"]), .delete] {
            #expect(try act(kind, on: todo).seq == nil, "\(kind)")
        }
        #expect(try act(.set(["needsYou": true]), on: todo, permissions: may("read.todos", "create.todos")).seq == nil)
        #expect(try act(.set(["needsYou": true]), on: todo, permissions: may("read.todos", "ask")).seq != nil)
        #expect(try act(.set(["state": "completed"]), on: todo, permissions: may("read.todos", "create.todos")).seq == nil)
        #expect(try act(.set(["state": "completed"]), on: todo, permissions: may("read.todos", "update.todos.own", "complete.todos.own")).seq != nil)
        // Assigned to it, it may work on it, but not throw it away.
        let given = try suggested()
        try mac.store.perform(.set(["state": "open", "assignee": "scout"]), on: given)
        try sync(mac)
        #expect(try act(.set(["notes": "done half"]), on: given).seq != nil)
        #expect(try act(.delete, on: given).seq == nil)
        // One still waiting may be withdrawn, and so may a flag I haven't touched.
        #expect(try act(.delete, on: suggested()).seq != nil)
        let flag = RecordRef(.todo, .v7())
        #expect(try act(.create(["title": "look", "state": "open", "needsYou": true]), on: flag).seq != nil)
        #expect(try act(.set(["title": "look here"]), on: flag).seq != nil)
        try sync(mac)
        try mac.store.perform(.set(["notes": "looked"]), on: flag)
        try sync(mac)
        #expect(try act(.delete, on: flag).seq == nil && act(.set(["title": "x"]), on: flag).seq == nil)
    }

    /// Once I've changed a note's title or text, it takes what changing mine does.
    @Test func aNoteItWroteIsMineOnceIWriteInIt() throws {
        let own: Set<Permission> = may("read.notes", "create.notes", "update.notes.own", "delete.notes.own", "read.journal", "create.journal", "update.journal.own", "delete.journal.own"), both: Set<Permission> = own.union([.update(.notes, .yours)])
        func written(_ kind: String = "note") throws -> RecordRef {
            let ref = RecordRef(.note, .v7())
            #expect(try act(.create(["kind": .string(kind), "title": .string("Report \(ref.id)"), "body": "one\ntwo\nthree\n"]), on: ref).seq != nil)
            try sync(mac)
            return ref
        }
        func edit(_ ref: RecordRef, _ permissions: Set<Permission>) throws -> OpResult {
            let now = try #require(try server.record(ref))
            return try act(.noteEdit(baseRevision: now.revision, body: text(ref) + "more\n"), on: ref, permissions: permissions)
        }
        let changes: [(RecordRef) throws -> Void] = [
            { try mac.store.perform(.set(["title": "My report"]), on: $0) },
            { try mac.store.editNote($0, body: "one\ntwo\nthree\nmine\n") },
            // Kept as a conflict copy, since it clashed with an edit I hadn't seen.
            { try act(.noteEdit(baseRevision: 0, body: "one\nTWO\nthree\n"), on: $0); try mac.store.editNote($0, body: "one\nzwei\nthree\n") },
        ]
        for (i, change) in changes.enumerated() {
            let note = try written()
            try change(note)
            try sync(mac)
            for kind in [Op.Kind.set(["title": "x"]), .set(["area": .ref(work.id)]), .set(["project": .null]), .delete] {
                guard case .rejected("forbidden", let reason) = try act(kind, on: note, permissions: own) else { Issue.record("\(i): \(kind)"); continue }
                #expect(reason.contains("the owner's"))
            }
            guard case .rejected("forbidden", let reason) = try edit(note, own) else { Issue.record("\(i): edited"); continue }
            #expect(reason.contains("the owner's"))
            #expect(try act(.delete, on: note, permissions: both).seq == nil, "changing isn't deleting")
            let waiting = try server.record(note)?.fields[Schema.unreviewed]?.int ?? 0
            #expect(try edit(note, both).seq != nil)
            #expect(try server.record(note)?.fields[Schema.unreviewed] == .int(waiting + 1))
        }
        // Filing it, keeping an edit or undoing one isn't writing in it.
        let filed = try written()
        #expect(try edit(filed, own).seq != nil && edit(filed, own).seq != nil)
        try sync(mac)
        try mac.store.perform(.set(["area": .ref(work.id)]), on: filed)
        try mac.store.perform(.review(revision: 1, decision: .keep), on: filed)
        try mac.store.perform(.review(revision: 2, decision: .undo), on: filed)
        try sync(mac)
        #expect(try text(filed) == "one\ntwo\nthree\nmore\n")
        #expect(try act(.set(["title": "x"]), on: filed, permissions: own).seq != nil && edit(filed, own).seq != nil && act(.delete, on: filed, permissions: own).seq != nil)
        // Nor is undoing one of its sessions, title and all.
        let undone = try written()
        try act(.set(["title": "x"]), on: undone, session: "s7")
        try sync(mac)
        try mac.store.perform(.undoSession("s7"), on: .session("s7", of: "scout"))
        try sync(mac)
        #expect(try server.record(undone)?.fields["title"] == .string("Report \(undone.id)"))
        #expect(try act(.set(["title": "y"]), on: undone, permissions: own).seq != nil)
        // Its journal entries stay its own, but for deleting.
        let entry = try written("journal")
        try mac.store.editNote(entry, body: "one\ntwo\nthree\nmine\n")
        try sync(mac)
        #expect(try edit(entry, own).seq != nil && act(.set(["title": "x"]), on: entry, permissions: own).seq != nil)
        #expect(try act(.delete, on: entry, permissions: own).seq == nil, "with what I wrote in it")
        #expect(try act(.delete, on: written("journal"), permissions: own).seq != nil)
    }

    @Test func whatIsInTheTrashIsNotForAgents() throws {
        let todo = RecordRef(.todo, .v7())
        try act(.create(["title": "a", "state": "suggested"]), on: todo)
        try act(.delete, on: todo)
        #expect(try act(.set(["title": "b"]), on: todo) == .rejected(code: "not_found", reason: "not found"))
        #expect(try act(.set(["state": "completed"]), on: todo).seq == nil && act(.delete, on: todo).seq == nil)
        let note = RecordRef(.note, .v7())
        try act(.create(["kind": "note", "title": "a", "body": "x"]), on: note)
        try act(.delete, on: note)
        #expect(try act(.set(["title": "b"]), on: note).seq == nil && act(.delete, on: note).seq == nil)
    }

    /// Each is short enough, and merged with the last: both kept, since both only added.
    @Test func manyEditsDontAddUpToALongText() throws {
        let note = try note("x\n"), part = AgentLimits.maxTextBytes / 3
        let results = try (0..<5).map { i in try act(.noteEdit(baseRevision: 0, body: "x\n" + String(repeating: "\(i)", count: part) + "\n"), on: note) }
        #expect(results.contains { $0.seq != nil } && results.contains { $0.seq == nil })
        #expect(try text(note).utf8.count <= AgentLimits.maxTextBytes)
    }

    @Test func anAgentsTextsAndNotesHaveLimits() throws {
        let big = String(repeating: "word \n", count: AgentLimits.maxTextBytes / 6 + 1), note = RecordRef(.note, .v7())
        #expect(try act(.create(["kind": "note", "body": .string(big)]), on: note).seq == nil)
        #expect(try act(.create(["title": "t", "notes": .string(big), "state": "suggested"]), on: RecordRef(.todo, .v7())).seq == nil)
        #expect(try act(.create(["kind": "note", "body": "x"]), on: note).seq != nil)
        #expect(try act(.noteEdit(baseRevision: 0, body: big), on: note).seq == nil)
        // One of mine that's longer still can be edited, but not made longer.
        let long = try self.note(big)
        #expect(try act(.noteEdit(baseRevision: 0, body: String(big.dropLast(6))), on: long).seq != nil)
        #expect(try act(.noteEdit(baseRevision: 0, body: big + "more"), on: long).seq == nil)
        for i in 1..<AgentLimits.standard.notes {
            #expect(try act(.create(["kind": .string(i % 2 == 0 ? "note" : "journal"), "body": .string("\(i)")]), on: RecordRef(.note, .v7())).seq != nil)
        }
        #expect(try act(.create(["kind": "journal", "body": "over"]), on: RecordRef(.note, .v7())) == .rejected(code: "limit_reached", reason: "limit reached: notes"))
        #expect(try server.usage(of: "scout").notes == AgentLimits.standard.notes && server.usage(of: "scout").blockedNotes == 1)
    }

    // MARK: Undoing a session another one built on

    @Test func aLaterSessionsWorkIsLeftWholeAndNamed() throws {
        let later = "built on by a later session"
        func undo(_ session: String) throws -> [String] {
            let ref = RecordRef.session(session, of: "scout")
            try sync(mac)
            try mac.store.perform(.undoSession(session), on: ref)
            try sync(mac)
            guard case .array(let a)? = try server.record(ref)?.fields["skipped"] else { return [] }
            return a.compactMap(\.string)
        }
        // One it made, one of mine it rewrote, and one where the two changed different places.
        let made = RecordRef(.note, .v7()), mine = try note("a\nb\nc\n"), apart = try note((0..<20).map { "\($0)\n" }.joined()), todo = RecordRef(.todo, .v7())
        try act(.create(["kind": "note", "body": "one\n"]), on: made, session: "s1")
        try act(.create(["title": "t", "state": "suggested"]), on: todo, session: "s1")
        try act(.noteEdit(baseRevision: 0, body: "a\nB1\nc\n"), on: mine, session: "s1")
        try act(.noteEdit(baseRevision: 0, body: text(apart).replacingOccurrences(of: "2\n3\n", with: "2\nTWO\n3\n")), on: apart, session: "s1")
        try act(.noteEdit(baseRevision: 0, body: "one\ntwo\n"), on: made, session: "s2")
        try act(.set(["title": "t2"]), on: todo, session: "s2")
        try act(.noteEdit(baseRevision: 1, body: "a\nB1 and more\nc\n"), on: mine, session: "s2")
        try act(.noteEdit(baseRevision: 1, body: text(apart) + "end\n"), on: apart, session: "s2")

        #expect(try Set(undo("s1")) == ["\(made) \(later)", "\(mine) \(later)", "\(todo) \(later)"])
        #expect(try text(mine) == "a\nB1 and more\nc\n" && text(made) == "one\ntwo\n" && server.record(made)?.deleted == false)
        #expect(try text(apart) == (0..<20).map { "\($0)\n" }.joined() + "end\n")
        #expect(try server.conflictCopies(of: mine.id).isEmpty)
        // With the later one undone, the first can be, all of it.
        #expect(try undo("s2").isEmpty)
        #expect(try text(mine) == "a\nB1\nc\n" && text(made) == "one\n")
        #expect(try undo("s1").isEmpty)
        #expect(try text(mine) == "a\nb\nc\n" && server.record(made)?.deleted == true && server.record(todo)?.deleted == true)
    }

    /// What I kept of a later session, or changed between two changes of the one being undone, is mine, not a later session's.
    @Test func onlyWhatALaterSessionCouldTakeBackIsBlamedOnIt() throws {
        let kept = try note("a\nb\nc\n"), todo = RecordRef(.todo, .v7())
        try act(.noteEdit(baseRevision: 0, body: "a\nB\nc\n"), on: kept)
        try act(.noteEdit(baseRevision: 1, body: "a\nB and more\nc\n"), on: kept, session: "s2")
        try sync(mac)
        try mac.store.perform(.review(revision: 2, decision: .keep), on: kept)
        try mac.store.perform(.create(["title": "t", "state": "open", "assignee": "scout"]), on: todo)
        try sync(mac)
        try act(.set(["title": "v1"]), on: todo)
        try sync(mac)
        try mac.store.perform(.set(["title": "v2"]), on: todo)
        try sync(mac)
        #expect(try act(.set(["title": "v3"]), on: todo, at: Date() + 60).seq != nil)
        #expect(try Set(undoFirst()) == ["\(kept) conflicts with later changes", "\(todo) changed since"])
        #expect(try server.record(todo)?.fields["title"] == "v2" && text(kept) == "a\nB and more\nc\n")
    }

    func undoFirst() throws -> [String] {
        try sync(mac)
        try mac.store.perform(.undoSession("s1"), on: .session("s1", of: "scout"))
        try sync(mac)
        guard case .array(let a)? = try server.record(.session("s1", of: "scout"))?.fields["skipped"] else { return [] }
        return a.compactMap(\.string)
    }

    /// Undone once, with something left: the second time, what I've done since is left alone.
    @Test func undoingAgainLeavesWhatIDidInBetween() throws {
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "t", "state": "open", "assignee": "scout"]), on: todo)
        try sync(mac)
        try act(.set(["title": "theirs", "notes": "n"]), on: todo)
        try act(.set(["title": "later"]), on: todo, session: "s2")
        #expect(try undoFirst() == ["\(todo) built on by a later session"])
        #expect(try server.record(todo)?.fields["notes"] == nil)
        try mac.store.perform(.set(["title": "theirs", "notes": "n"]), on: todo)
        #expect(try undoFirst() == ["\(todo) changed since"])
        #expect(try server.record(todo)?.fields["title"] == "theirs" && server.record(todo)?.fields["notes"] == "n")
    }

    /// What a later session wrote after the first undo, and had undone, is no longer in the way.
    @Test func undoingAgainWorksOnceTheLaterSessionIsUndone() throws {
        let todo = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "t", "state": "open", "assignee": "scout"]), on: todo)
        try sync(mac)
        try act(.set(["title": "theirs"]), on: todo)
        try act(.set(["title": "later"]), on: todo, session: "s2")
        #expect(try undoFirst() == ["\(todo) built on by a later session"])
        try act(.set(["title": "later still"]), on: todo, session: "s2")
        try sync(mac)
        try mac.store.perform(.undoSession("s2"), on: .session("s2", of: "scout"))
        #expect(try undoFirst() == [])
        #expect(try server.record(todo)?.fields["title"] == "t")
    }

    // MARK: Discarded, then written in

    /// A note made blank and thrown away on one device, and written in on another: in whatever order the server hears of it.
    @Test func aNoteWithWordsIsNeverHidden() throws {
        for order in 0..<6 {
            for (writesLater, inTitle) in [(false, false), (true, false), (false, true), (true, true)] {
                let server = try ServerStore(), a = try Device("a"), b = try Device("b"), note = RecordRef(.note, .v7())
                try a.store.perform(.create(["kind": "note", "body": ""]), on: note)
                try a.push(to: server); try a.pull(from: server); try b.pull(from: server)
                a.wall.ms += writesLater ? 0 : 60_000
                b.wall.ms += writesLater ? 60_000 : 0
                if inTitle { try b.store.perform(.set(["title": "words\n"]), on: note) } else { try b.store.editNote(note, body: "words\n") }
                try a.store.perform(.set([Schema.discarded: true]), on: note)
                try a.store.perform(.delete, on: note)
                if order >= 3 { try a.store.perform(.restore, on: note); try a.store.perform(.delete, on: note) }
                // b's edit before, among or after a's changes.
                let mine = try a.store.pending(), cut = [0, 1, mine.count][order % 3]
                try a.store.acknowledge(server.push(Array(mine[..<cut]), as: a.principal))
                try b.push(to: server)
                try a.store.acknowledge(server.push(Array(mine[cut...]), as: a.principal))
                for d in [a, b, a, b] { try d.push(to: server); try d.pull(from: server) }
                let s = try #require(try server.record(note))
                #expect((s.fields["body"] == "words\n" || s.fields["title"] == "words\n") && s.fields[Schema.discarded] == nil, "order \(order), later \(writesLater): \(s.fields)")
                for d in [a, b] { #expect(try d.store.record(note)?.fields == s.fields && d.store.record(note)?.deleted == s.deleted) }
            }
        }
    }

    // MARK: Deleted for good before it was sent

    @Test func whatANeverSentNoteHeldGoesWithIt() throws {
        let note = RecordRef(.note, .v7()), picture = RecordRef(.attachment, .v7())
        try mac.store.perform(.create(["kind": "note", "body": "x"]), on: note)
        try mac.store.perform(.create(["owner": .string(note.description), "blob": testBlob, "key": testKey, "size": 3, "mime": "image/png"]), on: picture)
        try mac.store.perform(.delete, on: note)
        try mac.store.perform(.purge, on: note)
        #expect(try mac.store.record(picture) == nil && mac.store.pending().isEmpty)
        // Once a push has begun, the server may have them: then it's told.
        let sent = RecordRef(.note, .v7()), its = RecordRef(.attachment, .v7())
        try mac.store.perform(.create(["kind": "note", "body": "x"]), on: sent)
        try mac.store.perform(.create(["owner": .string(sent.description), "blob": testBlob, "key": testKey, "size": 3, "mime": "image/png"]), on: its)
        _ = try server.push(mac.store.pending(), as: mac.principal)
        try mac.store.perform(.delete, on: sent)
        try mac.store.perform(.purge, on: sent)
        try sync(mac)
        #expect(try server.record(its)?.purged == true && mac.store.record(its)?.purged == true)
    }

    // MARK: Refused records

    @Test func whatANoteHoldsIsSentAgainOnceTheNoteIsTaken() throws {
        let scoped = try Device("work", scope: Scope(areas: [work.id]))
        scoped.wall.ms = mac.wall.ms
        try sync(scoped)
        let note = RecordRef(.note, .v7()), todo = RecordRef(.todo, .v7()), picture = RecordRef(.attachment, .v7()), link = RecordRef(.link, .v7())
        try scoped.store.perform(.create(["kind": "note", "body": "x"]), on: note)
        try scoped.store.perform(.create(["title": "y", "state": "open"]), on: todo)
        try scoped.store.perform(.create(["owner": .string(note.description), "blob": testBlob, "key": testKey, "size": 3, "mime": "image/png"]), on: picture)
        try scoped.store.perform(.create(["from": .string(note.description), "to": .string(todo.description)]), on: link)
        try sync(scoped)
        #expect(try scoped.store.rejected().count == 4)
        for ref in [todo, note] { try scoped.store.perform(.set(["area": .ref(work.id)]), on: ref) }
        try sync(scoped)
        #expect(try scoped.store.rejected().isEmpty)
        #expect(try server.record(picture) != nil && server.record(link) != nil)
    }

    /// The note goes again first, being changed, and then the project it's in, which it needs.
    @Test func whatIsInAListIsSentAfterIt() throws {
        let scoped = try Device("work", scope: Scope(areas: [work.id]))
        scoped.wall.ms = mac.wall.ms
        try sync(scoped)
        let project = RecordRef(.project, .v7()), note = RecordRef(.note, .v7())
        try scoped.store.perform(.create(["title": "p"]), on: project)
        try scoped.store.perform(.create(["kind": "note", "body": "x", "project": .ref(project.id)]), on: note)
        try sync(scoped)
        #expect(try scoped.store.rejected().count == 2)
        try scoped.store.perform(.set(["title": "n"]), on: note)
        try scoped.store.perform(.set(["area": .ref(work.id)]), on: project)
        try sync(scoped)
        #expect(try scoped.store.rejected().isEmpty && server.record(note)?.fields["title"] == "n")
    }

    // MARK: Upgrading

    @Test func anUpgradeCountsWhatWasAlreadyWaiting() throws {
        let db = try DatabaseQueue(), untouched = UUID.v7().uuidString, waiting = UUID.v7().uuidString
        try ServerStore.migrator.migrate(db, upTo: "v2 blobs")
        try db.write { db in
            for (seq, id) in [untouched, waiting].enumerated() {
                try db.execute(sql: "INSERT INTO record (type, id, fields, clocks, created_by, updated_by, seq) VALUES ('note', ?, '{\"kind\":\"note\",\"body\":\"x\"}', '{}', 'user/mac', 'user/mac', ?)",
                               arguments: [id, seq + 1])
                try db.execute(sql: """
                    INSERT INTO oplog (seq, op_id, actor, record_type, record_id, op, before, result, at) VALUES (?, ?, 'user/mac', 'note', ?, ?, '{}', ?, 1)
                    """, arguments: [seq + 1, UUID().uuidString, id,
                                     JSON.encode(Op(actor: .user(device: "mac"), record: RecordRef(.note, UUID(uuidString: id)!), kind: .create(["kind": "note", "body": "x"]), clock: .zero)),
                                     JSON.encode(OpResult.applied(seq: Int64(seq + 1)))])
            }
            for (rev, kind, actor) in [(1, "edit", "agent/scout/s"), (2, "edit", "agent/scout/s"), (nil, "conflict", "user/mac")] as [(Int?, String, String)] {
                try db.execute(sql: "INSERT INTO revision (note_id, rev, kind, body, actor, seq) VALUES (?, ?, ?, 'x', ?, 2)", arguments: [waiting, rev, kind, actor])
            }
        }
        try ServerStore.migrator.migrate(db)
        let rows = try db.read { try Row.fetchAll($0, sql: "SELECT id, fields, seq FROM record ORDER BY seq") }
        #expect(rows.map { $0["id"] as String } == [untouched, waiting])
        #expect(rows[0]["seq"] == 1 && rows[1]["seq"] as Int64 > 2)
        let fields = try JSON.decode(Fields.self, rows[1]["fields"])
        #expect(fields[Schema.unreviewed] == 2 && fields[Schema.conflicts] == 1 && fields["body"] == "x")
        // The next change must get a seq of its own, or a device that has pulled this far would miss it.
        #expect(try db.read { try Int64.fetchOne($0, sql: "SELECT MAX(seq) FROM oplog") } == rows[1]["seq"])
    }

    /// Rolled back for a while, the older server wrote revisions with no word of images or reviews.
    @Test func whatAnOlderServerWroteMeanwhileIsMadeUpFor() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("rolled-\(UUID().uuidString).sqlite").path
        defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + end) } }
        let note = RecordRef(.note, .v7()), shown = UUID.v7(), me = Principal.device(name: "mac", scope: .all)
        do {
            let store = try ServerStore(path: path)
            _ = try store.push([Op(actor: .user(device: "mac"), record: note, kind: .create(["kind": "note", "body": "x"]), clock: HLC(millis: 1, counter: 0, node: "mac"))], as: me)
            try store.db.write {
                try $0.execute(sql: "INSERT INTO revision (note_id, rev, kind, body, actor, seq) VALUES (?, 1, 'edit', ?, 'agent/scout/s', 1)",
                               arguments: [note.id.uuidString, "![](\(AttachmentLink.url(shown)))"])
            }
        }
        for _ in 0..<2 {
            let store = try ServerStore(path: path)
            #expect(try store.db.read { try String.fetchAll($0, sql: "SELECT attachment FROM mention") } == [shown.uuidString])
            #expect(try store.record(note)?.fields[Schema.unreviewed] == 1 && store.currentSeq() == 2)
        }
    }
}
