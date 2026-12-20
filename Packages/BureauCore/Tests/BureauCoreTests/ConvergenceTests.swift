import Foundation
import Testing
@testable import BureauCore

/// An in-memory server and devices that share the reducer, to check that random edits on several devices,
/// synced in random order, always converge. BureauEngine runs the same checks against SQLite.
@Suite struct Convergence {
    struct Rng: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return state
        }
    }

    final class Server {
        var records: [RecordRef: RecordState] = [:]
        var bodies: [RecordRef: [Int64: String]] = [:]
        var conflictCopies: [RecordRef: [String]] = [:]
        var results: [UUID: OpResult] = [:]
        var applied: [Op] = []
        var seq: Int64 = 0
        /// Note edits that arrived on an older revision and had to be merged.
        var stale = 0
        var deletedAtEnd = 0
        /// Purges that took effect, and ops that arrived for a record already purged.
        var purges = 0
        /// Conflict copies ever kept, including those of notes purged since.
        var conflictsMade = 0
        var lateForPurged = 0

        func push(_ ops: [Op]) -> [UUID: OpResult] {
            var out: [UUID: OpResult] = [:]
            for op in ops { out[op.id] = results[op.id] ?? apply(op) }
            return out
        }

        func apply(_ op: Op) -> OpResult {
            let result: OpResult
            do {
                let existed = records[op.record] != nil
                var outcome = try Reducer.reduce(op, records[op.record]) { self.bodies[op.record]?[$0] }
                if let old = records[op.record], old.purged {
                    // Nothing writes to a purged record again, whatever its clock.
                    lateForPurged += 1
                    #expect(outcome.state == old && !outcome.changed, "\(op.record) changed after it was purged")
                }
                if case .purge = op.kind, outcome.changed {
                    purges += 1
                    bodies[op.record] = nil
                    conflictCopies[op.record] = nil
                }
                seq += 1
                if case .create(let f) = op.kind, !existed, op.record.type == .note {
                    bodies[op.record, default: [:]][0] = f[Schema.body]?.string ?? ""
                }
                if case .noteEdit(let base, let incoming, _) = op.kind {
                    if let r = records[op.record], base != r.revision { stale += 1 }
                    if outcome.before[Schema.body] != nil {
                        let rev = outcome.state.revision + 1
                        outcome.state.fields[Schema.revision] = .int(rev)
                        bodies[op.record, default: [:]][rev] = outcome.state.fields[Schema.body]?.string ?? ""
                    }
                    if outcome.conflicts > 0 {
                        conflictCopies[op.record, default: []].append(incoming)
                        conflictsMade += 1
                    }
                }
                outcome.state.seq = seq
                records[op.record] = outcome.state
                applied.append(op)
                if outcome.conflicts > 0 { result = .merged(seq: seq, conflicts: outcome.conflicts) }
                else { result = outcome.changed ? .applied(seq: seq) : .superseded(seq: seq) }
            } catch {
                result = .rejected(code: error.code, reason: error.description)
            }
            results[op.id] = result
            return result
        }

        func pull(since: Int64) -> PullResponse {
            PullResponse(records: records.values.filter { $0.seq > since }.sorted { $0.seq < $1.seq }, cursor: seq, more: false)
        }
    }

    final class Device {
        let name: String
        var clock: HybridClock
        var snapshot: [RecordRef: RecordState] = [:]
        var pending: [Op] = []
        var cursor: Int64 = 0

        init(_ name: String, time: @escaping @Sendable () -> UInt64) {
            self.name = name
            clock = HybridClock(node: name, wallClock: time)
        }

        var actor: Actor { .user(device: name) }

        /// What the device shows: the server's records with its own pending ops replayed on top.
        var view: [RecordRef: RecordState] {
            var v = snapshot
            for op in pending {
                if let out = try? Reducer.reduce(op, v[op.record], bodyAt: { _ in nil }) { v[op.record] = out.state }
            }
            return v
        }

        func make(_ ref: RecordRef, _ kind: Op.Kind) {
            pending.append(Op(actor: actor, record: ref, kind: kind, clock: clock.now()))
        }

        /// Edits a note body. Pending edits to the same note collapse into one, rebased on the current server body.
        func editBody(_ ref: RecordRef, _ change: (String) -> String) {
            guard let current = view[ref]?.fields[Schema.body]?.string else { return }
            // An unsent edit to this note keeps its base; otherwise the base is what the person sees now.
            var base = (snapshot[ref]?.revision ?? 0, current)
            for op in pending where op.record == ref {
                if case .noteEdit(let r, _, let b?) = op.kind { base = (r, b) }
            }
            pending.removeAll { if case .noteEdit = $0.kind { $0.record == ref } else { false } }
            make(ref, .noteEdit(baseRevision: base.0, body: change(current), baseBody: base.1))
        }

        func sync(with server: Server) {
            let results = server.push(pending)
            for (_, r) in results { if case .rejected(let code, let reason) = r { Issue.record("\(name): \(code) \(reason)") } }
            pending.removeAll { results[$0.id] != nil }
            let pulled = server.pull(since: cursor)
            for r in pulled.records {
                snapshot[r.ref] = r
                for c in r.clocks.values { clock.observe(c) }
            }
            cursor = pulled.cursor
        }
    }

    func run(seed: UInt64, devices count: Int, steps: Int) {
        var rng = Rng(state: seed)
        // Each device's wall clock drifts by up to a few seconds, and sometimes runs backwards.
        final class Time: @unchecked Sendable { var ms: [UInt64]; init(ms: [UInt64]) { self.ms = ms } }
        let time = Time(ms: Array(repeating: 1_700_000_000_000, count: count))
        let server = Server()
        let devices = (0..<count).map { i in Device("d\(i)", time: { time.ms[i] }) }
        var tokens: [(token: String, note: RecordRef)] = []
        var tokenCount = 0

        for _ in 0..<steps {
            let i = Int.random(in: 0..<count, using: &rng)
            let d = devices[i]
            time.ms[i] = UInt64(Int64(time.ms[i]) + Int64.random(in: -200...3_000, using: &rng))
            let view = d.view
            let todos = view.keys.filter { $0.type == .todo && view[$0]?.purged == false }.sorted { $0.id.uuidString < $1.id.uuidString }
            let notes = view.keys.filter { $0.type == .note && view[$0]?.purged == false }.sorted { $0.id.uuidString < $1.id.uuidString }

            let trashed = view.values.filter { $0.deleted && !$0.purged }.map(\.ref).sorted { $0.id.uuidString < $1.id.uuidString }

            switch Int.random(in: 0..<12, using: &rng) {
            case 0:
                d.make(RecordRef(.todo, .v7()), .create(["title": .string("t\(tokenCount)"), "state": "open"]))
                tokenCount += 1
            case 1 where !todos.isEmpty:
                let ref = todos.randomElement(using: &rng)!
                let field = ["title", "when", "state", "evening"].randomElement(using: &rng)!
                let value: Value = switch field {
                case "title": .string("t\(Int.random(in: 0..<1000, using: &rng))")
                case "when": ["2026-12-21", "someday", "anytime", .null].randomElement(using: &rng)!
                case "state": ["open", "completed", "canceled"].randomElement(using: &rng)!
                default: .bool(Bool.random(using: &rng))
                }
                d.make(ref, .set([field: value]))
            case 2 where !todos.isEmpty:
                d.make(todos.randomElement(using: &rng)!, Bool.random(using: &rng) ? .delete : .restore)
            case 3:
                d.make(RecordRef(.note, .v7()), .create(["kind": "note", "body": "# Note\n\nfirst line\n"]))
            case 4...6 where !notes.isEmpty:
                let ref = notes.randomElement(using: &rng)!
                let token = "line \(d.name) \(tokenCount)"
                tokenCount += 1
                tokens.append((token, ref))
                let at = Int.random(in: 0...20, using: &rng)
                d.editBody(ref) { body in
                    var lines = TextMerge.lines(body).map(String.init)
                    lines.insert(token + "\n", at: min(at, lines.count))
                    return lines.joined()
                }
            case 7 where !notes.isEmpty:
                d.make(notes.randomElement(using: &rng)!, .delete)
            case 8 where !notes.isEmpty:
                // Rewrite the shared first line, which other devices rewrite too: this is how real conflicts happen.
                let stamp = "first line, edited by \(d.name) \(tokenCount)\n"
                tokenCount += 1
                d.editBody(notes.randomElement(using: &rng)!) { body in
                    TextMerge.lines(body).map { $0.hasPrefix("first line") ? stamp : String($0) }.joined()
                }
            case 9 where !trashed.isEmpty:
                // Empty the Trash of one thing, which other devices may still be editing or restoring. Mostly to-dos:
                // notes are purged a quarter of the time, so enough of them live on to be edited in two places at once.
                let pool = Int.random(in: 0..<4, using: &rng) == 0 ? trashed : trashed.filter { $0.type == .todo }
                if let ref = pool.randomElement(using: &rng) { d.make(ref, .purge) }
            default:
                d.sync(with: server)
            }
        }

        // Everyone syncs twice: the first round pushes, the second pulls what the others pushed.
        for _ in 0..<2 { for d in devices { d.sync(with: server) } }

        for d in devices {
            #expect(d.pending.isEmpty)
            #expect(d.view.count == server.records.count, "\(d.name) has \(d.view.count) records, server \(server.records.count)")
            for (ref, s) in server.records {
                #expect(d.view[ref]?.fields == s.fields, "\(d.name) differs on \(ref)")
                #expect(d.view[ref]?.deleted == s.deleted, "\(d.name) deletion differs on \(ref)")
            }
        }

        // A purged record keeps nothing, everywhere, and stays purged.
        let purged = Set(server.records.values.filter(\.purged).map(\.ref))
        for ref in purged {
            let s = server.records[ref]!
            #expect(s.fields.isEmpty && s.deleted && s.clocks.keys.allSatisfy { $0.hasPrefix("_") }, "\(ref) kept content")
            #expect(server.bodies[ref] == nil && server.conflictCopies[ref] == nil)
            for d in devices { #expect(d.view[ref]?.purged == true, "\(d.name) brought back \(ref)") }
        }

        // Every to-do field holds the value of the write with the highest clock.
        for (ref, state) in server.records where ref.type == .todo && !purged.contains(ref) {
            var winners: [String: (HLC, Value)] = [:]
            for op in server.applied where op.record == ref {
                let writes: Fields = switch op.kind {
                case .create(let f): f.merging([Schema.deleted: false]) { a, _ in a }
                case .set(let f): f
                case .delete: [Schema.deleted: true]
                case .restore: [Schema.deleted: false]
                default: [:]
                }
                for (k, v) in writes where op.clock > (winners[k]?.0 ?? .zero) { winners[k] = (op.clock, v) }
            }
            for (k, (_, v)) in winners {
                let actual: Value = k == Schema.deleted ? .bool(state.deleted) : state.fields[k] ?? .null
                #expect(actual == v, "\(ref) \(k): expected \(v), got \(actual)")
            }
        }

        // No line anyone typed is lost: it is in the note, or in a kept conflict copy.
        let allText = server.records.values.compactMap { $0.fields[Schema.body]?.string }.joined()
            + server.conflictCopies.values.flatMap { $0 }.joined()
        for (token, note) in tokens where !purged.contains(note) { #expect(allText.contains(token + "\n"), "lost \(token)") }

        // The run must actually have exercised concurrent edits.
        #expect(server.stale > 0)
        #expect(server.conflictsMade > 0)
        #expect(tokens.count > 20)
        #expect(server.purges > 0)
        #expect(server.records.values.contains { $0.deleted && !$0.purged })
        print("seed \(seed): \(server.records.count) records, \(tokens.count) lines typed, \(server.stale) stale edits merged, \(server.conflictCopies.values.map(\.count).reduce(0, +)) conflict copies, \(server.purges) purged, \(server.lateForPurged) late ops on purged records")
    }

    @Test(arguments: [UInt64(1), 2, 3, 4, 5, 6, 7, 8])
    func randomHistoriesConverge(seed: UInt64) {
        run(seed: seed &* 0x9E37_79B9_7F4A_7C15, devices: 3, steps: 400)
    }

    @Test func manyDevices() {
        run(seed: 0xDEAD_BEEF, devices: 6, steps: 1500)
    }
}

@Suite struct ReducerTests {
    let me = Actor.user(device: "mac"), agent = Actor.agent(agent: "claude-code", session: "s")
    func hlc(_ ms: UInt64, _ node: String = "mac") -> HLC { HLC(millis: ms, counter: 0, node: node) }

    @Test func olderWritesLose() throws {
        let ref = RecordRef(.todo, .v7())
        let created = try Reducer.reduce(Op(actor: me, record: ref, kind: .create(["title": "a", "state": "open"]), clock: hlc(10)), nil) { _ in nil }
        let late = try Reducer.reduce(Op(actor: agent, record: ref, kind: .set(["title": "b"]), clock: hlc(5)), created.state) { _ in nil }
        #expect(late.state.fields["title"] == "a" && !late.changed && late.state.updatedBy == me)
        let newer = try Reducer.reduce(Op(actor: agent, record: ref, kind: .set(["title": "c"]), clock: hlc(20)), created.state) { _ in nil }
        #expect(newer.state.fields["title"] == "c" && newer.before == ["title": "a"] && newer.state.updatedBy == agent)
    }

    @Test func clockTiesBreakByNode() throws {
        let ref = RecordRef(.todo, .v7())
        let s = try Reducer.reduce(Op(actor: me, record: ref, kind: .create(["title": "a", "state": "open"]), clock: hlc(1)), nil) { _ in nil }.state
        let a = Op(actor: me, record: ref, kind: .set(["title": "from a"]), clock: hlc(5, "a"))
        let b = Op(actor: me, record: ref, kind: .set(["title": "from b"]), clock: hlc(5, "b"))
        let ab = try Reducer.reduce(b, Reducer.reduce(a, s) { _ in nil }.state) { _ in nil }.state
        let ba = try Reducer.reduce(a, Reducer.reduce(b, s) { _ in nil }.state) { _ in nil }.state
        #expect(ab.fields == ba.fields && ab.fields["title"] == "from b")
    }

    @Test func editingADeletedNoteRestoresIt() throws {
        let ref = RecordRef(.note, .v7())
        var s = try Reducer.reduce(Op(actor: me, record: ref, kind: .create(["kind": "note", "body": "a\n"]), clock: hlc(1)), nil) { _ in nil }.state
        s = try Reducer.reduce(Op(actor: me, record: ref, kind: .delete, clock: hlc(10)), s) { _ in nil }.state
        #expect(s.deleted)
        let edit = try Reducer.reduce(Op(actor: agent, record: ref, kind: .noteEdit(baseRevision: 0, body: "a\nb\n"), clock: hlc(5)), s) { _ in nil }
        #expect(edit.restored && !edit.state.deleted && edit.state.fields["body"] == "a\nb\n")
    }

    @Test func unknownBaseKeepsCurrentAndReportsConflict() throws {
        let ref = RecordRef(.note, .v7())
        var s = try Reducer.reduce(Op(actor: me, record: ref, kind: .create(["kind": "note", "body": "a\n"]), clock: hlc(1)), nil) { _ in nil }.state
        s.fields["revision"] = 4
        let edit = try Reducer.reduce(Op(actor: agent, record: ref, kind: .noteEdit(baseRevision: 2, body: "zzz\n"), clock: hlc(5)), s) { _ in nil }
        #expect(edit.conflicts == 1 && edit.state.fields["body"] == "a\n")
    }
}
