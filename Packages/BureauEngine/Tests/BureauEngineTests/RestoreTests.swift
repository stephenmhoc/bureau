import BureauCore
import Foundation
import GRDB
import Testing
@testable import BureauEngine

extension ServerStore {
    /// A copy as the backups take it. `marked` is what `backup.sh` does to its copies; those from before it did aren't.
    func backup(marked: Bool = true) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "bureau-restore-\(UUID().uuidString).sqlite")
        try db.writeWithoutTransaction { try $0.execute(sql: "VACUUM INTO ?", arguments: [url.path]) }
        if marked { try DatabaseQueue(path: url.path).write { try $0.execute(sql: "PRAGMA user_version = \(ServerStore.backupMark)") } }
        return url
    }
}

extension Device {
    /// As `SyncEngine` syncs.
    func sync(with server: ServerStore, page: Int = 50, batch: Int = 200) throws {
        func pull() throws -> Bool {
            while true {
                let answer = try server.pull(store.nextPull(limit: page), as: principal)
                if let lost = answer.lost { try store.rejoin(lost); return true }
                if answer.resyncRequired { try store.resetForResync(); continue }
                try store.apply(answer)
                if !answer.more { return false }
            }
        }
        func push() throws -> Bool {
            while case let request = try store.nextPush(limit: batch), !request.ops.isEmpty {
                let answer = try server.push(request, as: principal)
                if let lost = answer.lost { try store.rejoin(lost); return true }
                try store.acknowledge(answer.results)
            }
            return false
        }
        var lost = try store.isRejoining(), tries = 0
        repeat {
            tries += 1
            try #require(tries < 4)
            if lost, try pull() { continue }
            lost = try push()
            if !lost { lost = try pull() }
        } while lost
    }

    /// As Bureau 0.2.0 syncs, which knows nothing of restores: it pushes and then pulls, and stops at what it can't do.
    func syncAsBefore(with server: ServerStore) throws {
        while case let ops = try store.pending(), !ops.isEmpty { try store.acknowledge(server.push(PushRequest(ops: ops), as: principal).results) }
        while true {
            var request = try store.nextPull(limit: 50)
            request.seen = nil
            let answer = try server.pull(request, as: principal)
            if answer.resyncRequired { try store.resetForResync(); continue }
            try store.apply(answer)
            if !answer.more { break }
        }
    }

    func agrees(with server: ServerStore) throws -> Bool {
        let truth = try server.allRecords(), view = try Dictionary(uniqueKeysWithValues: store.records().map { ($0.ref, $0) })
        return try store.unconfirmedCount() == 0 && view.count == truth.count && truth.allSatisfy { view[$0.ref]?.fields == $0.fields && view[$0.ref]?.deleted == $0.deleted }
    }
}

/// The server is restored from a backup: its devices notice, and between them put back what it lost.
@Suite struct Restores {
    let mac = try! Device("mac"), phone = try! Device("phone")
    let note = RecordRef(.note, .v7()), todo = RecordRef(.todo, .v7())

    func body(_ server: ServerStore) throws -> String? { try server.record(note)?.fields["body"]?.string }

