import BureauCore
import Foundation
import GRDB
import Testing
@testable import BureauEngine

/// Ways a scoped device or an agent could learn of, read or write what's outside its scope.
@Suite struct ScopeLeaks {
    let server = try! ServerStore()
    let owner = try! Device("owner")
    let work = UUID.v7(), home = UUID.v7()

    init() throws {
        for (id, title) in [(work, "Work"), (home, "Home")] {
            try owner.store.perform(.create(["title": .string(title)]), on: RecordRef(.area, id))
        }
        try sync()
    }

    func sync() throws { try owner.push(to: server); try owner.pull(from: server) }

    func make(_ type: RecordType, _ fields: Fields) throws -> RecordRef {
        let ref = RecordRef(type, .v7())
        try owner.store.perform(.create(fields), on: ref)
        return ref
    }

    func purge(_ ref: RecordRef) throws {
        try owner.store.perform(.delete, on: ref)
        try owner.store.perform(.purge, on: ref)
        try sync()
    }

    func attachment(to ref: RecordRef) throws -> RecordRef {
        try make(.attachment, ["owner": .string(ref.description), "blob": testBlob, "key": testKey, "size": 3, "mime": "image/png"])
    }

    func seen(by principal: Principal, since: Int64 = 0) throws -> Set<RecordRef> {
        Set(try server.pull(PullRequest(since: since, limit: 1000), as: principal).records.map(\.ref))
    }

    func agent(_ permissions: Set<Permission>, _ scope: Scope = .all) -> Principal {
        .agent(AgentPolicy(name: "scout", permissions: permissions, scope: scope), session: "s")
    }

    let unfiled = Principal.device(name: "work", scope: Scope(unfiled: true))

    /// What's under a purged record isn't unfiled: nobody knows any more whose it was.
    @Test func whatAPurgedRecordHeldStaysPrivate() throws {
        let note = try make(.note, ["title": "Private", "kind": "note", "body": "", "area": .ref(home)])
        let journal = try make(.note, ["kind": "journal", "body": ""])
        let other = try make(.note, ["title": "Free", "kind": "note", "body": ""])
        let onNote = try attachment(to: note), onJournal = try attachment(to: journal), onFree = try attachment(to: other)
        let link = try make(.link, ["from": .string(other.description), "to": .string(note.description)])
        let project = try make(.project, ["title": "P", "area": .ref(home)])
        let heading = try make(.heading, ["title": "H", "project": .ref(project.id)])
        let under = try make(.todo, ["title": "T", "state": "open", "heading": .ref(heading.id)])
        try sync()
        #expect(try seen(by: unfiled) == [other, onFree])
        for ref in [note, journal, heading] { try purge(ref) }
        #expect(try seen(by: unfiled) == [other, onFree])
        #expect(try seen(by: .device(name: "j", scope: Scope(journal: true))).isEmpty)
        try purge(project)
        #expect(try seen(by: unfiled) == [other, onFree])
        #expect(try seen(by: .device(name: "owner", scope: .all)).isSuperset(of: [onNote, onJournal, link, under]))

        // Nor can it be written to.
        let op = Op(actor: .user(device: "work"), record: under, kind: .set(["title": "x"]), clock: HLC(millis: 1, counter: 0, node: "w"))
        #expect(try server.push([op], as: unfiled)[op.id] == .rejected(code: "not_found", reason: "not found"))
        let gone = Op(actor: .user(device: "work"), record: note, kind: .set(["title": "x"]), clock: HLC(millis: 1, counter: 0, node: "w"))
        #expect(try server.push([gone], as: unfiled)[gone.id] == .rejected(code: "not_found", reason: "not found"))
    }

    /// Records that refer to each other or to nothing were treated as journal entries, which some callers may read.
    @Test func brokenReferencesAreHidden() throws {
        let nowhere = try attachment(to: RecordRef(.note, .v7()))
        let a = RecordRef(.attachment, .v7()), b = RecordRef(.attachment, .v7())
        for (x, y) in [(a, b), (b, a)] {
            try owner.store.perform(.create(["owner": .string(y.description), "blob": testBlob, "key": testKey, "size": 3, "mime": "m"]), on: x)
        }
        try sync()
        let nosy = Scope(areas: [work], journal: true, unfiled: true)
        #expect(try seen(by: .device(name: "d", scope: nosy)).isDisjoint(with: [nowhere, a, b]))
        #expect(try seen(by: agent(Set(Permission.allCases))).isDisjoint(with: [nowhere, a, b]))
    }

