import BureauCore
import Foundation
import GRDB
import Testing
@testable import BureauEngine

/// How the server's slower queries do with 10,000 notes and 10,000 to-dos. Prints; run it with
/// `BUREAU_MEASURE=1 swift test -c release -Xswiftc -enable-testing --filter Scale`, which takes about half a minute.
/// `BUREAU_MEASURE=<path>` also leaves the database there, to start a server on.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BUREAU_MEASURE"] != nil), .serialized)
struct Scale {
    @Test func tenThousandNotesAndTodos() throws {
        let path = ProcessInfo.processInfo.environment["BUREAU_MEASURE"].flatMap { $0.contains("/") ? $0 : nil }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("measure-\(UUID().uuidString).sqlite").path
        let keep = path == ProcessInfo.processInfo.environment["BUREAU_MEASURE"]
        defer { if !keep { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + end) } } }
        let store = try ServerStore(path: path), me = Principal.device(name: "mac", scope: .all), clock = ContinuousClock()
        var hlc = HybridClock(node: "mac")
        func op(_ kind: Op.Kind, _ ref: RecordRef, by actor: Actor = .user(device: "mac")) -> Op { Op(actor: actor, record: ref, kind: kind, clock: hlc.now()) }
        func time(_ what: String, _ body: () throws -> Void) rethrows {
            let took = try clock.measure(body)
            print("SCALE \(what): \((Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18).formatted(.number.precision(.fractionLength(4)))) s")
        }
        let areas = (0..<10).map { _ in RecordRef(.area, .v7()) }, projects = (0..<200).map { _ in RecordRef(.project, .v7()) }
        let words = ["plan", "garden", "invoice", "server", "review", "travel", "letter", "budget", "kitchen", "release"]
        var ops = areas.enumerated().map { op(.create(["title": .string("Area \($0)")]), $1) }
        ops += projects.enumerated().map { op(.create(["title": .string("Project \($0)"), "area": .ref(areas[$0 % 10].id)]), $1) }
        let notes = (0..<10_000).map { _ in RecordRef(.note, .v7()) }, todos = (0..<10_000).map { _ in RecordRef(.todo, .v7()) }
        for (i, n) in notes.enumerated() {
            let body = (0..<40).map { "\(words[(i + $0) % 10]) \(words[(i * 7 + $0) % 10]) line \($0) of note \(i)" }.joined(separator: "\n")
            ops.append(op(.create(["kind": "note", "title": .string("Note \(i)"), "body": .string(body), "project": .ref(projects[i % 200].id)]), n))
        }
        for (i, t) in todos.enumerated() {
            ops.append(op(.create(["title": .string("\(words[i % 10]) to-do \(i)"), "state": i % 3 == 0 ? "completed" : "open", "when": "anytime", "project": .ref(projects[i % 200].id)]), t))
        }
        try time("seeding 20,210 records") {
            for start in stride(from: 0, to: ops.count, by: 500) {
                let results = try store.push(Array(ops[start..<min(start + 500, ops.count)]), as: me)
                try #require(results.values.allSatisfy { $0.seq != nil })
            }
        }
        func push(_ op: Op, as principal: Principal? = nil) throws { let r = try store.push([op], as: principal ?? me); #expect(r[op.id]?.seq != nil) }
        for (name, scope) in [("everything", Scope.all), ("one area", Scope(areas: [areas[0].id]))] {
            try time("full pull, \(name)") {
                var since: Int64 = 0, more = true
                while more { let page = try store.pull(PullRequest(since: since, limit: 500), as: .device(name: "mac", scope: scope)); (since, more) = (page.cursor, page.more) }
            }
        }
        try time("rename a to-do") { try push(op(.set(["title": "renamed"]), todos[1])) }
        try time("delete a to-do") { try push(op(.delete, todos[2])) }
        try time("create a to-do") { try push(op(.create(["title": "x", "state": "open"]), RecordRef(.todo, .v7()))) }
        try time("move a to-do") { try push(op(.set(["project": .ref(projects[5].id)]), todos[3])) }
        try time("move a project with 100 in it") { try push(op(.set(["area": .ref(areas[3].id)]), projects[1])) }
        try time("empty the Trash of 50") {
            try push50(todos[100..<150].map { op(.delete, $0) })
            try push50(todos[100..<150].map { op(.purge, $0) })
        }
        func push50(_ ops: [Op]) throws { let r = try store.push(ops, as: me); #expect(r.values.allSatisfy { $0.seq != nil }) }
        let agent = Principal.agent(AgentPolicy(name: "scout", permissions: Set(Permission.allCases), scope: .all, limits: AgentLimits(suggestions: 1000, needsYou: 1000)), session: "s")
        let scout = Actor.agent(agent: "scout", session: "s")
        try time("50 suggestions, one push each") {
            for i in 0..<50 { try push(op(.create(["title": .string("s\(i)"), "state": "suggested"]), RecordRef(.todo, .v7()), by: scout), as: agent) }
        }
        try time("undo that session") { try push(op(.undoSession("s"), .session("s", of: "scout"))) }
        try time("Nightly check") { _ = try store.noteMissedNightly(since: .distantPast, now: Date().addingTimeInterval(86_400)) }
        try time("compact revisions") { _ = try store.compactRevisions(now: Date().addingTimeInterval(90 * 86_400)) }
        try time("sweep blobs") { _ = try store.sweepBlobs(files: { [:] }, now: Date()) { _ in } }
    }

    /// The daily jobs with 10,000 notes, 50,000 revisions and 2,000 images: how long anything else has to wait for the
    /// database meanwhile.
    @Test func dailyJobsLetOthersIn() async throws {
        let store = try ServerStore(path: FileManager.default.temporaryDirectory.appendingPathComponent("jobs-\(UUID().uuidString).sqlite").path)
        let me = Principal.device(name: "mac", scope: .all), start = Date(timeIntervalSince1970: 1_790_000_000), day = 86_400.0
        var hlc = HybridClock(node: "mac", wallClock: { UInt64(1_790_000_000_000) })
        func push(_ ops: [Op], at: Date) throws { for i in stride(from: 0, to: ops.count, by: 500) { _ = try store.push(Array(ops[i..<min(i + 500, ops.count)]), as: me, now: at) } }
        func op(_ kind: Op.Kind, _ ref: RecordRef) -> Op { Op(actor: .user(device: "mac"), record: ref, kind: kind, clock: hlc.now()) }
        let notes = (0..<10_000).map { _ in RecordRef(.note, .v7()) }, images = (0..<2_000).map { _ in RecordRef(.attachment, .v7()) }
        func blob(_ i: Int) -> String { String(repeating: "0", count: 58) + String(format: "%06x", i) }
        func body(_ i: Int, _ rev: Int) -> String {
            (0..<40).map { "a line of ordinary words, number \($0) of note \(i)" }.joined(separator: "\n") + "\nversion \(rev)\n" + (i < 2_000 && rev < 4 ? "![](\(AttachmentLink.url(images[i].id)))\n" : "")
        }
        try push(notes.enumerated().map { op(.create(["kind": "note", "body": .string(body($0, 0))]), $1) }, at: start)
        try push(images.enumerated().map { op(.create(["owner": .string(notes[$0].description), "blob": .string(blob($0)), "key": testKey, "size": 3, "mime": "image/png"]), $1) }, at: start)
        for rev in 1...4 {
            try push(notes.enumerated().map { op(.noteEdit(baseRevision: Int64(rev - 1), body: body($0, rev), baseBody: body($0, rev - 1)), $1) }, at: start.addingTimeInterval(Double(rev) * 60))
        }
        let files = Dictionary(uniqueKeysWithValues: (0..<2_000).map { (blob($0), 64) })
        @Sendable func readOnce() throws -> Duration { try ContinuousClock().measure { _ = try store.currentSeq() } }
        /// Runs a job while something else reads over and over, and says how long the job took and the longest wait.
        func measure(_ what: String, _ job: @escaping @Sendable () throws -> Void) async throws {
            let running: Task<Duration, any Error> = Task.detached {
                let clock = ContinuousClock(), start = clock.now
                try job()
                return clock.now - start
            }
            let isDone = Flag()
            let waits = Task.detached { () -> Duration in
                var longest = Duration.zero
                while !isDone.value { longest = max(longest, try readOnce()); try await Task.sleep(for: .milliseconds(1)) }
                return longest
            }
            let took = try await running.result.get()
            isDone.value = true
            let longest = try await waits.value
            print("SCALE \(what): took \(took), longest wait \(longest)")
        }
        let deleting = notes[0..<200].map { op(.delete, $0) }, purging = notes[0..<200].map { op(.purge, $0) }
        try await measure("first sweep") { _ = try store.sweepBlobs(files: { files }, now: start.addingTimeInterval(day)) { _ in } }
        try await measure("an ordinary sweep") { _ = try store.sweepBlobs(files: { files }, now: start.addingTimeInterval(2 * day)) { _ in } }
        try await measure("compacting 50,000 revisions") { _ = try store.compactRevisions(now: start.addingTimeInterval(3 * day)) }
        try await measure("compacting again") { _ = try store.compactRevisions(now: start.addingTimeInterval(4 * day)) }
        try push(deleting, at: start.addingTimeInterval(4 * day))
        try await measure("emptying the Trash of 200 notes with images") { _ = try store.push(purging, as: me, now: start.addingTimeInterval(4 * day)) }
        try await measure("the sweep after") { _ = try store.sweepBlobs(files: { files }, now: start.addingTimeInterval(5 * day)) { _ in } }
        try await measure("deleting 200 blobs") { _ = try store.sweepBlobs(files: { files }, now: start.addingTimeInterval(40 * day)) { _ in } }
        // One note with many versions, as when it's been typed in for a month.
        let long = RecordRef(.note, .v7()), text = String(repeating: "a line of words\n", count: 3_000)
        try push([op(.create(["kind": "note", "body": .string(text)]), long)], at: start)
        for rev in 1...300 { try push([op(.noteEdit(baseRevision: Int64(rev - 1), body: text + "\(rev)\n", baseBody: text + (rev == 1 ? "" : "\(rev - 1)\n")), long)], at: start.addingTimeInterval(Double(rev * 10))) }
        let next = (0..<50).map { op(.noteEdit(baseRevision: Int64(300 + $0), body: text + "\(301 + $0)\n", baseBody: text + "\(300 + $0)\n"), long) }
        let times = try next.map { edit in try ContinuousClock().measure { _ = try store.push([edit], as: me, now: start.addingTimeInterval(4000)) } }.sorted()
        print("SCALE an edit of a 48 KB note with 300 versions: median \(times[25]), slowest \(times[49])")
        try await measure("compacting that") { _ = try store.compactRevisions(now: start.addingTimeInterval(3 * day)) }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var value: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue } } }
}