    @Test(arguments: [true, false]) func whatWasLostComesBack(marked: Bool) throws {
        let first = try ServerStore()
        try mac.store.perform(.create(["kind": "note", "body": "one\n"]), on: note)
        try mac.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try mac.sync(with: first); try phone.sync(with: first)
        let backup = try first.backup(marked: marked)
        let later = RecordRef(.todo, .v7()), laterNote = RecordRef(.note, .v7())
        try mac.store.editNote(note, body: "one\ntwo\n")
        try mac.store.perform(.set(["title": "Oat milk"]), on: todo)
        try mac.store.perform(.create(["title": "Later", "state": "open"]), on: later)
        try mac.store.perform(.create(["title": "New", "kind": "note", "body": "new\n"]), on: laterNote)
        try mac.store.perform(.create(["owner": .string(laterNote.description), "blob": testBlob, "key": testKey, "size": 3, "mime": "image/png"]), on: RecordRef(.attachment, .v7()))
        try mac.sync(with: first); try phone.sync(with: first)
        try phone.store.editNote(note, body: "one\ntwo\nthree\n")
        try phone.store.perform(.set(["title": "Oat milk, 2"]), on: todo)
        try phone.sync(with: first)
        let before = try first.allRecords()

        let server = try ServerStore(path: backup.path)
        #expect(try server.allRecords().count == 2)
        // Written after the restore, before the other device has been.
        try mac.store.perform(.set(["notes": "since"]), on: later)
        try mac.sync(with: server)
        #expect(try mac.agrees(with: server))
        try phone.sync(with: server); try mac.sync(with: server)
        #expect(try mac.agrees(with: server) && phone.agrees(with: server))
        #expect(try mac.store.rejected().isEmpty && phone.store.rejected().isEmpty)
        #expect(try server.allRecords().count == before.count)
        #expect(try ([body(server)!] + server.conflictCopies(of: note.id)).contains("one\ntwo\nthree\n"))
        #expect(try server.record(todo)?.fields["title"] == "Oat milk, 2")
        #expect(try server.record(later)?.fields["notes"] == "since")
        #expect(try server.record(laterNote)?.fields["body"] == "new\n")
        // Nothing was in doubt when the backup said it was one.
        if marked { #expect(try body(server) == "one\ntwo\nthree\n" && server.conflictCopies(of: note.id).isEmpty) }

        // And it's over: nothing is sent or asked again.
        let seq = try server.currentSeq()
        try phone.sync(with: server); try mac.sync(with: server)
        #expect(try server.currentSeq() == seq && !mac.store.isResyncing() && server.pull(mac.store.nextPull(), as: mac.principal).records.isEmpty)
    }

    /// What a newer app wrote is sent back by one that doesn't know it, apart from the rest: a server that doesn't either refuses only that.
    @Test func whatANewerAppWroteGoesBackToo() throws {
        let first = try ServerStore()
        let backup = try first.backup()
        try mac.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try mac.sync(with: first); try phone.sync(with: first)
        var state = try #require(try phone.store.record(todo))
        let made = try #require(state.clocks["title"]), clock = HLC(millis: made.millis, counter: made.counter + 1, node: made.node)
        (state.fields["colour"], state.clocks["colour"]) = ("red", clock)
        try phone.store.apply(PullResponse(records: [state], cursor: phone.store.cursor(), more: false))
        #expect(try phone.store.record(todo)?.fields["colour"] == "red")

        let server = try ServerStore(path: backup.path)
        try phone.store.rejoin(try #require(try server.pull(phone.store.nextPull(), as: phone.principal).lost))
        try phone.store.apply(server.pull(phone.store.nextPull(), as: phone.principal))
        let sent = try phone.store.pending()
        #expect(sent.contains { $0.kind == .set(["colour": "red"]) && $0.clock == clock })
        #expect(sent.allSatisfy { if case .create(let f) = $0.kind { f["colour"] == nil } else { true } })
        try phone.sync(with: server)
        #expect(try server.record(todo)?.fields["title"] == "Milk" && phone.store.rejected().count == 1)
    }

    /// A device that hadn't heard of anything the server lost has nothing to do, and doesn't start again.
    @Test func aDeviceThatMissedNothingGoesOn() throws {
        let first = try ServerStore()
        try mac.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try mac.sync(with: first); try phone.sync(with: first)
        let backup = try first.backup()
        try mac.store.perform(.set(["title": "Oat milk"]), on: todo)
        try mac.sync(with: first)
        let server = try ServerStore(path: backup.path)
        #expect(try server.pull(phone.store.nextPull(), as: phone.principal).lost == nil)
        try phone.sync(with: server)
        // It isn't told again and again that there's something new.
        #expect(try phone.store.cursor() == server.currentSeq())
        try mac.sync(with: server); try phone.sync(with: server)
        #expect(try phone.agrees(with: server) && server.record(todo)?.fields["title"] == "Oat milk")
    }

    /// A change the server took and lost before this device pulled it back is only in its outbox.
    @Test func whatItTookAndLostGoesAgain() throws {
        let first = try ServerStore()
        try mac.sync(with: first)
        let backup = try first.backup()
        try mac.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try mac.push(to: first)
        let server = try ServerStore(path: backup.path)
        try mac.sync(with: server)
        #expect(try mac.agrees(with: server) && server.record(todo)?.fields["title"] == "Milk" && server.allRecords().count == 1)
    }

    /// Neither a deletion nor deleting for good is undone by a device that hadn't heard of it, whichever comes first.
    @Test(arguments: [true, false]) func whatWasDeletedStaysDeleted(deleterFirst: Bool) throws {
        let first = try ServerStore()
        let old = RecordRef(.note, .v7()), oldPurged = RecordRef(.todo, .v7()), new = RecordRef(.note, .v7())
        let newPurged = RecordType.allCases.filter { Schema.purgeable.contains($0) && $0 != .attachment }.map { RecordRef($0, .v7()) }
        try mac.store.perform(.create(["kind": "note", "body": "words\n"]), on: old)
        try mac.store.perform(.create(["title": "secret", "state": "open"]), on: oldPurged)
        try mac.sync(with: first)
        let backup = try first.backup()
        try mac.store.editNote(old, body: "words\nmore\n")
        try mac.store.perform(.create(["kind": "note", "body": "secret\n"]), on: new)
        for ref in newPurged {
            var fields: Fields = ["title": "secret"]
            if ref.type == .todo { fields["state"] = "open" }
            if ref.type == .note { fields["kind"] = "note" }
            if ref.type == .heading { fields["project"] = .ref(newPurged.first { $0.type == .project }!.id) }
            try mac.store.perform(.create(fields), on: ref)
        }
        try mac.sync(with: first); try phone.sync(with: first)
        for ref in [old, new, oldPurged] + newPurged { try mac.store.perform(.delete, on: ref) }
        for ref in [oldPurged] + newPurged { try mac.store.perform(.purge, on: ref) }
        try mac.sync(with: first)
        #expect(try mac.agrees(with: first))

        let server = try ServerStore(path: backup.path)
        for d in deleterFirst ? [mac, phone, mac] : [phone, mac, phone] { try d.sync(with: server) }
        #expect(try mac.agrees(with: server) && phone.agrees(with: server))
        #expect(try mac.store.rejected().isEmpty && phone.store.rejected().isEmpty)
        #expect(try server.record(old)?.deleted == true && server.record(old)?.fields["body"] == "words\nmore\n")
        #expect(try server.record(new)?.deleted == true)
        for ref in [oldPurged] + newPurged { #expect(try server.record(ref)?.purged == true, "\(ref)") }
        #expect(try server.appliedOps().filter { [oldPurged.id].contains($0.record.id) || newPurged.contains($0.record) }.allSatisfy { $0 == $0.redacted })
    }

    /// Three devices each have a different version of a note, and none knows of the others'. The oldest changes nothing.
    @Test(arguments: [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]], [true, false])
    func eachRevisionComesBackOnce(order: [Int], inBackup: Bool) throws {
        let first = try ServerStore()
        let devices = try (0..<3).map { try Device("d\($0)") }
        var backup = try first.backup()
        try devices[0].store.perform(.create(["kind": "note", "body": "a\nz\n"]), on: note)
        try devices[0].sync(with: first)
        if inBackup { backup = try first.backup() }
        for (d, text) in zip(devices, ["a\nb\nz\n", "a\nb\nc\nz\n", "a, changed\nb\nc\nd\nz\n"]) {
            try d.sync(with: first)
            try d.store.editNote(note, body: text)
            try d.sync(with: first)
        }
        let server = try ServerStore(path: backup.path)
        if inBackup {
            // Written on the restored server, by one who has none of it.
            let other = try Device("other")
            try other.sync(with: server)
            try other.store.editNote(note, body: "a\nz\nsince\n")
            try other.sync(with: server)
        }
        for i in order { try devices[i].sync(with: server) }
        for d in devices { try d.sync(with: server) }
        #expect(try body(server) == "a, changed\nb\nc\nd\nz\n" + (inBackup ? "since\n" : ""))
        #expect(try server.conflictCopies(of: note.id).isEmpty)
        for d in devices { #expect(try d.agrees(with: server) && d.store.rejected().isEmpty) }
    }

    /// Restored from the wrong backup, used, and then from an older one.
    @Test func restoredTwice() throws {
        let first = try ServerStore()
        try mac.store.perform(.create(["kind": "note", "body": "one\n"]), on: note)
        try mac.sync(with: first); try phone.sync(with: first)
        let older = try first.backup()
        try mac.store.editNote(note, body: "one\ntwo\n")
        try mac.sync(with: first)
        let newer = try first.backup()
        try mac.store.editNote(note, body: "one\ntwo\nthree\n")
        try mac.sync(with: first); try phone.sync(with: first)
        let second = try ServerStore(path: newer.path)
        try mac.sync(with: second)
        try mac.store.editNote(note, body: "one\ntwo\nthree\nfour\n")
        try mac.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try mac.sync(with: second)
        let third = try ServerStore(path: older.path)
        for d in [phone, mac, phone] { try d.sync(with: third) }
        #expect(try mac.agrees(with: third) && phone.agrees(with: third) && third.record(todo) != nil)
        let kept = try [body(third) ?? ""] + third.conflictCopies(of: note.id)
        #expect(kept.contains { $0.contains("four\n") }, "in the note, or offered beside it")
        #expect(try TextMerge.lines(body(third) ?? "").count == Set(TextMerge.lines(body(third) ?? "")).count)
    }

    /// The app is closed between finding out and having everything again.
    @Test func stoppedHalfway() throws {
        let first = try ServerStore()
        for i in 0..<20 { try mac.store.perform(.create(["title": .string("t\(i)"), "state": "open"]), on: RecordRef(.todo, .v7())) }
        try mac.store.perform(.create(["kind": "note", "body": "one\n"]), on: note)
        try mac.sync(with: first)
        let backup = try first.backup()
        try mac.store.editNote(note, body: "one\ntwo\n")
        try mac.sync(with: first)
        let server = try ServerStore(path: backup.path)
        try mac.store.editNote(note, body: "one\ntwo\nthree\n")
        try mac.store.rejoin(#require(server.push(mac.store.nextPush(), as: mac.principal).lost))
        try mac.store.apply(server.pull(mac.store.nextPull(limit: 5), as: mac.principal))
        #expect(try mac.store.isRejoining() && mac.store.record(note)?.fields["body"] == "one\ntwo\nthree\n")
        try mac.sync(with: server, page: 5)
        #expect(try mac.agrees(with: server) && body(server) == "one\ntwo\nthree\n" && server.conflictCopies(of: note.id).isEmpty)
    }

    /// Emptying the Trash while that goes on.
    @Test func purgedHalfway() throws {
        let first = try ServerStore()
        try mac.sync(with: first)
        let backup = try first.backup()
        try mac.store.perform(.create(["title": "secret", "state": "open"]), on: todo)
        try mac.store.perform(.delete, on: todo)
        try mac.sync(with: first)
        let server = try ServerStore(path: backup.path)
        try mac.store.rejoin(#require(server.pull(mac.store.nextPull(), as: mac.principal).lost))
        try mac.store.perform(.purge, on: todo)
        try mac.sync(with: server)
        #expect(try server.record(todo)?.purged == true && mac.store.record(todo)?.purged == true && mac.store.unconfirmedCount() == 0)
        #expect(try !server.appliedOps().contains { if case .create(let f) = $0.kind { f["title"] == "secret" } else { false } })
    }

    /// 0.2.0 can't send back what the server lost, so where it holds some it's stopped with all of it, waiting changes too,
    /// until it's updated.
    @Test(arguments: [true, false], [true, false]) func theAppBeforeThisKeepsWhatWasLost(marked: Bool, waiting: Bool) throws {
        let first = try ServerStore(), done = RecordRef(.todo, .v7())
        try phone.store.perform(.create(["kind": "note", "body": "one\n"]), on: note)
        try phone.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try phone.syncAsBefore(with: first)
        let backup = try first.backup(marked: marked)
        try phone.store.editNote(note, body: "one\ntwo\n")
        try phone.store.perform(.set(["title": "Oat milk", "state": "completed"]), on: todo)
        try phone.syncAsBefore(with: first)
        if waiting {
            try phone.store.editNote(note, body: "one\ntwo\nthree\n")
            try phone.store.perform(.create(["title": "Later", "state": "open"]), on: done)
        }
        let server = try ServerStore(path: backup.path)
        for _ in 0..<2 { #expect(throws: PullError.updateRequired) { try phone.syncAsBefore(with: server) } }
        #expect(try body(server) == "one\n" && phone.store.record(note)?.fields["body"] == (waiting ? "one\ntwo\nthree\n" : "one\ntwo\n"))
        try phone.sync(with: server); try mac.sync(with: server)
        #expect(try phone.agrees(with: server) && mac.agrees(with: server))
        let text = waiting ? "one\ntwo\nthree\n" : "one\ntwo\n"
        // Unmarked, it isn't known what the two have in common, so some of it is set aside.
        let kept = try TextMerge.lines(([body(server)!] + server.conflictCopies(of: note.id)).joined())
        #expect(TextMerge.lines(text).allSatisfy(kept.contains))
        if marked { #expect(try body(server) == text && server.conflictCopies(of: note.id).isEmpty) }
        #expect(try server.record(todo)?.fields["title"] == "Oat milk" && server.record(todo)?.fields["state"] == "completed")
        #expect(try (server.record(done) != nil) == waiting)
    }

    /// The server had taken a change that hadn't come back yet: where the device's pulls go on from doesn't show it.
    @Test(arguments: [false, true]) func theAppBeforeThisStopsEvenIfItLooksFine(resyncing: Bool) throws {
        let first = try ServerStore()
        try phone.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try phone.syncAsBefore(with: first)
        let backup = try first.backup()
        try phone.store.perform(.set(["title": "Oat milk"]), on: todo)
        try phone.store.acknowledge(first.push(PushRequest(ops: phone.store.pending()), as: phone.principal).results)
        if resyncing { try phone.store.resetForResync() }
        let server = try ServerStore(path: backup.path)
        #expect(throws: PullError.updateRequired) { try phone.syncAsBefore(with: server) }
        try phone.sync(with: server)
        #expect(try server.record(todo)?.fields["title"] == "Oat milk" && phone.agrees(with: server))
    }

    /// A push is refused too, whatever the device may see.
    @Test(arguments: [true, false]) func aPushOfBeforeWaitsForAnUpdate(everything: Bool) throws {
        let server = try ServerStore(), work = UUID.v7(), d = try Device("work", scope: everything ? .all : Scope(areas: [work]))
        try mac.store.perform(.create(["title": "Work"]), on: RecordRef(.area, work)); try mac.sync(with: server); try d.syncAsBefore(with: server)
        try server.beginAfterRestore()
        try d.store.perform(.create(["title": "Milk", "state": "open", "area": .ref(work)]), on: todo)
        #expect(throws: PullError.updateRequired) { try server.push(PushRequest(ops: d.store.pending()), as: d.principal) }
        try d.sync(with: server)
        #expect(try server.record(todo) != nil && d.store.unconfirmedCount() == 0)
    }

    /// Once one device has shown that it was restored, changes made here meanwhile can't hide it.
    @Test func anUnmarkedRestoreAPushGaveAwayIsKept() throws {
        let first = try ServerStore()
        try phone.store.perform(.create(["kind": "note", "body": "one\n"]), on: note)
        try phone.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try phone.syncAsBefore(with: first); try mac.sync(with: first)
        let backup = try first.backup(marked: false)
        try phone.store.editNote(note, body: "one\ntwo\n")
        try phone.store.perform(.set(["title": "Oat milk"]), on: todo)
        try phone.syncAsBefore(with: first)
        try phone.store.editNote(note, body: "one\ntwo\nthree\n")
        let server = try ServerStore(path: backup.path)
        #expect(throws: PullError.updateRequired) { try phone.syncAsBefore(with: server) }
        for i in 0..<5 { try mac.store.perform(.set(["notes": .string("\(i)")]), on: todo); try mac.sync(with: server) }
        try phone.sync(with: server)
        #expect(try server.record(todo)?.fields["title"] == "Oat milk")
    }

    /// A device that doesn't see everything can't ask how often a note it can't see was changed.
    @Test func aRevisionOutOfSightIsntTold() throws {
        let server = try ServerStore(), scoped = Principal.device(name: "work", scope: Scope(areas: [.v7()]))
        try mac.store.perform(.create(["kind": "note", "body": "one\n"]), on: note)
        try mac.sync(with: server)
        for (ref, base) in [(note, Int64(0)), (note, 1), (note, 900), (RecordRef(.note, .v7()), 900)] {
            let op = Op(actor: .user(device: "work"), record: ref, kind: .noteEdit(baseRevision: base, body: "x"), clock: HLC(millis: 1, counter: 0, node: "work"))
            guard case .rejected("not_found", _) = try #require(server.push(PushRequest(ops: [op]), as: scoped).results[op.id]) else { Issue.record("\(base)"); continue }
        }
    }

    /// It stops like the others, though it had seen nothing that was lost, and a device that's new goes on.
    @Test func aNewDeviceOfBeforeGoesOnSyncing() throws {
        let first = try ServerStore()
        try mac.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try mac.sync(with: first); try phone.syncAsBefore(with: first)
        let backup = try first.backup()
        try mac.store.perform(.set(["title": "Oat milk"]), on: todo)
        try mac.sync(with: first)
        let server = try ServerStore(path: backup.path), new = try Device("new")
        #expect(throws: PullError.updateRequired) { try phone.syncAsBefore(with: server) }
        try new.syncAsBefore(with: server)
        try new.store.perform(.create(["title": "From before", "state": "open"]), on: RecordRef(.todo, .v7()))
        try new.syncAsBefore(with: server)
        try mac.sync(with: server); try phone.sync(with: server); try new.syncAsBefore(with: server)
        for d in [mac, phone, new] { #expect(try d.agrees(with: server)) }
        #expect(try server.allRecords().count == 2 && server.record(todo)?.fields["title"] == "Oat milk")
    }

    /// An agent of before holds nothing, so it isn't held up: it starts again.
    @Test func theAgentBeforeThisStartsAgain() throws {
        let first = try ServerStore(), agent = Device(agent: "scout")
        try mac.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try mac.sync(with: first)
        let backup = try first.backup(), lost = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Lost", "state": "open"]), on: lost)
        try mac.sync(with: first); try agent.syncAsBefore(with: first)
        let server = try ServerStore(path: backup.path)
        try agent.syncAsBefore(with: server)
        #expect(try agent.store.record(todo) != nil && agent.store.record(lost) == nil)
    }

    /// A device comes back days later, when the note's revisions have been thinned out.
    @Test(arguments: [false, true]) func whatTheBackupHadIsKeptToMergeFrom(deleting: Bool) throws {
        let first = try ServerStore()
        try mac.store.perform(.create(["kind": "note", "body": "a\n"]), on: note)
        try mac.sync(with: first)
        for body in ["a\nb\n", "a\nb\nc\n"] { try mac.store.editNote(note, body: body); try mac.sync(with: first) }
        try phone.sync(with: first)
        let backup = try first.backup()
        try phone.store.editNote(note, body: "a\nb\nc\nphone\n"); try phone.sync(with: first)
        let server = try ServerStore(path: backup.path)
        try mac.sync(with: server)
        try mac.store.editNote(note, body: deleting ? "a\nb\n" : "mac\na\nb\nc\n"); try mac.sync(with: server)
        let copy = try ServerStore(path: server.backup(marked: false).path)
        try server.compactRevisions(now: Date().addingTimeInterval(3 * 86_400))
        try phone.sync(with: server); try mac.sync(with: server)
        let now = try #require(try body(server))
        #expect(TextMerge.lines(now).count == Set(TextMerge.lines(now)).count && now.contains("c\n") != deleting, "\(now)")
        #expect(try (now + server.conflictCopies(of: note.id).joined()).contains("phone\n"))
        if !deleting { #expect(now == "mac\na\nb\nc\nphone\n") }
        // Thinned by hand all the same, it's set aside rather than merged from something older.
        try copy.db.write { try $0.execute(sql: "DELETE FROM revision WHERE rev IN (1, 2)") }
        let late = try Device("phone")
        try late.store.perform(.create(["kind": "note", "body": "x\n"]), on: note)
        let after = try #require(try copy.db.read { try Row.fetchOne($0, sql: "SELECT start, after FROM restored") })
        let shown = try #require(try body(copy))
        let op = Op.recovered("a\nb\nc\nphone\n", seq: (after["after"] as Int64) + 1, over: shown, of: note, restore: after["start"], clock: HLC(millis: 1, counter: 0, node: "phone"), actor: .user(device: "phone"))
        _ = try copy.push([op], as: phone.principal)
        #expect(try body(copy) == shown && copy.conflictCopies(of: note.id) == ["a\nb\nc\nphone\n"])
    }

    /// Before the server knows of restores, or when it has never been restored, nobody starts again.
    @Test func anExistingDatabaseIsntARestoredOne() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "bureau-old-\(UUID().uuidString).sqlite")
        let queue = try DatabaseQueue(path: url.path)
        try ServerStore.migrator.migrate(queue, upTo: "v6 mentions")
        let old = try ServerStore(path: url.path)
        try mac.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try mac.sync(with: old)
        let seq = try old.currentSeq(), again = try ServerStore(path: url.path)
        #expect(try again.currentSeq() == seq && again.pull(mac.store.nextPull(), as: mac.principal).lost == nil)
        #expect(try again.pull(mac.store.nextPull(), as: mac.principal).records.isEmpty)
        // An older server's answers have none of this in them.
        let plain = try JSONDecoder().decode(PushResponse.self, from: Data(#"{"results":[]}"#.utf8))
        #expect(plain.lost == nil)
    }

    /// Devices with parts of the library hear of what went out of their sight since the restore.
    @Test func aScopedDeviceDropsWhatIsNoLongerItsOwn() throws {
        let work = UUID.v7(), home = UUID.v7(), scoped = try Device("work", scope: Scope(areas: [work]))
        let first = try ServerStore(), purged = RecordRef(.todo, .v7()), kept = RecordRef(.todo, .v7())
        for id in [work, home] { try mac.store.perform(.create(["title": "A"]), on: RecordRef(.area, id)) }
        for ref in [todo, purged] { try mac.store.perform(.create(["title": "T", "state": "open", "area": .ref(work)]), on: ref) }
        try mac.sync(with: first)
        let backup = try first.backup()
        try scoped.sync(with: first)
        try scoped.store.perform(.create(["title": "Mine", "state": "open", "area": .ref(work)]), on: kept)
        try scoped.sync(with: first); try mac.sync(with: first)
        let server = try ServerStore(path: backup.path)
        try mac.sync(with: server)
        try mac.store.perform(.set(["area": .ref(home)]), on: todo)
        try mac.store.perform(.delete, on: purged); try mac.store.perform(.purge, on: purged)
        try mac.sync(with: server); try scoped.sync(with: server)
        #expect(try Set(scoped.store.records().map(\.ref)) == [RecordRef(.area, work), kept])
        #expect(try scoped.store.rejected().isEmpty && scoped.store.unconfirmedCount() == 0)
        #expect(try server.record(kept) != nil)
    }

    /// A pull from zero names nothing it doesn't give, however the device came to start again.
    @Test func startingAgainNamesNothingElse() throws {
        let work = UUID.v7(), first = try ServerStore()
        try mac.store.perform(.create(["title": "Work"]), on: RecordRef(.area, work))
        try mac.sync(with: first)
        let server = try ServerStore(path: first.backup().path)
        try mac.sync(with: server)
        try mac.store.perform(.create(["kind": "note", "body": "mine alone"]), on: note)
        try mac.sync(with: server)
        let pull = try server.pull(PullRequest(since: 0), as: .device(name: "work", scope: Scope(areas: [work])))
        #expect(pull.records.map(\.ref) == [RecordRef(.area, work)] && pull.hidden.isEmpty && (pull.purged ?? []).isEmpty)
    }

    /// What a device with part of the library deleted for good while offline stays gone, though the server never heard of the record.
    @Test func aScopedDevicesPurgeIsSentBack() throws {
        let work = UUID.v7(), scoped = try Device("work", scope: Scope(areas: [work])), first = try ServerStore()
        try mac.store.perform(.create(["title": "Work"]), on: RecordRef(.area, work))
        try mac.sync(with: first)
        let backup = try first.backup()
        try mac.store.perform(.create(["title": "T", "state": "open", "area": .ref(work)]), on: todo)
        try mac.sync(with: first); try scoped.sync(with: first)
        try scoped.store.perform(.delete, on: todo); try scoped.store.perform(.purge, on: todo)
        let server = try ServerStore(path: backup.path)
        try scoped.sync(with: server); try mac.sync(with: server); try scoped.sync(with: server)
        #expect(try server.record(todo)?.purged == true && mac.store.record(todo)?.purged != false)
        #expect(try scoped.store.rejected().map(\.reason) == [] && mac.store.rejected().map(\.reason) == [])
    }

    /// An edit the server had set aside wasn't in the texts others went on from, so it's set aside again, not written over.
    @Test(arguments: [true, false]) func whatWasSetAsideStaysToBeSeen(itsDeviceFirst: Bool) throws {
        let first = try ServerStore()
        try mac.store.perform(.create(["kind": "note", "body": "line\n"]), on: note)
        try mac.sync(with: first); try phone.sync(with: first)
        let backup = try first.backup()
        try mac.store.editNote(note, body: "theirs\n")
        try mac.sync(with: first)
        try phone.store.editNote(note, body: "mine\n")
        try phone.push(to: first)   // set aside, and not heard of yet
        #expect(try first.conflictCopies(of: note.id) == ["mine\n"])
        try mac.sync(with: first)
        try mac.store.editNote(note, body: "theirs\nmore\n")
        try mac.sync(with: first)
        let server = try ServerStore(path: backup.path)
        for d in itsDeviceFirst ? [phone, mac, phone] : [mac, phone, mac] { try d.sync(with: server) }
        let texts = try [body(server) ?? ""] + server.conflictCopies(of: note.id)
        #expect(texts.contains { $0.contains("mine") } && texts.contains { $0.contains("theirs\nmore") })
    }

    /// Undoing an agent's edit by its number mustn't undo the one that has that number now.
    @Test func aWaitingDecisionIsntAboutAnotherEdit() throws {
        let first = try ServerStore(), agent = Principal.agent(AgentPolicy(name: "scout", permissions: may("read.notes", "update.notes.yours", "update.notes.others", "create.notes", "update.notes.own", "delete.notes.own"), scope: .all), session: "s")
        func edit(_ server: ServerStore, _ text: String) throws {
            let was = try #require(try server.record(note)), clock = HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: 0, node: "scout")
            let op = Op(actor: .agent(agent: "scout", session: "s"), record: note, kind: .noteEdit(baseRevision: was.revision, body: text, baseBody: was.fields["body"]?.string), clock: clock)
            #expect(try server.push([op], as: agent)[op.id]?.seq != nil)
        }
        try mac.store.perform(.create(["kind": "note", "body": "a\n"]), on: note)
        try mac.sync(with: first)
        let backup = try first.backup()
        try edit(first, "a\nbad\n")
        try mac.sync(with: first)
        try mac.store.perform(.review(revision: 1, decision: .undo), on: note)
        let server = try ServerStore(path: backup.path)
        try edit(server, "a\ngood\n")
        try mac.sync(with: server)
        #expect(try body(server)?.contains("good") == true && mac.store.unconfirmedCount() == 0)
    }

    @Test func anAgentOnlyStartsAgain() throws {
        let first = try ServerStore()
        try mac.sync(with: first)
        let backup = try first.backup()
        try mac.store.perform(.create(["title": "Milk", "state": "open"]), on: todo)
        try mac.sync(with: first)
        var agent = Device(agent: "scout")
        try agent.sync(with: first)
        #expect(try agent.store.record(todo) != nil)
        let server = try ServerStore(path: backup.path)
        try agent.sync(with: server)
        #expect(try agent.store.record(todo) == nil && agent.store.unconfirmedCount() == 0 && server.allRecords().isEmpty)
        agent.principal = mac.principal
    }

    // MARK: Random histories

    /// Devices make random changes; a backup is taken along the way and the server restored from it later, perhaps twice.
    /// In the end everyone agrees, every field has the newest value anyone wrote, no line is lost or doubled, and what was
    /// deleted for good is gone.
    func run(seed: UInt64, devices count: Int, steps: Int) throws {
        var rng = Rng(state: seed)
        var server = try ServerStore(), backups: [URL] = [], restores = 0
        let devices = try (0..<count).map { try Device("d\($0)") }
        // One still runs 0.2.0, until the end.
        let old = seed % 4 == 1 ? "d0" : ""
        func before(_ d: Device) throws { do { try d.syncAsBefore(with: server) } catch PullError.updateRequired {} }
        var made: [Op] = [], lines: [(line: String, note: RecordRef)] = [], purged: Set<RecordRef> = [], n = 0
        for step in 0..<steps {
            let d = devices[Int.random(in: 0..<count, using: &rng)]
            d.wall.ms = UInt64(Int64(d.wall.ms) + Int64.random(in: -200...3_000, using: &rng))
            let all = try d.store.records().filter { !$0.purged }
            let todos = all.filter { $0.ref.type == .todo }.map(\.ref), notes = all.filter { $0.ref.type == .note }.map(\.ref), trash = all.filter(\.deleted).map(\.ref)
            n += 1
            func perform(_ kind: Op.Kind, _ ref: RecordRef) throws { made.append(try d.store.perform(kind, on: ref)) }
            switch Int.random(in: 0..<16, using: &rng) {
            case 0: try perform(.create(["title": .string("t\(n)"), "state": "open"]), RecordRef(.todo, .v7()))
            case 1, 2: if let ref = todos.randomElement(using: &rng) {
                try perform(.set([["title", "notes"].randomElement(using: &rng)!: .string("t\(n)"), "evening": .bool(Bool.random(using: &rng))]), ref)
            }
            case 3: if let ref = (todos + notes).randomElement(using: &rng) { try perform(.delete, ref) }
            case 4: if let ref = trash.randomElement(using: &rng) { try perform(.restore, ref) }
            case 5: if let ref = trash.randomElement(using: &rng), Bool.random(using: &rng) {
                try perform(.purge, ref)
                // Someone who hadn't heard may have put it back first, with only what they had of it.
                purged.insert(ref)
            }
            case 6: try perform(.create(["kind": "note", "body": "# Note\n\nfirst line\n"]), RecordRef(.note, .v7()))
            case 7...9: if let ref = notes.randomElement(using: &rng) {
                let line = "line \(d.name) \(n)"
                lines.append((line, ref))
                var text = TextMerge.lines(try d.store.record(ref)!.fields["body"]!.string!).map(String.init)
                text.insert(line + "\n", at: min(Int.random(in: 0...20, using: &rng), text.count))
                try d.store.editNote(ref, body: text.joined())
            }
            case 10 where d.name == old:
                do { try d.store.acknowledge(server.push(PushRequest(ops: d.store.pending()), as: d.principal).results) } catch PullError.updateRequired {}
            case 11...15 where d.name == old: try before(d)
            case 10: try d.store.acknowledge(server.push(d.store.nextPush(), as: d.principal).results)   // and closed before the answer mattered
            case 11 where step > steps / 4 && step < steps / 2: backups.append(try server.backup())
            default: try d.sync(with: server, page: Int.random(in: 1...20, using: &rng), batch: Int.random(in: 1...20, using: &rng))
            }
            if step == steps * 2 / 3 || (step == steps * 4 / 5 && seed % 3 == 0), let from = backups.randomElement(using: &rng) {
                let copy = from.appendingPathExtension("\(step)")
                try FileManager.default.copyItem(at: from, to: copy)
                server = try ServerStore(path: copy.path)
                restores += 1
            }
        }
        for _ in 0..<3 { for d in devices { try d.sync(with: server) } }
        guard restores > 0 else { return }

        let truth = try Dictionary(uniqueKeysWithValues: server.allRecords().map { ($0.ref, $0) })
        for d in devices {
            #expect(try d.agrees(with: server), "seed \(seed): \(d.name) differs")
            let refused = try d.store.rejected().map { "\($0.op.kind): \($0.reason)" }
            #expect(refused.isEmpty, "seed \(seed): \(d.name) was refused \(refused)")
        }
        // One deleted for good before it was ever sent leaves nothing.
        #expect(Set(made.map(\.record)).subtracting(purged).isSubset(of: truth.keys), "seed \(seed): something made is gone")
        for (ref, s) in truth where ref.type == .todo && !s.purged && !purged.contains(ref) {
            var newest: [String: (clock: HLC, value: Value)] = [:]
            for op in made where op.record == ref {
                let writes: Fields = switch op.kind {
                case .create(let f): f.merging([Schema.deleted: false]) { a, _ in a }
                case .set(let f): f
                case .delete: [Schema.deleted: true]
                case .restore: [Schema.deleted: false]
                default: [:]
                }
                for (k, v) in writes where op.clock > newest[k]?.clock ?? .zero { newest[k] = (op.clock, v) }
            }
            for (k, w) in newest { #expect((k == Schema.deleted ? .bool(s.deleted) : s.fields[k] ?? .null) == w.value, "seed \(seed): \(ref) \(k)") }
        }
        for (ref, s) in truth where ref.type == .note && !s.purged {
            let body = s.fields["body"]?.string ?? "", copies = try server.conflictCopies(of: ref.id).joined()
            for l in lines where l.note == ref && !purged.contains(ref) { #expect((body + copies).contains(l.line + "\n"), "seed \(seed): lost \(l.line)") }
            let own = TextMerge.lines(body).filter { $0.hasPrefix("line ") }
            #expect(own.count == Set(own).count, "seed \(seed): doubled lines in \(ref)")
        }
        // Whatever any device was told was deleted for good still is, on them all, and nothing of it is kept.
        for (ref, s) in truth where s.purged { #expect(try s.fields.isEmpty && server.appliedOps().filter { $0.record == ref }.allSatisfy { $0 == $0.redacted }) }
        for url in backups { try? FileManager.default.removeItem(at: url) }
    }

    /// `BUREAU_CONVERGENCE_RUNS=2000 swift test --filter randomHistoriesSurviveARestore` for longer.
    @Test func randomHistoriesSurviveARestore() async throws {
        let runs = histories(40)
        // The first few once doubled lines, after two restores.
        _ = try await together([425, 1594, 1611, 1625] + Array(0..<runs)) { try Self().run(seed: UInt64(77 + $0) &* 0x9E37_79B9_7F4A_7C15, devices: 2 + $0 % 3, steps: 150 + $0 % 4 * 60) }
    }
}