    /// An agent reads an attachment or link only if it may read what it belongs to.
    @Test func attachmentsNeedTheirOwnersPermission() throws {
        let note = try make(.note, ["title": "N", "kind": "note", "body": ""]), journal = try make(.note, ["kind": "journal", "body": ""])
        let todo = try make(.todo, ["title": "T", "state": "open"])
        let onNote = try attachment(to: note), onJournal = try attachment(to: journal), onTodo = try attachment(to: todo)
        let link = try make(.link, ["from": .string(note.description), "to": .string(journal.description)])
        try sync()
        let areas: Set = [RecordRef(.area, work), RecordRef(.area, home)]   // by name: see below
        #expect(try seen(by: agent(may("read.notes"))) == areas.union([note, onNote]))
        #expect(try seen(by: agent(may("read.journal"))) == [journal, onJournal])
        #expect(try seen(by: agent(may("read.todos"))).isSuperset(of: [todo, onTodo]))
        #expect(try seen(by: agent(may("read.todos"))).isDisjoint(with: [onNote, onJournal, link]))
        #expect(try seen(by: agent(may("read.notes", "read.journal"))) == areas.union([note, journal, onNote, onJournal, link]))
        try purge(journal)
        #expect(try !seen(by: agent(may("read.notes"))).contains(journal), "not even that there was one")
    }

    /// Every place a record names must be in scope, not just the first.
    @Test func aRecordCantBeSlippedIntoAPrivateProject() throws {
        let project = try make(.project, ["title": "P", "area": .ref(home)])
        let heading = try make(.heading, ["title": "H", "project": .ref(project.id)])
        let mine = try make(.project, ["title": "W", "area": .ref(work)])
        try sync()
        let mac = try Device("work", scope: Scope(areas: [work]))
        for fields: Fields in [["area": .ref(work), "project": .ref(project.id)], ["area": .ref(work), "heading": .ref(heading.id)],
                               ["project": .ref(mine.id), "heading": .ref(heading.id)], ["area": .ref(work), "heading": .ref(.v7())]] {
            let op = Op(actor: .user(device: "work"), record: RecordRef(.todo, .v7()),
                        kind: .create(fields.merging(["title": "T", "state": "open"]) { $1 }), clock: HLC(millis: 1, counter: 0, node: "w"))
            #expect(try server.push([op], as: mac.principal)[op.id] == .rejected(code: "not_found", reason: "not found"))
        }
        try mac.store.perform(.create(["title": "Fine", "state": "open", "area": .ref(work), "project": .ref(mine.id)]), on: RecordRef(.todo, .v7()))
        #expect(try mac.push(to: server).values.allSatisfy { $0.seq != nil })
    }

    /// A first pull names nothing private on any page; later ones only what could have been here.
    @Test func aFirstPullNamesNothingItHides() throws {
        let moving = try make(.todo, ["title": "Moves", "state": "open", "area": .ref(work)])
        for i in 0..<30 { _ = try make(.todo, ["title": .string("t\(i)"), "state": "open", "area": .ref(i % 3 == 0 ? work : home)]) }
        _ = try make(.agent, ["name": "scout"])
        try sync()
        let mac = try Device("work", scope: Scope(areas: [work]))

        // Moved away while the pull is under way, after its page came: that one must be named, to be dropped.
        func pull(during: () throws -> Void) throws -> [RecordRef] {
            var hidden: [RecordRef] = [], pages = 0
            while true {
                let page = try server.pull(mac.store.nextPull(limit: 5), as: mac.principal)
                hidden += page.hidden
                try mac.store.apply(page)
                pages += 1
                if try mac.store.record(moving) != nil, hidden.isEmpty { try during() }
                if !page.more { break }
            }
            #expect(pages > 3)
            return hidden
        }
        var moved = false
        let hidden = try pull {
            guard !moved else { return }
            moved = true
            try owner.store.perform(.set(["area": .ref(home)]), on: moving)
            _ = try make(.todo, ["title": "More", "state": "open", "area": .ref(work)])
            try sync()
        }
        #expect(hidden == [moving])
        #expect(try mac.store.record(moving) == nil && mac.store.records(.todo).count == 11)

        // Agents and settings are never named: a scoped device can't have had them.
        _ = try make(.agent, ["name": "nightly"])
        try sync()
        #expect(try server.pull(mac.store.nextPull(), as: mac.principal).hidden.isEmpty)

        // The app in use now doesn't send `startedAt`, and is answered as before.
        #expect(try server.pull(PullRequest(since: 5, limit: 1000), as: mac.principal).hidden.contains(moving))
    }

