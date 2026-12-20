import BureauCore
import Foundation
import Testing
@testable import BureauEngine

struct Rng: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}

final class Wall: @unchecked Sendable {
    var ms: UInt64 = 1_700_000_000_000
}

/// One device talking to the server, the way the app's sync loop will.
struct Device {
    let name: String
    let store: ReplicaStore
    let wall: Wall
    var principal: Principal

    init(_ name: String, scope: Scope = .all) throws {
        self.name = name
        let wall = Wall()
        self.wall = wall
        store = try ReplicaStore(actor: .user(device: name), node: name, wallClock: { wall.ms })
        principal = .device(name: name, scope: scope)
    }

    @discardableResult
    func push(to server: ServerStore) throws -> [UUID: OpResult] {
        let results = try server.push(store.pending(), as: principal)
        try store.acknowledge(results)
        return results
    }

    func pull(from server: ServerStore, pageSize: Int = 50) throws {
        while true {
            let page = try server.pull(PullRequest(since: store.cursor(), limit: pageSize), as: principal)
            try store.apply(page)
            if !page.more { break }
        }
    }
}

@Suite struct EngineConvergence {
    func run(seed: UInt64, devices count: Int, steps: Int) throws {
        var rng = Rng(state: seed)
        let server = try ServerStore()
        let devices = try (0..<count).map { try Device("d\($0)") }
        var tokens: [String] = []
        var n = 0

        for _ in 0..<steps {
            let d = devices[Int.random(in: 0..<count, using: &rng)]
            d.wall.ms = UInt64(Int64(d.wall.ms) + Int64.random(in: -200...3_000, using: &rng))
            let todos = try d.store.records(.todo).map(\.ref)
            let notes = try d.store.records(.note).map(\.ref)
            n += 1

            switch Int.random(in: 0..<13, using: &rng) {
            case 0:
                try d.store.perform(.create(["title": .string("t\(n)"), "state": "open"]), on: RecordRef(.todo, .v7()))
            case 1 where !todos.isEmpty:
                let field = ["title", "when", "state", "evening"].randomElement(using: &rng)!
                let value: Value = switch field {
                case "title": .string("t\(n)")
                case "when": ["2026-12-21", "someday", .null].randomElement(using: &rng)!
                case "state": ["open", "completed", "canceled"].randomElement(using: &rng)!
                default: .bool(Bool.random(using: &rng))
                }
                try d.store.perform(.set([field: value]), on: todos.randomElement(using: &rng)!)
            case 2 where !todos.isEmpty:
                try d.store.perform(Bool.random(using: &rng) ? .delete : .restore, on: todos.randomElement(using: &rng)!)
            case 3:
                try d.store.perform(.create(["kind": "note", "body": "# Note\n\nfirst line\n"]), on: RecordRef(.note, .v7()))
            case 4...6 where !notes.isEmpty:
                let ref = notes.randomElement(using: &rng)!
                let token = "line \(d.name) \(n)"
                tokens.append(token)
                var lines = TextMerge.lines(try d.store.record(ref)!.fields["body"]!.string!).map(String.init)
                lines.insert(token + "\n", at: min(Int.random(in: 0...20, using: &rng), lines.count))
                try d.store.editNote(ref, body: lines.joined())
            case 7 where !notes.isEmpty:
                let ref = notes.randomElement(using: &rng)!
                let body = try d.store.record(ref)!.fields["body"]!.string!
                let stamp = "first line, edited by \(d.name) \(n)\n"
                try d.store.editNote(ref, body: TextMerge.lines(body).map { $0.hasPrefix("first line") ? stamp : String($0) }.joined())
            case 8 where !notes.isEmpty:
                try d.store.perform(.delete, on: notes.randomElement(using: &rng)!)
            case 9:
                // Push without pulling: the acknowledged ops must stay visible until a pull brings them back.
                let before = try d.store.records()
                try d.push(to: server)
                #expect(try d.store.records() == before, "\(d.name)'s view changed on push")
            case 10:
                try d.pull(from: server, pageSize: Int.random(in: 1...20, using: &rng))
            default:
                try d.push(to: server)
                try d.pull(from: server)
            }
        }

        for _ in 0..<2 { for d in devices { try d.push(to: server); try d.pull(from: server) } }

        let truth = try server.allRecords()
        for d in devices {
            #expect(try d.store.unconfirmedCount() == 0)
            #expect(try d.store.rejected().isEmpty)
            let view = try Dictionary(uniqueKeysWithValues: d.store.records().map { ($0.ref, $0) })
            #expect(view.count == truth.count)
            for s in truth {
                #expect(view[s.ref]?.fields == s.fields, "\(d.name) differs on \(s.ref)")
                #expect(view[s.ref]?.deleted == s.deleted)
            }
        }

        // Every to-do field holds the value of the write with the highest clock.
        let ops = try server.appliedOps()
        for s in truth where s.ref.type == .todo {
            var winners: [String: (HLC, Value)] = [:]
            for op in ops where op.record == s.ref {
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
                #expect((k == Schema.deleted ? .bool(s.deleted) : s.fields[k] ?? .null) == v)
            }
        }

        // No typed line is lost.
        var all = truth.compactMap { $0.fields["body"]?.string }.joined()
        var conflicts = 0
        for s in truth where s.ref.type == .note {
            let copies = try server.conflictCopies(of: s.ref.id)
            conflicts += copies.count
            all += copies.joined()
        }
        for t in tokens { #expect(all.contains(t + "\n"), "lost \(t)") }
        #expect(conflicts > 0, "the run never produced a conflict")
        print("engine seed \(seed): \(truth.count) records, \(ops.count) ops, \(tokens.count) lines, \(conflicts) conflict copies")
    }

    @Test(arguments: [UInt64(11), 12, 13, 14])
    func randomHistoriesConverge(seed: UInt64) throws {
        try run(seed: seed &* 0x9E37_79B9_7F4A_7C15, devices: 3, steps: 300)
    }
}

@Suite struct ServerRules {
    let work = UUID.v7(), home = UUID.v7()

