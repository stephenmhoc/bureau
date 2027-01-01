import BureauCore
import Foundation
import GRDB
import Testing
@testable import BureauEngine

/// Keeping and undoing agents' changes, one at a time and a session at a time, and thinning out old revisions.
@Suite struct Reviews {
    let server = try! ServerStore()
    let mac = try! Device("mac")
    let policy = AgentPolicy(name: "scout", permissions: Set(Permission.allCases), scope: .all)
    /// Every clock an agent sends is later than the one before.
    let ticks = Wall()
    init() { mac.wall.ms = UInt64(Date().timeIntervalSince1970 * 1000); ticks.ms = 0 }
    let body = "# Plan\n\none\ntwo\nthree\nfour\nfive\n"

    func sync(_ d: Device) throws { try d.push(to: server); try d.pull(from: server) }

    @discardableResult
    func act(_ kind: Op.Kind, on ref: RecordRef, session: String = "s1", at now: Date = Date()) throws -> OpResult {
        ticks.ms += 1
        let op = Op(actor: .agent(agent: "scout", session: session), record: ref, kind: kind,
                    clock: HLC(millis: UInt64(now.timeIntervalSince1970 * 1000), counter: UInt32(ticks.ms), node: "agent"))
        return try #require(try server.push([op], as: .agent(policy, session: session), now: now)[op.id])
    }

    /// An agent changes one line of the note, as it is now.
    func change(_ note: RecordRef, _ old: String, _ new: String, session: String = "s1") throws {
        let now = try #require(try server.record(note)), text = try #require(now.fields["body"]?.string)
        _ = try act(.noteEdit(baseRevision: now.revision, body: text.replacingOccurrences(of: old, with: new)), on: note, session: session)
    }

    func note() throws -> RecordRef {
        let ref = RecordRef(.note, .v7())
        try mac.store.perform(.create(["kind": "note", "title": "Plan", "body": .string(body)]), on: ref)
        try sync(mac)
        return ref
    }

    func text(_ ref: RecordRef) throws -> String { try server.record(ref)?.fields["body"]?.string ?? "" }
    var me: Principal { mac.principal }
    func revisions(_ note: RecordRef) throws -> [Revision] { try server.revisions(RevisionsRequest(note: note.id), as: me).revisions }

    @Test func keepMarksAndUndoReverses() throws {
        let note = try note()
        try change(note, "two", "two, by scout")
        try change(note, "four", "four, by scout")
        try sync(mac)
        #expect(try mac.store.record(note)?.fields[Schema.unreviewed] == 2)
        #expect(try revisions(note).map(\.review) == [.unreviewed, .unreviewed, nil])

        try mac.store.perform(.review(revision: 2, decision: .keep), on: note)
        try mac.store.editNote(note, body: text(note) + "mine\n")
        try mac.store.perform(.review(revision: 1, decision: .undo), on: note)
        try sync(mac)
        let now = body.replacingOccurrences(of: "four", with: "four, by scout") + "mine\n"
        #expect(try text(note) == now && mac.store.record(note)?.fields["body"]?.string == now)
        #expect(try mac.store.record(note)?.fields[Schema.unreviewed] == nil)
        let all = try revisions(note)
        #expect(all.map(\.id) == [4, 3, 2, 1, 0] && all.map(\.review) == [nil, nil, .kept, .undone, nil])
        #expect(all[0].actor == .user(device: "mac"))
        // Again, from another device: nothing more happens.
        let phone = try Device("phone")
        try sync(phone)
        try phone.store.perform(.review(revision: 1, decision: .undo), on: note)
        try sync(phone)
        #expect(try text(note) == now && revisions(note).count == 5)
        #expect(try phone.store.record(note) == server.record(note))
    }