    /// Deleted for good elsewhere: a scoped device drops it, and the unsent change to it, without keeping its text.
    @Test func purgingReachesAScopedDevice() throws {
        let todo = try make(.todo, ["title": "Secret", "state": "open", "area": .ref(work)])
        try sync()
        let mac = try Device("work", scope: Scope(areas: [work]))
        try mac.pull(from: server)
        try mac.store.perform(.set(["notes": "also secret"]), on: todo)
        try purge(todo)
        try mac.pull(from: server)
        #expect(try mac.store.record(todo) == nil && mac.store.rejected().isEmpty && mac.store.unconfirmedCount() == 0)

        // And purging from one works, though the record is out of its sight at once.
        let mine = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Mine", "state": "open", "area": .ref(work)]), on: mine)
        try mac.push(to: server); try mac.pull(from: server)
        try mac.store.perform(.delete, on: mine); try mac.store.perform(.purge, on: mine)
        try mac.push(to: server); try mac.pull(from: server)
        #expect(try server.record(mine)?.purged == true && mac.store.record(mine) == nil && mac.store.unconfirmedCount() == 0)
    }

    /// A purge the server refuses brings the record back, instead of leaving it empty here for good.
    @Test func aRefusedPurgeComesBack() throws {
        let todo = try make(.todo, ["title": "Keep", "state": "open"])
        try owner.store.perform(.delete, on: todo)
        try sync()
        let purge = try owner.store.perform(.purge, on: todo)
        _ = try owner.store.pending()
        try owner.store.acknowledge([purge.id: .rejected(code: "invalid", reason: "invalid: some reason")])
        try owner.pull(from: server)
        #expect(try owner.store.record(todo)?.fields["title"] == "Keep" && owner.store.record(todo)?.purged == false)
        #expect(try !owner.store.isResyncing())
    }