    @Test func retriedOpsGetTheSameAnswer() throws {
        let server = try ServerStore()
        let d = try Device("mac")
        try d.store.perform(.create(["title": "Buy milk", "state": "open"]), on: RecordRef(.todo, .v7()))
        let ops = try d.store.pending()
        let first = try server.push(ops, as: d.principal)
        let second = try server.push(ops, as: d.principal)
        #expect(try first == second && server.allRecords().count == 1)
    }

    @Test func devicesCanOnlySignAsThemselves() throws {
        let server = try ServerStore()
        let op = Op(actor: .user(device: "phone"), record: RecordRef(.todo, .v7()),
                    kind: .create(["title": "x", "state": "open"]), clock: HLC(millis: 1, counter: 0, node: "mac"))
        let result = try server.push([op], as: .device(name: "mac", scope: .all))
        #expect(result[op.id] == .rejected(code: "forbidden", reason: "forbidden: ops must be signed as yourself"))
    }

    @Test func aScopedDeviceSeesOnlyItsAreas() throws {
        let server = try ServerStore()
        let phone = try Device("phone")
        var workMac = try Device("work-mac", scope: Scope(areas: [work]))
        workMac.principal = .device(name: "work-mac", scope: Scope(areas: [work]))

        try phone.store.perform(.create(["title": "Work"]), on: RecordRef(.area, work))
        try phone.store.perform(.create(["title": "Home"]), on: RecordRef(.area, home))
        let workTodo = RecordRef(.todo, .v7()), homeTodo = RecordRef(.todo, .v7())
        try phone.store.perform(.create(["title": "Roadmap", "state": "open", "area": .ref(work)]), on: workTodo)
        try phone.store.perform(.create(["title": "Dentist", "state": "open", "area": .ref(home)]), on: homeTodo)
        try phone.push(to: server)

        try workMac.pull(from: server)
        #expect(try Set(workMac.store.records().map(\.ref)) == [RecordRef(.area, work), workTodo])

        // It can't file something under Home, or move a work to-do there.
        try workMac.store.perform(.create(["title": "Sneaky", "state": "open", "area": .ref(home)]), on: RecordRef(.todo, .v7()))
        try workMac.store.perform(.set(["area": .ref(home)]), on: workTodo)
        let results = try workMac.push(to: server)
        #expect(results.values.allSatisfy { $0 == .rejected(code: "not_found", reason: "out of scope") })
        #expect(try workMac.store.rejected().count == 2)
        #expect(try workMac.store.record(workTodo)?.fields["area"] == .ref(work))

        // When the phone moves the work to-do home, the work Mac drops it.
        try phone.pull(from: server)
        try phone.store.perform(.set(["area": .ref(home)]), on: workTodo)
        try phone.push(to: server)
        try workMac.pull(from: server)
        #expect(try workMac.store.record(workTodo) == nil)
    }

    @Test func agentsSuggestAndAreChecked() throws {
        let server = try ServerStore()
        let policy = AgentPolicy(name: "scout", permissions: [.suggestTodos], scope: .all)
        let agent = Principal.agent(policy, session: "s1")
        let actor = Actor.agent(agent: "scout", session: "s1")
        let clock = HLC(millis: 1, counter: 0, node: "server")
        let suggest = Op(actor: actor, record: RecordRef(.todo, .v7()), kind: .create(["title": "Read this", "state": "suggested"]), clock: clock)
        let open = Op(actor: actor, record: RecordRef(.todo, .v7()), kind: .create(["title": "Do this", "state": "open"]), clock: clock)
        let results = try server.push([suggest, open], as: agent)
        #expect(results[suggest.id] == .applied(seq: 1))
        #expect(results[open.id] == .rejected(code: "forbidden", reason: "forbidden: agent to-dos start as suggestions, or as Needs you"))
        #expect(try server.record(suggest.record)?.createdBy == actor)
    }

    @Test func noteRevisionsAreKept() throws {
        let server = try ServerStore()
        let d = try Device("mac")
        let note = RecordRef(.note, .v7())
        try d.store.perform(.create(["kind": "note", "body": "a\n"]), on: note)
        try d.push(to: server); try d.pull(from: server)
        try d.store.editNote(note, body: "a\nb\n")
        try d.store.editNote(note, body: "a\nb\nc\n")
        #expect(try d.store.pending().count == 1, "unsent edits collapse into one")
        try d.push(to: server); try d.pull(from: server)
        #expect(try server.record(note)?.fields["body"] == "a\nb\nc\n")
        #expect(try server.record(note)?.revision == 1)
        #expect(try d.store.record(note)?.fields["body"] == "a\nb\nc\n")
    }
}
