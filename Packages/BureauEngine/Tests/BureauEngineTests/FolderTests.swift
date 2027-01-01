import BureauCore
import Foundation
import GRDB
import Testing
@testable import BureauEngine

/// Folders as the server keeps them: who sees them, where they may go, and what older apps are told.
@Suite struct Folders {
    let base: ScopeLeaks

    init() throws { base = try ScopeLeaks() }

    private func op(_ ref: RecordRef, _ kind: Op.Kind, _ millis: UInt64 = 1) -> Op {
        Op(actor: .user(device: "owner"), record: ref, kind: kind, clock: HLC(millis: millis, counter: 0, node: "t"))
    }

    @Test func aScopeHasTheFoldersInItAndWhatsInThem() throws {
        let outer = try base.make(.folder, ["title": "Outer", "area": .ref(base.home)])
        var inner = outer
        for n in 1..<Schema.maxFolderDepth { inner = try base.make(.folder, ["title": .string("\(n)"), "folder": .ref(inner.id)]) }
        let note = try base.make(.note, ["title": "N", "kind": "note", "body": "", "folder": .ref(inner.id)]), picture = try base.attachment(to: note)
        let free = try base.make(.folder, ["title": "Free"])
        try base.sync()
        let home = Principal.device(name: "home", scope: Scope(areas: [base.home])), work = Principal.device(name: "work", scope: Scope(areas: [base.work]))
        #expect(try base.seen(by: home).isSuperset(of: [outer, inner, note, picture]))
        #expect(try base.seen(by: work) == [RecordRef(.area, base.work)])
        #expect(try base.seen(by: base.unfiled) == [free])

        // Moved once, all of it comes into the other's sight and leaves the first's.
        let homeAt = try base.server.pull(PullRequest(since: 0, limit: 1000), as: home).cursor, workAt = try base.server.pull(PullRequest(since: 0, limit: 1000), as: work).cursor
        try base.owner.store.perform(.set(["area": .ref(base.work)]), on: outer)
        try base.sync()
        #expect(try base.seen(by: work, since: workAt).isSuperset(of: [outer, inner, note, picture]))
        #expect(try Set(base.server.pull(PullRequest(since: homeAt, limit: 1000), as: home).hidden).isSuperset(of: [outer, inner, note, picture]))

        // Nor can anything be put where the caller can't see.
        let slipped = Op(actor: .user(device: "home"), record: RecordRef(.note, .v7()), kind: .create(["title": "", "kind": "note", "area": .ref(base.home), "folder": .ref(inner.id)]),
                         clock: HLC(millis: 1, counter: 0, node: "h"))
        #expect(try base.server.push([slipped], as: home)[slipped.id] == .rejected(code: "not_found", reason: "not found"))
        try base.purge(outer)
        #expect(try base.seen(by: work).isDisjoint(with: [inner, note, picture]) && base.seen(by: base.unfiled) == [free])
    }

    @Test func aFolderCantBeInsideItselfNorTooDeep() throws {
        let owner = base.owner.principal
        var chain = [try base.make(.folder, ["title": "0"])]
        for n in 1..<Schema.maxFolderDepth { chain.append(try base.make(.folder, ["title": .string("\(n)"), "folder": .ref(chain[n - 1].id)])) }
        try base.sync()
        let later = UInt64(Date().timeIntervalSince1970 * 1000) + 1000
        for (ref, into) in [(chain[0], chain[0]), (chain[0], chain[5]), (chain[3], chain[4])] {
            let move = op(ref, .set(["folder": .ref(into.id)]), later)
            #expect(try base.server.push([move], as: owner)[move.id]?.seq == nil)
        }
        let deeper = op(RecordRef(.folder, .v7()), .create(["title": "", "folder": .ref(chain.last!.id)]), later)
        #expect(try base.server.push([deeper], as: owner)[deeper.id]?.seq == nil)
        // One that lost to a newer move changes nothing, and isn't refused for what it would have done.
        let old = op(chain[0], .set(["folder": .ref(chain[2].id), "title": "x"]), 1)
        #expect(try base.server.push([old], as: owner)[old.id]?.seq == nil || base.server.record(chain[0])?.fields["folder"]?.string == nil)
        let sideways = op(chain[3], .set(["folder": .ref(chain[0].id)]), later)
        #expect(try base.server.push([sideways], as: owner)[sideways.id]?.seq != nil)
        // What's in it counts: a folder can only go in as many as leave room for its own.
        let top = try base.make(.folder, ["title": "top"])
        try base.sync()
        let onTop = op(top, .set(["folder": .ref(chain[0].id)]), later), whole = op(chain[0], .set(["folder": .ref(top.id)]), later + 2)
        #expect(try base.server.push([whole], as: owner)[whole.id]?.seq != nil, "19 under one")
        #expect(try base.server.push([onTop], as: owner)[onTop.id]?.seq == nil, "a circle")
        let above = try base.make(.folder, ["title": "above"])
        try base.sync()
        let two = op(top, .set(["folder": .ref(above.id)]), later + 3)
        #expect(try base.server.push([two], as: owner)[two.id]?.seq != nil)
        let more = try base.make(.folder, ["title": "more"])
        try base.sync()
        // Now it's as deep as can be, and goes in nothing else.
        let three = op(above, .set(["folder": .ref(more.id)]), later + 4)
        #expect(try base.server.push([three], as: owner)[three.id] == .rejected(code: "invalid", reason: "invalid: folders can't go that deep"))
        let deepest = try base.server.allRecords().filter { $0.ref.type == .folder }.map { f in
            var at: RecordState? = f, n = 0
            while let here = at { n += 1; at = try here.fields["folder"]?.string.flatMap(UUID.init(uuidString:)).flatMap { try base.server.record(RecordRef(.folder, $0)) } }
            return n
        }.max()
        #expect(deepest == Schema.maxFolderDepth)
    }