    /// An agent can't make a record with what it couldn't set, nor tell a private record from a missing one.
    @Test func agentsCantSetMoreWhenCreating() throws {
        let agent = agent(may("create.todos", "create.notes", "update.notes.own", "delete.notes.own", "read.todos", "read.notes"), Scope(areas: [work], unfiled: true))
        let actor = Actor.agent(agent: "scout", session: "s")
        func push(_ kind: Op.Kind, _ ref: RecordRef) throws -> OpResult {
            let op = Op(actor: actor, record: ref, kind: kind, clock: HLC(millis: 1, counter: 0, node: "s"))
            return try server.push([op], as: agent)[op.id]!
        }
        for (key, value): (String, Value) in [("completedBy", "user/mac"), ("completedAt", "2026-12-21T00:00:00Z"), ("reminder", "2026-12-21T00:00:00Z"),
                                              ("evening", true), ("discarded", true), ("source", "x")] {
            #expect(try push(.create(["title": "T", "state": "suggested", key: value]), RecordRef(.todo, .v7()))
                == .rejected(code: "forbidden", reason: "forbidden: agents can't set \(key)"))
        }
        for key in ["pinned", "source"] {
            #expect(try push(.create(["title": "N", "kind": "note", "body": "", key: key == "pinned" ? true : "x"]), RecordRef(.note, .v7())).seq == nil)
        }
        #expect(try push(.create(["title": "T", "state": "suggested", "notes": "n", "deadline": "2026-12-24", "area": .ref(work), "tags": .array(["a"])]),
                         RecordRef(.todo, .v7())).seq != nil)
        #expect(try push(.create(["title": "N", "kind": "note", "body": "Text", "area": .ref(work)]), RecordRef(.note, .v7())).seq != nil)

        let hiddenTodo = try make(.todo, ["title": "T", "state": "open", "area": .ref(home)])
        let hiddenNote = try make(.note, ["title": "N", "kind": "note", "body": "", "area": .ref(home)])
        try sync()
        for kind: Op.Kind in [.set(["title": "x"]), .delete] {
            for (type, there) in [(RecordType.todo, hiddenTodo), (.note, hiddenNote)] {
                #expect(try push(kind, there) == push(kind, RecordRef(type, .v7())))
            }
        }
    }

    /// To file a note, an agent has to know what there is to file it in, by name: nothing of what's to do there.
    @Test func anAgentForNotesKnowsTheListsByName() throws {
        let project = try make(.project, ["title": "P", "notes": "plan", "area": .ref(work), "status": "open"])
        let elsewhere = try make(.project, ["title": "Q", "area": .ref(home)])
        _ = try make(.heading, ["title": "H", "project": .ref(project.id)])
        _ = try make(.todo, ["title": "T", "state": "open", "project": .ref(project.id)])
        try sync()
        for permission in [Permission.create(.notes), .read(.notes, .own), .read(.notes, .yours), .read(.notes, .others)] {
            let scout = agent([permission], Scope(areas: [work]))
            let records = try server.pull(PullRequest(since: 0), as: scout).records
            #expect(Set(records.map(\.ref)) == [RecordRef(.area, work), project])
            let named = try #require(records.first { $0.ref == project })
            #expect(named.fields == ["title": "P", "area": .ref(work), "status": "open"] && named.clocks["notes"] == nil)
        }
        #expect(try seen(by: agent(may("read.journal"))).isEmpty)
        // One that reads only its own to-dos knows my lists by name too, and not what's to do there.
        let own = try server.pull(PullRequest(since: 0), as: agent(may("read.todos.own"), Scope(areas: [work]))).records
        #expect(Set(own.map(\.ref.type)) == [.area, .project, .heading] && own.first { $0.ref == project }?.fields["notes"] == nil)
        #expect(try !seen(by: agent(may("read.notes"), Scope(areas: [work]))).contains(elsewhere))
        // Knowing a name is no permission to change it.
        let scout = agent(may("read.notes", "create.notes", "update.notes.own", "delete.notes.own"), Scope(areas: [work]))
        let op = Op(actor: scout.actor, record: project, kind: .set(["title": "x"]), clock: HLC(millis: 1, counter: 0, node: "a"))
        guard case .rejected = try server.push([op], as: scout)[op.id] else { Issue.record("changed"); return }
    }

    /// A caller that's up to date hears of a record it can't see only if it had it.
    @Test func whatItNeverHadIsntNamed() throws {
        let mine = try make(.note, ["title": "W", "kind": "note", "body": "", "area": .ref(work)])
        let theirs = try make(.note, ["title": "H", "kind": "note", "body": "", "area": .ref(home)])
        let old = try make(.note, ["kind": "journal", "body": "dear diary"])
        try sync()
        let device = Principal.device(name: "work", scope: Scope(areas: [work])), scout = agent(may("read.notes"), Scope(areas: [work]))
        let since = try server.currentSeq()
        func hidden(_ p: Principal) throws -> [RecordRef] { try server.pull(PullRequest(since: since, limit: 1000), as: p).hidden }
        let journal = try make(.note, ["kind": "journal", "body": "dear diary"])
        try owner.store.editNote(theirs, body: "more\n")
        try sync()
        for p in [device, scout] { #expect(try hidden(p).isEmpty) }
        // Moved out of its sight, and one that came and went between two visits.
        try owner.store.perform(.set(["area": .ref(home)]), on: mine)
        try owner.store.perform(.set(["area": .ref(work)]), on: theirs); try sync()
        try owner.store.perform(.set(["area": .ref(home)]), on: theirs); try sync()
        for p in [device, scout] { #expect(try hidden(p) == [mine]) }
        // One made and deleted for good since is nobody's business. Of one from before, an agent is only told to start again.
        try purge(journal)
        #expect(try hidden(scout) == [mine])
        try purge(old)
        let answer = try server.pull(PullRequest(since: since, limit: 1000), as: scout)
        #expect(answer.resyncRequired && answer.hidden.isEmpty && answer.records.isEmpty)
        #expect(try !server.pull(PullRequest(since: 0, limit: 1000), as: scout).resyncRequired)
    }

    /// Its own new record, moved out of its sight before it has pulled that back: it made it, so it can be told.
    @Test(arguments: [true, false]) func whatADeviceMadeItselfIsDroppedWhenItGoes(purged: Bool) throws {
        let work = UUID.v7(), home = UUID.v7(), t = RecordRef(.todo, .v7())
        let mac = try Device("mac"), scoped = try Device("work", scope: Scope(areas: [work])), server = try ServerStore()
        for id in [work, home] { try mac.store.perform(.create(["title": "A"]), on: RecordRef(.area, id)) }
        try mac.sync(with: server); try scoped.sync(with: server)
        try scoped.store.perform(.create(["title": "Mine", "state": "open", "area": .ref(work)]), on: t)
        try scoped.push(to: server)
        try mac.sync(with: server)
        if purged { try mac.store.perform(.delete, on: t); try mac.store.perform(.purge, on: t) } else { try mac.store.perform(.set(["area": .ref(home)]), on: t) }
        try mac.sync(with: server)
        let pull = try server.pull(scoped.store.nextPull(), as: scoped.principal)
        #expect(pull.hidden == [t])
        // Nobody else hears of it.
        #expect(try server.pull(PullRequest(since: 2), as: .device(name: "other", scope: Scope(areas: [work]))).hidden.isEmpty)
        try scoped.sync(with: server)
        #expect(try scoped.store.record(t) == nil && scoped.store.unconfirmedCount() == 0 && scoped.store.rejected().isEmpty)
    }

    /// A device's scope is changed: it starts again, so it has what it may see now and nothing else, and hears no ids.
    @Test(arguments: [true, false]) func aChangedScopeStartsAgain(asBefore: Bool) throws {
        let work = UUID.v7(), home = UUID.v7(), private_ = UUID.v7(), server = try ServerStore(), mac = try Device("mac")
        var laptop = try Device("laptop", scope: Scope(areas: [work, home]))
        var todos: [UUID: RecordRef] = [:]
        for id in [work, home, private_] {
            todos[id] = RecordRef(.todo, .v7())
            try mac.store.perform(.create(["title": "A"]), on: RecordRef(.area, id))
            try mac.store.perform(.create(["title": "T", "state": "open", "area": .ref(id)]), on: todos[id]!)
        }
        func sync() throws { if asBefore { try laptop.syncAsBefore(with: server) } else { try laptop.sync(with: server) } }
        func held() throws -> Set<RecordRef> { try Set(laptop.store.records().filter { $0.ref.type == .todo }.map(\.ref)) }
        try mac.sync(with: server); try sync()
        #expect(try held() == [todos[work]!, todos[home]!])
        for areas in [[work], [work, private_], [home]] {
            laptop.principal = .device(name: "laptop", scope: Scope(areas: Set(areas)))
            let pull = try server.pull(laptop.store.nextPull(), as: laptop.principal)
            #expect(pull.resyncRequired && pull.hidden.isEmpty && pull.records.isEmpty)
            try sync()
            #expect(try held() == Set(areas.map { todos[$0]! }))
            #expect(try !server.pull(laptop.store.nextPull(), as: laptop.principal).resyncRequired, "once")
        }
    }

    /// Taken from here and never come back, then out of sight: the pull that starts again doesn't bring it, and it's dropped.
    @Test func whatNeverCameBackIsDroppedWithTheScope() throws {
        let work = UUID.v7(), home = UUID.v7(), t = RecordRef(.todo, .v7()), server = try ServerStore(), mac = try Device("mac")
        for id in [work, home] { try mac.store.perform(.create(["title": "A"]), on: RecordRef(.area, id)) }
        try mac.sync(with: server)
        var laptop = try Device("laptop", scope: Scope(areas: [work, home]))
        try laptop.sync(with: server)
        try laptop.store.perform(.create(["title": "T", "state": "open", "area": .ref(home)]), on: t)
        try laptop.push(to: server)
        laptop.principal = .device(name: "laptop", scope: Scope(areas: [work]))
        try laptop.sync(with: server)
        #expect(try laptop.store.record(t) == nil && laptop.store.unconfirmedCount() == 0)
        // Nor on its first pull.
        let new = try Device("new", scope: Scope(areas: [work])), u = RecordRef(.todo, .v7())
        try new.store.perform(.create(["title": "U", "state": "open", "area": .ref(work)]), on: u)
        try new.push(to: server)
        try mac.sync(with: server); try mac.store.perform(.set(["area": .ref(home)]), on: u); try mac.sync(with: server)
        try new.sync(with: server)
        #expect(try new.store.record(u) == nil && new.store.unconfirmedCount() == 0)
    }
}