    @Test func aScopedDeviceCantUndoBackToWhatItMayNotSee() throws {
        let home = RecordRef(.area, .v7()), work = RecordRef(.area, .v7()), note = RecordRef(.note, .v7())
        try mac.store.perform(.create(["title": "Home"]), on: home)
        try mac.store.perform(.create(["title": "Work"]), on: work)
        try mac.store.perform(.create(["kind": "note", "body": "one\nprivate\nthree\n", "area": .ref(home.id)]), on: note)
        try sync(mac)
        try change(note, "private", "public")
        try mac.store.perform(.set(["area": .ref(work.id)]), on: note)
        try sync(mac)
        try change(note, "three", "THREE")
        try change(note, "one", "ONE")
        let laptop = Principal.device(name: "laptop", scope: Scope(areas: [work.id]))
        func review(_ rev: Int64, _ decision: Op.ReviewDecision) throws -> OpResult? {
            ticks.ms += 1
            let op = Op(actor: .user(device: "laptop"), record: note, kind: .review(revision: rev, decision: decision),
                        clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: UInt32(ticks.ms), node: "laptop"))
            return try server.push([op], as: laptop)[op.id]
        }
        #expect(try server.revisions(RevisionsRequest(note: note.id), as: laptop).revisions.map(\.id) == [3, 2])
        // The same answer as for one that was never there.
        #expect(try review(1, .undo) == review(99, .undo) && review(1, .keep) == review(99, .undo))
        // What it said when it came is known to the laptop, which was sent it then, though not who wrote that or when.
        #expect(try server.revision(RevisionRequest(note: note.id, id: 2), as: laptop).previous == "one\npublic\nthree\n")
        #expect(try review(2, .undo)?.seq != nil)
        #expect(try text(note) == "ONE\npublic\nthree\n")
        #expect(try review(3, .undo)?.seq != nil && text(note) == "one\npublic\nthree\n")
        let seen = try server.revisions(RevisionsRequest(note: note.id), as: laptop).revisions.map { try server.revision(RevisionRequest(note: note.id, id: $0.id), as: laptop) }
        #expect(!seen.contains { ($0.body + ($0.previous ?? "")).contains("private") })
    }

    @Test func undoingASessionTwiceUndoesOnce() throws {
        let note = try note()
        try change(note, "two", "TWO")
        // It also clashes with an edit of mine, so its version is set aside.
        try mac.store.editNote(note, body: body.replacingOccurrences(of: "four", with: "my four"))
        try sync(mac)
        try act(.noteEdit(baseRevision: 0, body: body.replacingOccurrences(of: "four", with: "its four")), on: note)
        try sync(mac)
        #expect(try mac.store.record(note)?.fields[Schema.conflicts] == 1)
        let phone = try Device("phone"), session = RecordRef.session("s1", of: "scout")
        phone.wall.ms = mac.wall.ms
        try sync(phone)
        for d in [mac, phone] { try d.store.perform(.undoSession("s1"), on: session) }
        try sync(mac)
        let once = try #require(try server.record(session)), after = try text(note)
        #expect(once.fields["undone"] == 1 && !after.contains("TWO") && after.contains("my four"))
        #expect(try server.record(note)?.fields[Schema.conflicts] == nil && server.record(note)?.fields[Schema.unreviewed] == nil)
        try sync(phone)
        #expect(try server.record(session)?.fields["undone"] == 1 && text(note) == after)
    }

    @Test func whatRefersToARecordIsFoundByAnIndex() throws {
        let plan = try server.db.read {
            try Row.fetchAll($0, sql: "EXPLAIN QUERY PLAN SELECT type, id FROM record WHERE \(ServerStore.refersTo)",
                             arguments: ServerStore.referenceArguments(RecordRef(.project, .v7()))).map { $0["detail"] as String }
        }
        #expect(ServerStore.referenceKeys.allSatisfy { key in plan.contains { $0.contains("record_\(key)") } } && !plan.contains { $0.hasPrefix("SCAN") }, "\(plan)")
    }

    @Test func aNotesRevisionsAreFoundByAnIndex() throws {
        let plan = try server.db.read {
            try Row.fetchAll($0, sql: "EXPLAIN QUERY PLAN SELECT COUNT(*) FROM revision WHERE note_id = 'x' AND kind = 'edit' AND review = 'unreviewed'")
                .map { $0["detail"] as String }.joined()
        }
        #expect(plan.contains("INDEX revision_waiting"))
    }

    @Test func anImageAnotherNoteShowsOutlivesItsOwn() throws {
        let a = try note(), b = try note(), image = RecordRef(.attachment, .v7()), alone = RecordRef(.attachment, .v7())
        for ref in [image, alone] {
            try mac.store.perform(.create(["owner": .string(a.description), "blob": testBlob, "key": testKey, "size": 3, "mime": "image/png"]), on: ref)
        }
        try sync(mac)
        try mac.store.editNote(b, body: body + "![](bureau://attachment/\(image.id.uuidString.lowercased()))\n")
        try mac.store.perform(.delete, on: a)
        try mac.store.perform(.purge, on: a)
        try sync(mac)
        #expect(try server.record(image)?.fields["owner"] == .string(b.description) && server.record(image)?.purged == false)
        #expect(try server.record(alone)?.purged == true)
        #expect(try mac.store.record(image)?.fields["key"] == testKey)
    }

    @Test func anUndoThatOverlapsChangesNothingAndKeepsTheOldText() throws {
        let note = try note()
        // Two places at once, one of which I then change: undoing only the other half would be a silent partial revert.
        let now = try #require(try server.record(note))
        try act(.noteEdit(baseRevision: now.revision, body: body.replacingOccurrences(of: "two", with: "TWO").replacingOccurrences(of: "four", with: "FOUR")), on: note)
        try sync(mac)
        try mac.store.editNote(note, body: text(note).replacingOccurrences(of: "TWO", with: "TWO and a half"))
        try sync(mac)
        let before = try text(note)
        for _ in 0..<2 { try mac.store.perform(.review(revision: 1, decision: .undo), on: note) }
        try sync(mac)
        #expect(try text(note) == before)
        let all = try revisions(note), copy = try #require(all.first)
        #expect(all.count == 4 && copy.kind == .conflict && copy.id < 0 && copy.review == .unreviewed)
        #expect(all.first { $0.id == 1 }?.review == .conflict)
        #expect(try server.revision(RevisionRequest(note: note.id, id: copy.id), as: me).body == body)
        #expect(try mac.store.record(note)?.fields[Schema.conflicts] == 1)
        // Dealt with by hand.
        try mac.store.perform(.review(revision: copy.id, decision: .keep), on: note)
        try sync(mac)
        #expect(try mac.store.record(note)?.fields[Schema.conflicts] == nil && text(note) == before)
    }

    @Test func onlyAgentsChangesAndOnlyByMe() throws {
        let note = try note()
        try change(note, "two", "2")
        try sync(mac)
        for id in [Int64(0), 7, -3, .min, .max] {
            try mac.store.perform(.review(revision: id, decision: .undo), on: note)
        }
        try sync(mac)
        #expect(try mac.store.rejected().count == 5 && text(note).contains("2\n"))
        guard case .rejected("forbidden", _) = try act(.review(revision: 1, decision: .keep), on: note) else { Issue.record("an agent reviewed itself"); return }
        guard case .rejected("forbidden", _) = try act(.undoSession("s1"), on: .session("s1", of: "scout")) else { Issue.record("an agent undid a session"); return }
    }

    @Test func undoingASessionLeavesWhatIsMine() throws {
        let note = try note(), task = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Call", "state": "open", "assignee": "scout"]), on: task)
        try sync(mac)

        let plain = RecordRef(.todo, .v7()), added = RecordRef(.todo, .v7()), other = RecordRef(.todo, .v7()), written = RecordRef(.note, .v7())
        try act(.create(["title": "A", "state": "suggested"]), on: plain)
        try act(.create(["title": "B", "state": "suggested"]), on: added)
        try act(.create(["title": "C", "state": "suggested"]), on: other, session: "s2")
        try act(.create(["kind": "note", "title": "Findings", "body": "found\n"]), on: written)
        try act(.set(["title": "Call them", "notes": "at noon"]), on: task)
        try act(.set(["title": "Call them today"]), on: task)
        try change(note, "two", "TWO")
        try change(note, "three", "THREE")
        try change(note, "five", "FIVE")
        try sync(mac)
        try mac.store.perform(.set(["state": "open"]), on: added)
        try mac.store.perform(.set(["notes": "at one"]), on: task)
        try mac.store.perform(.review(revision: 2, decision: .keep), on: note)
        try sync(mac)

        let session = RecordRef.session("s1", of: "scout")
        #expect(try mac.store.record(session)?.fields["agent"] == "scout")
        try mac.store.perform(.undoSession("s1"), on: session)
        try sync(mac)
        func now(_ ref: RecordRef) throws -> RecordState { try #require(try mac.store.record(ref)) }
        #expect(try now(plain).deleted && now(written).deleted && !now(added).deleted && !now(other).deleted)
        #expect(try now(task).fields["title"] == "Call" && now(task).fields["notes"] == "at one")
        #expect(try text(note) == body.replacingOccurrences(of: "three", with: "THREE"))
        let record = try now(session)
        #expect(record.fields["undone"] == 6 && record.fields["undoneAt"] != nil)
        guard case .array(let skipped)? = record.fields["skipped"] else { Issue.record("nothing skipped"); return }
        #expect(Set(skipped.compactMap(\.string)) == ["\(note) kept", "\(task) changed since", "\(added) changed since"])
        #expect(try mac.store.unconfirmedCount() == 0 && mac.store.rejected().isEmpty)

        // The same again does nothing and the record still says what was undone; the wrong session's name is refused.
        let seq = try server.currentSeq()
        try mac.store.perform(.undoSession("s1"), on: session)
        try sync(mac)
        #expect(try now(session).fields["undone"] == 6 && server.currentSeq() == seq + 1)
        try mac.store.perform(.undoSession("s2"), on: session)
        try sync(mac)
        #expect(try mac.store.rejected().count == 1 && !now(other).deleted)
    }

    @Test func aRepeatedSuggestionIsTheFirstOne() throws {
        let first = RecordRef(.todo, .v7()), now = Date(), fields: Fields = ["title": "Buy milk", "state": "suggested"]
        try act(.create(fields), on: first, at: now)
        #expect(try act(.create(fields), on: RecordRef(.todo, .v7()), at: now + 599) == .rejected(code: "duplicate", reason: "duplicate of \(first.id.uuidString.lowercased())"))
        guard case .applied = try act(.create(fields), on: RecordRef(.todo, .v7()), session: "s2", at: now + 5),
              case .applied = try act(.create(["title": "Buy oats", "state": "suggested"]), on: RecordRef(.todo, .v7()), at: now + 5),
              case .applied = try act(.create(fields), on: RecordRef(.todo, .v7()), at: now + 601) else { Issue.record("refused something else"); return }
    }

    @Test func revisionsFollowScopeAndPage() throws {
        let work = UUID.v7(), home = UUID.v7(), note = RecordRef(.note, .v7())
        for (id, t) in [(work, "Work"), (home, "Home")] { try mac.store.perform(.create(["title": .string(t)]), on: RecordRef(.area, id)) }
        try mac.store.perform(.create(["kind": "note", "body": "secret\n", "area": .ref(home)]), on: note)
        try sync(mac)
        try mac.store.editNote(note, body: "public\n"); try sync(mac)
        let nosy = Principal.device(name: "work", scope: Scope(areas: [work]))
        #expect(throws: OpError.outOfScope) { try server.revisions(RevisionsRequest(note: note.id), as: nosy) }
        #expect(throws: OpError.outOfScope) { try server.revision(RevisionRequest(note: note.id, id: 0), as: nosy) }
        #expect(throws: OpError.outOfScope) {
            try server.revisions(RevisionsRequest(note: note.id), as: .agent(AgentPolicy(name: "a", permissions: may("read.todos"), scope: .all), session: "s"))
        }
        try mac.store.perform(.set(["area": .ref(work)]), on: note); try sync(mac)
        try mac.store.editNote(note, body: "public\nmore\n"); try sync(mac)
        try mac.store.editNote(note, body: "public\nmore\nstill\n"); try sync(mac)
        // What it said while it was somewhere private stays there.
        #expect(try server.revisions(RevisionsRequest(note: note.id), as: nosy).revisions.map(\.id) == [3, 2])
        #expect(throws: OpError.outOfScope) { try server.revision(RevisionRequest(note: note.id, id: 0), as: nosy) }
        #expect(try server.revision(RevisionRequest(note: note.id, id: 2), as: nosy).previous == "public\n")
        #expect(try server.revision(RevisionRequest(note: note.id, id: 3), as: nosy).previous == "public\nmore\n")
        // In pages.
        var ids: [Int64] = [], from: Int64?
        repeat {
            let page = try server.revisions(RevisionsRequest(note: note.id, before: from, limit: 3), as: me)
            ids += page.revisions.map(\.id); from = page.next
        } while from != nil
        #expect(ids == [3, 2, 1, 0])
    }

    /// The text just before what a scoped device can see may have been thinned out, and what's left before it is older.
    @Test func thinnedOutHistoryShowsNothingOlder() throws {
        let start = Date(timeIntervalSince1970: 1_790_000_000 - 1_790_000_000.truncatingRemainder(dividingBy: 86_400))
        let home = UUID.v7(), work = UUID.v7(), note = RecordRef(.note, .v7())
        func push(_ ref: RecordRef, _ kind: Op.Kind, _ seconds: Double) throws {
            let at = start + seconds
            let op = Op(actor: .user(device: "mac"), record: ref, kind: kind, clock: HLC(millis: UInt64(at.timeIntervalSince1970 * 1000), counter: 0, node: "mac"))
            #expect(try server.push([op], as: me, now: at)[op.id]?.seq != nil)
        }
        for id in [home, work] { try push(RecordRef(.area, id), .create(["title": "A"]), 1) }
        try push(note, .create(["kind": "note", "body": "private\n", "area": .ref(home)]), 2)
        try push(note, .noteEdit(baseRevision: 0, body: "public\n", baseBody: "private\n"), 3)
        try push(note, .set(["area": .ref(work)]), 4)
        try push(note, .noteEdit(baseRevision: 1, body: "public\nmore\n", baseBody: "public\n"), 5)
        try push(note, .noteEdit(baseRevision: 2, body: "public\nmore\nyet\n", baseBody: "public\nmore\n"), 6)
        let laptop = Principal.device(name: "laptop", scope: Scope(areas: [work]))
        #expect(try server.revision(RevisionRequest(note: note.id, id: 2), as: laptop).previous == "public\n")
        try server.compactRevisions(now: start + 2 * 86_400)
        #expect(try server.revisions(RevisionsRequest(note: note.id), as: me).revisions.map(\.id) == [3, 0])
        #expect(try server.revision(RevisionRequest(note: note.id, id: 3), as: laptop).previous == nil)
    }

    @Test func myOldRevisionsAreThinnedOut() throws {
        let start = Date(timeIntervalSince1970: 1_790_000_000 - 1_790_000_000.truncatingRemainder(dividingBy: 86_400)), note = RecordRef(.note, .v7())
        let actor = Actor.user(device: "mac")
        func push(_ kind: Op.Kind, _ at: Date) throws {
            let op = Op(actor: actor, record: note, kind: kind, clock: HLC(millis: UInt64(at.timeIntervalSince1970 * 1000), counter: 0, node: "mac"))
            guard case .applied = try server.push([op], as: me, now: at)[op.id] else { Issue.record("refused"); return }
        }
        try push(.create(["kind": "note", "body": "0\n"]), start)
        // Every 10 minutes for three hours, with an agent's edit in the second.
        for i in 1...18 {
            let at = start + Double(i) * 600
            let was = try text(note)
            if i == 9 { try act(.noteEdit(baseRevision: 8, body: was + "agent\n"), on: note, at: at) } else {
                try push(.noteEdit(baseRevision: Int64(i - 1), body: was + "\(i)\n", baseBody: was), at)
            }
        }
        #expect(try server.compactRevisions(now: start + 80_000) == 0, "nothing in the first day")
        try server.compactRevisions(now: start + 2 * 86_400)
        // The first; each hour's last (5, 11, 17); the agent's 9 and the 8 it changed; the latest.
        #expect(try revisions(note).map(\.id) == [18, 17, 11, 9, 8, 5, 0])
        let latest = try text(note)
        try server.compactRevisions(now: start + 40 * 86_400)
        #expect(try revisions(note).map(\.id) == [18, 9, 8, 0])
        #expect(try server.compactRevisions(now: start + 40 * 86_400) == 0)
        // Undoing the agent's edit still works, and nothing thinned out is left in the log.
        #expect(try text(note) == latest)
        let log = try server.appliedOps()
        #expect(log.filter { if case .noteEdit(_, "", nil) = $0.kind { true } else { false } }.count == 15)
        try push(.review(revision: 9, decision: .undo), start + 41 * 86_400)
        #expect(try text(note) == latest.replacingOccurrences(of: "agent\n", with: ""))
    }

    /// A server that ran the version before images and reviews.
    @Test func anOlderDatabaseIsBroughtUpToDate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bureau-old-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("bureau.sqlite").path, note = UUID.v7().uuidString
        do {
            let db = try DatabaseQueue(path: path)
            try ServerStore.migrator.migrate(db, upTo: "v1")
            try db.write { db in
                for (rev, kind, actor) in [(0, "edit", "user/mac"), (1, "edit", "agent/scout/s"), (nil, "conflict", "user/mac")] as [(Int?, String, String)] {
                    try db.execute(sql: "INSERT INTO revision (note_id, rev, kind, body, actor, seq) VALUES (?, ?, ?, 'x', ?, 1)", arguments: [note, rev, kind, actor])
                }
            }
        }
        let store = try ServerStore(path: path)
        let reviews = try store.db.read { try Row.fetchAll($0, sql: "SELECT review FROM revision ORDER BY id").map { $0["review"] as String? } }
        #expect(reviews == [nil, "unreviewed", "unreviewed"])
        #expect(try store.blobBytes() == 0)
    }
}