    /// Such an app can still send what it changed.
    @Test func anOlderAppsMoveTakesANoteOutOfItsFolder() throws {
        let folder = try base.make(.folder, ["title": "F", "area": .ref(base.home)]), note = try base.make(.note, ["title": "N", "kind": "note", "body": "", "folder": .ref(folder.id)])
        try base.sync()
        let later = UInt64(Date().timeIntervalSince1970 * 1000) + 1000
        func old(_ fields: Fields, _ millis: UInt64) -> Op {
            Op(actor: .user(device: "owner"), record: note, kind: .set(fields), clock: HLC(millis: millis, counter: 0, node: "p"), protocolVersion: 1)
        }
        let renamed = old(["title": "M"], later), moved = old(["area": .ref(base.work), "project": .null], later + 1)
        _ = try base.server.push([renamed], as: base.owner.principal)
        #expect(try base.server.record(note)?.fields["folder"] == .ref(folder.id))
        _ = try base.server.push([moved], as: base.owner.principal)
        #expect(try base.server.record(note)?.fields["folder"]?.string == nil)
        #expect(try base.seen(by: .device(name: "work", scope: Scope(areas: [base.work]))).contains(note))
        #expect(try !base.seen(by: .device(name: "home", scope: Scope(areas: [base.home]))).contains(note))
        // One made before it, though it comes after, loses to it whole.
        let earlier = Op(actor: .user(device: "owner"), record: note, kind: .set(["folder": .ref(folder.id), "area": .null, "project": .null]), clock: HLC(millis: later, counter: 5, node: "m"))
        _ = try base.server.push([earlier], as: base.owner.principal)
        let now = try base.server.record(note)?.fields
        #expect(now?["area"] == .ref(base.work) && now?["folder"]?.string == nil)
    }

    /// It can't read an answer with a record of a type it doesn't know, so it's told before it gets one, and keeps its place.
    @Test func anOlderAppIsToldToUpdateOnceThereIsAFolder() throws {
        let device = Principal.device(name: "owner", scope: .all)
        #expect(try !base.server.pull(PullRequest(since: 0), as: device, version: 1).records.isEmpty)
        let before = try base.server.currentSeq()
        let folder = try base.make(.folder, ["title": "F"])
        try base.sync()
        for since in [0, before] { #expect(throws: PullError.updateRequired) { try base.server.pull(PullRequest(since: since), as: device, version: 1) } }
        #expect(try base.server.pull(PullRequest(since: before), as: device).records.map(\.ref) == [folder])
        // One that can't see it isn't told, not even by being stopped.
        let work = Principal.device(name: "work", scope: Scope(areas: [base.work]))
        #expect(try base.server.pull(PullRequest(since: 0), as: work, version: 1).records.map(\.ref) == [RecordRef(.area, base.work)])
    }

    @Test func agentsFileNotesInFoldersAndDontMakeThem() throws {
        let folder = try base.make(.folder, ["title": "F", "area": .ref(base.work)]), hidden = try base.make(.folder, ["title": "H", "area": .ref(base.home)])
        try base.sync()
        let agent = base.agent(may("create.notes", "update.notes.own", "delete.notes.own", "read.notes"), Scope(areas: [base.work]))
        #expect(try base.seen(by: agent) == [RecordRef(.area, base.work), folder])
        #expect(try base.seen(by: base.agent(may("read.todos"))).isDisjoint(with: [folder, hidden]))
        func push(_ ref: RecordRef, _ kind: Op.Kind) throws -> OpResult? {
            let op = Op(actor: .agent(agent: "scout", session: "s"), record: ref, kind: kind, clock: HLC(millis: 1, counter: 0, node: "a"))
            return try base.server.push([op], as: agent)[op.id]
        }
        func note(in f: RecordRef) throws -> OpResult? { try push(RecordRef(.note, .v7()), .create(["title": .string(f.description), "kind": "note", "body": "x", "folder": .ref(f.id)])) }
        #expect(try note(in: folder)?.seq != nil && note(in: hidden)?.seq == nil)
        #expect(try push(RecordRef(.folder, .v7()), .create(["title": "Mine", "area": .ref(base.work)]))?.seq == nil)
        #expect(try push(folder, .set(["title": "Mine"]))?.seq == nil && push(folder, .delete)?.seq == nil)
        // Its name, not what it was called before.
        #expect(throws: (any Error).self) { try base.server.history(HistoryRequest(record: folder), as: agent) }
        // Nor into one that's gone.
        try base.owner.store.perform(.delete, on: folder)
        try base.sync()
        #expect(try note(in: folder)?.seq == nil && note(in: RecordRef(.folder, .v7()))?.seq == nil)
    }
}
