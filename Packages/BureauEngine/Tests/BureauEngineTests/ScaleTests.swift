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
}
