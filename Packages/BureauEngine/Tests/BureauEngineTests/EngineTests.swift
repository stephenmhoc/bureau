import BureauCore
import Foundation
import GRDB
import Testing
@testable import BureauEngine

/// Well-formed, naming nothing.
let testBlob = Value.string(String(repeating: "ab", count: 32)), testKey = Value.string(Data(repeating: 7, count: 32).base64EncodedString())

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

    /// An agent that may read and suggest to-dos.
    init(agent: String) {
        name = agent
        wall = Wall()
        store = try! ReplicaStore(actor: .agent(agent: agent, session: "s"), node: agent)
        principal = .agent(AgentPolicy(name: agent, permissions: may("read.todos", "create.todos"), scope: .all), session: "s")
    }

    @discardableResult
    func push(to server: ServerStore) throws -> [UUID: OpResult] {
        let results = try server.push(store.pending(), as: principal)
        try store.acknowledge(results)
        return results
    }

    func pull(from server: ServerStore, pageSize: Int = 50) throws {
        while true {
            let page = try server.pull(store.nextPull(limit: pageSize), as: principal)
            if page.resyncRequired { try store.resetForResync(); continue }
            try store.apply(page)
            if !page.more { break }
        }
    }
}

@Suite struct EngineConvergence {
    @discardableResult
    func run(seed: UInt64, devices count: Int, steps: Int, quiet: Bool = false) throws -> Int {
        var rng = Rng(state: seed)
        let server = try ServerStore()
        let devices = try (0..<count).map { try Device("d\($0)") }
        var tokens: [(token: String, note: RecordRef)] = []
        /// Lines a device typed into a note before it purged that note. Its unsent edits go with the purge, even when
        /// another device's edit brought the note back on the server first, so they may be gone.
        var givenUp: Set<String> = []
        var n = 0
        // An agent, which edits notes from what it read some time ago, suggests to-dos and changes them.
        let scout = AgentPolicy(name: "scout", permissions: Set(Permission.allCases), scope: .all)
        var agentClock = HybridClock(node: "agent", wallClock: { 1_700_000_000_000 })
        var read: [(note: RecordRef, revision: Int64, body: String)] = [], agentLines: [(line: String, note: RecordRef)] = [], agentTodos: [RecordRef] = []
        func act(_ kind: Op.Kind, on ref: RecordRef, _ session: String) throws {
            for s in try server.allRecords() { for c in s.clocks.values { agentClock.observe(c) } }
            _ = try server.push([Op(actor: .agent(agent: "scout", session: session), record: ref, kind: kind, clock: agentClock.now())], as: .agent(scout, session: session))
        }

        let trace = ProcessInfo.processInfo.environment["BUREAU_TRACE"] != nil
        for step in 0..<steps {
            let d = devices[Int.random(in: 0..<count, using: &rng)]
            d.wall.ms = UInt64(Int64(d.wall.ms) + Int64.random(in: -200...3_000, using: &rng))
            let todos = try d.store.records(.todo).filter { !$0.purged }.map(\.ref)
            let notes = try d.store.records(.note).filter { !$0.purged }.map(\.ref)
            let trashed = try d.store.records().filter { $0.deleted && !$0.purged }.map(\.ref)
            n += 1

            switch Int.random(in: 0..<24, using: &rng) {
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
                tokens.append((token, ref))
                var lines = TextMerge.lines(try d.store.record(ref)!.fields["body"]!.string!).map(String.init)
                lines.insert(token + "\n", at: min(Int.random(in: 0...20, using: &rng), lines.count))
                let made = try d.store.editNote(ref, body: lines.joined())
                if trace { print("step \(step) \(d.name) types \(token) in \(ref.id.uuidString.prefix(6)) op \(made.id.uuidString.prefix(6))") }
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
            case 12 where !trashed.isEmpty:
                // Empty the Trash of one thing, which other devices may still be editing, restoring or deleting.
                let ref = trashed.randomElement(using: &rng)!
                try d.store.perform(.purge, on: ref)
                for (token, note) in tokens where note == ref && token.hasPrefix("line \(d.name) ") { givenUp.insert(token) }
            case 15:
                // It reads a note now, and edits it later from that, or straight away.
                if let s = try server.allRecords().filter({ $0.ref.type == .note && !$0.deleted }).randomElement(using: &rng) {
                    read.append((s.ref, s.revision, s.fields["body"]?.string ?? ""))
                }
            case 16, 17:
                guard let r = read.randomElement(using: &rng) else { break }
                let line = "agent line \(n)"
                agentLines.append((line, r.note))
                var lines = TextMerge.lines(r.body).map { $0.hasPrefix("first line") && n % 3 == 0 ? "first line, by an agent \(n)\n" : String($0) }
                lines.insert(line + "\n", at: min(Int.random(in: 0...20, using: &rng), lines.count))
                try act(.noteEdit(baseRevision: r.revision, body: lines.joined()), on: r.note, "s\(n % 3)")
            case 18:
                if let ref = agentTodos.randomElement(using: &rng), Bool.random(using: &rng) {
                    try act(.set(["title": .string("agent t\(n)")]), on: ref, "s\(n % 3)")
                } else {
                    agentTodos.append(RecordRef(.todo, .v7()))
                    try act(.create(["title": .string("agent t\(n)"), "state": "suggested"]), on: agentTodos.last!, "s\(n % 3)")
                }
            case 19 where !notes.isEmpty:
                // Reviewing what the server had at some point, which may have changed or gone since.
                let ref = notes.randomElement(using: &rng)!
                guard let r = try? server.revisions(RevisionsRequest(note: ref.id), as: d.principal).revisions.filter({ $0.review != nil }).randomElement(using: &rng) else { break }
                try d.store.perform(.review(revision: r.id, decision: r.kind == .edit && Bool.random(using: &rng) ? .undo : .keep), on: ref)
            case 20:
                if let session = try d.store.records(.session).randomElement(using: &rng), Int.random(in: 0..<3, using: &rng) == 0 {
                    try d.store.perform(.undoSession(session.fields["session"]!.string!), on: session.ref)
                } else if !notes.isEmpty {
                    try d.store.perform(.create(["owner": .string(notes.randomElement(using: &rng)!.description), "blob": testBlob, "key": testKey,
                                                 "size": 3, "mime": "image/png"]), on: RecordRef(.attachment, .v7()))
                }
            case 21:
                // As if weeks had passed.
                try server.compactRevisions(now: Date().addingTimeInterval(Double.random(in: 1...60, using: &rng) * 86_400))
            case 22:
                // A new note, still blank, which another device may write in before or after this one throws it away.
                try d.store.perform(.create(["kind": "note", "body": ""]), on: RecordRef(.note, .v7()))
            case 23:
                guard let ref = try d.store.records(.note).filter({ !$0.purged && !$0.deleted && $0.fields["body"]?.string?.allSatisfy(\.isWhitespace) != false })
                    .randomElement(using: &rng)?.ref else { break }
                try d.store.perform(.set([Schema.discarded: true]), on: ref)
                if Bool.random(using: &rng) { try d.push(to: server) }
                try d.store.perform(.delete, on: ref)
                if Int.random(in: 0..<4, using: &rng) == 0 { try d.store.perform(.restore, on: ref) }
            case 11:
                // The server applies a push but the reply is lost; the device keeps typing and sends again later.
                _ = try server.push(d.store.pending(), as: d.principal)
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

        // Words are never where not even the Trash shows them.
        for s in truth where s.ref.type == .note && s.fields[Schema.discarded] == true {
            #expect(s.fields["body"]?.string?.allSatisfy(\.isWhitespace) != false, "seed \(seed): \(s.ref) is hidden with words in it")
        }

        // A purged record keeps nothing anywhere: not on the server, its op log or revisions, nor on any device or
        // in its search index.
        let purged = Set(truth.filter(\.purged).map(\.ref))
        let ops = try server.appliedOps()
        for ref in purged {
            let s = truth.first { $0.ref == ref }!
            #expect(s.fields.isEmpty && s.deleted && s.clocks.keys.allSatisfy { $0.hasPrefix("_") })
            #expect(try server.revisionCount(of: ref.id) == 0)
            #expect(try server.beforeImages(of: ref).allSatisfy { $0.values.allSatisfy(\.isNull) })
            for op in ops where op.record == ref { #expect(op == op.redacted, "op log keeps content of \(ref)") }
            for d in devices { #expect(try d.store.record(ref)?.purged == true) }
        }
        for d in devices {
            for (token, note) in tokens where purged.contains(note) {
                #expect(try !d.store.search(token).contains(note), "\(d.name) still finds a purged line")
            }
        }

        // An attachment goes with its note, whichever reached the server first.
        for s in truth where s.ref.type == .attachment {
            if s.purged { #expect(try server.beforeImages(of: s.ref).allSatisfy { $0["key"].map(\.isNull) ?? true }) } else {
                #expect(!purged.contains(try #require(s.fields["owner"]?.string.flatMap(Schema.parseRef))), "seed \(seed): an attachment outlived its note")
            }
        }
        // What an agent wrote is in some revision, undone or not, and what waits for me is counted right.
        for s in truth where s.ref.type == .note && !s.purged {
            let bodies = try server.db.read { try String.fetchAll($0, sql: "SELECT body FROM revision WHERE note_id = ?", arguments: [s.ref.id.uuidString]) }.joined()
            for (line, note) in agentLines where note == s.ref {
                let sent = ops.contains { if case .noteEdit(_, let b, _) = $0.kind { $0.record == note && b.contains(line + "\n") } else { false } }
                #expect(!sent || bodies.contains(line + "\n"), "seed \(seed): lost \(line)")
            }
            let all = try server.revisions(RevisionsRequest(note: s.ref.id, limit: 200), as: .system(job: "test")).revisions
            #expect(Int64(all.count { $0.kind == .edit && $0.review == .unreviewed }) == s.fields[Schema.unreviewed]?.int ?? 0)
            #expect(Int64(all.count { $0.kind == .conflict && $0.review == .unreviewed }) == s.fields[Schema.conflicts]?.int ?? 0)
        }

        // Every to-do field holds the value of the write with the highest clock.
        for s in truth where s.ref.type == .todo && !purged.contains(s.ref) {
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
        for (t, note) in tokens where !purged.contains(note) && !givenUp.contains(t) { #expect(all.contains(t + "\n"), "seed \(seed): lost \(t)") }
        // And no typed line appears twice in a note.
        for s in truth {
            let lines = TextMerge.lines(s.fields["body"]?.string ?? "").filter { $0.hasPrefix("line ") }
            #expect(lines.count == Set(lines).count, "seed \(seed): duplicated lines in \(s.ref)")
        }
        if trace {
            for op in ops where op.record.type == .note {
                guard case .noteEdit(let rev, let body, let base) = op.kind else { continue }
                let has = tokens.map(\.token).filter { !all.contains($0 + "\n") && body.contains($0 + "\n") }
                let baseHas = tokens.map(\.token).filter { !all.contains($0 + "\n") && (base ?? "").contains($0 + "\n") }
                if !has.isEmpty || !baseHas.isEmpty {
                    print("op \(op.id.uuidString.prefix(6)) by \(op.actor) on \(op.record.id.uuidString.prefix(6)) rev \(rev) body-has \(has) base-has \(baseHas)")
                    print("   BASE: \((base ?? "").debugDescription)\n   BODY: \(body.debugDescription)")
                }
            }
            for s in truth where s.ref.type == .note { print("final \(s.ref.id.uuidString.prefix(6)): \((s.fields["body"]?.string ?? "").debugDescription)") }
        }
        if quiet { return conflicts }
        print("engine seed \(seed): \(truth.count) records, \(ops.count) ops, \(tokens.count) lines, \(conflicts) conflict copies, \(purged.count) purged")
        #expect(!purged.isEmpty && truth.contains { $0.deleted && !$0.purged })
        return conflicts
    }

    @Test(arguments: [UInt64(11), 12, 13, 14].prefix(histories(4)))
    func randomHistoriesConverge(seed: UInt64) throws {
        try run(seed: seed &* 0x9E37_79B9_7F4A_7C15, devices: 3, steps: 450)
    }

    /// The long soak: `BUREAU_CONVERGENCE_RUNS=10000 swift test --filter soak`.
    @Test func soak() async throws {
        let env = ProcessInfo.processInfo.environment
        let runs = histories(20)
        let start = env["BUREAU_CONVERGENCE_START"].flatMap(Int.init) ?? 0
        let conflicts = try await together(start..<(start + runs)) {
            try run(seed: UInt64(1_000 + $0) &* 0x9E37_79B9_7F4A_7C15, devices: 2 + $0 % 4, steps: 120 + ($0 % 5) * 60, quiet: true)
        }.reduce(0, +)
        #expect(conflicts > 0, "the soak never produced a conflict")
    }
}

/// How many random histories to try: `BUREAU_CONVERGENCE_RUNS`, or as many as are usual. They're the same each time, and this
/// Mac tries the usual number, so Linux is spared most of them.
func histories(_ usual: Int) -> Int { ProcessInfo.processInfo.environment["BUREAU_CONVERGENCE_RUNS"].flatMap(Int.init) ?? usual }

/// Runs of a random test on every core, rather than one after another.
func together<T: Sendable>(_ all: some Sequence<Int>, _ body: @escaping @Sendable (Int) throws -> T) async throws -> [T] {
    try await withThrowingTaskGroup(of: T.self) { group in
        for i in all { group.addTask { try body(i) } }
        return try await group.reduce(into: []) { $0.append($1) }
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
        #expect(results.values.allSatisfy { $0 == .rejected(code: "not_found", reason: "not found") })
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
        let policy = AgentPolicy(name: "scout", permissions: may("create.todos"), scope: .all)
        let agent = Principal.agent(policy, session: "s1")
        let actor = Actor.agent(agent: "scout", session: "s1")
        let clock = HLC(millis: 1, counter: 0, node: "server")
        let suggest = Op(actor: actor, record: RecordRef(.todo, .v7()), kind: .create(["title": "Read this", "state": "suggested"]), clock: clock)
        let done = Op(actor: actor, record: RecordRef(.todo, .v7()), kind: .create(["title": "Do this", "state": "completed"]), clock: clock)
        let results = try server.push([suggest, done], as: agent)
        #expect(results[suggest.id] == .applied(seq: 1))
        #expect(results[done.id] == .rejected(code: "forbidden", reason: "forbidden: agent to-dos start open, or as suggestions"))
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


/// Cases from the code review.
@Suite struct EngineRegressions {
    let work = UUID.v7(), home = UUID.v7()

    func scoped(_ name: String) throws -> Device {
        var d = try Device(name, scope: Scope(areas: [work]))
        d.principal = .device(name: name, scope: Scope(areas: [work]))
        return d
    }

    @Test func clocksFromTheFutureAreRefused() throws {
        let server = try ServerStore()
        let ahead = Op(actor: .user(device: "mac"), record: RecordRef(.todo, .v7()), kind: .create(["title": "x", "state": "open"]),
                       clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000) + 3_600_000, counter: 0, node: "mac"))
        let maxed = Op(actor: .user(device: "mac"), record: RecordRef(.todo, .v7()), kind: .create(["title": "x", "state": "open"]),
                       clock: HLC(millis: 1, counter: .max, node: "mac"))
        let r = try server.push([ahead, maxed], as: .device(name: "mac", scope: .all))
        #expect(r.values.allSatisfy { if case .rejected = $0 { true } else { false } })
    }

    @Test func typingWhileAPushIsInFlightDoesntConflict() throws {
        let server = try ServerStore()
        let d = try Device("mac")
        let note = RecordRef(.note, .v7())
        try d.store.perform(.create(["kind": "note", "body": "hello\n"]), on: note)
        try d.push(to: server); try d.pull(from: server)
        try d.store.editNote(note, body: "hello wor\n")
        let inFlight = try d.store.pending()
        try d.store.editNote(note, body: "hello world\n")      // typed before the reply came back
        try d.store.acknowledge(server.push(inFlight, as: d.principal))
        let results = try d.push(to: server)
        #expect(results.values.allSatisfy { if case .applied = $0 { true } else { false } })
        try d.pull(from: server)
        #expect(try server.record(note)?.fields["body"] == "hello world\n")
        #expect(try server.conflictCopies(of: note.id).isEmpty)
    }

    @Test func movingAProjectCarriesItsToDos() throws {
        let server = try ServerStore()
        let phone = try Device("phone")
        let workMac = try scoped("work-mac")
        let project = RecordRef(.project, .v7()), todo = RecordRef(.todo, .v7()), heading = RecordRef(.heading, .v7())
        let headed = RecordRef(.todo, .v7())
        try phone.store.perform(.create(["title": "Work"]), on: RecordRef(.area, work))
        try phone.store.perform(.create(["title": "Home"]), on: RecordRef(.area, home))
        try phone.store.perform(.create(["title": "Side gig", "area": .ref(work)]), on: project)
        try phone.store.perform(.create(["title": "Invoice", "state": "open", "project": .ref(project.id)]), on: todo)
        try phone.store.perform(.create(["title": "Later", "project": .ref(project.id)]), on: heading)
        try phone.store.perform(.create(["title": "Under heading", "state": "open", "heading": .ref(heading.id)]), on: headed)
        try phone.push(to: server)
        try workMac.pull(from: server)
        #expect(try workMac.store.record(todo) != nil && workMac.store.record(headed) != nil)

        try phone.pull(from: server)
        try phone.store.perform(.set(["area": .ref(home)]), on: project)
        try phone.push(to: server)
        try workMac.pull(from: server)
        #expect(try workMac.store.record(project) == nil)
        #expect(try workMac.store.record(todo) == nil, "to-do in a project that left scope")
        #expect(try workMac.store.record(headed) == nil, "to-do under a heading in that project")

        try phone.pull(from: server)
        try phone.store.perform(.set(["area": .ref(work)]), on: project)
        try phone.push(to: server)
        try workMac.pull(from: server)
        #expect(try workMac.store.record(todo) != nil, "and comes back when it returns")
    }

    @Test func attachmentsFollowTheirNote() throws {
        let server = try ServerStore()
        let phone = try Device("phone")
        var workMac = try Device("work-mac")
        workMac.principal = .device(name: "work-mac", scope: Scope(areas: [work], unfiled: true))
        let note = RecordRef(.note, .v7()), att = RecordRef(.attachment, .v7())
        try phone.store.perform(.create(["kind": "handwritten", "area": .ref(home), "body": "private\n"]), on: note)
        try phone.store.perform(.create(["owner": .string(note.description), "blob": testBlob, "key": testKey, "size": 3, "mime": "image/png"]), on: att)
        try phone.push(to: server)
        try workMac.pull(from: server)
        #expect(try workMac.store.records().isEmpty)
    }

    @Test func unsentEditsSurviveLeavingScope() throws {
        let server = try ServerStore()
        let phone = try Device("phone")
        let workMac = try scoped("work-mac")
        let note = RecordRef(.note, .v7())
        try phone.store.perform(.create(["kind": "note", "area": .ref(work), "body": "a\n"]), on: note)
        try phone.push(to: server)
        try workMac.pull(from: server)
        try workMac.store.editNote(note, body: "a\nimportant thought\n")
        try phone.pull(from: server)
        try phone.store.perform(.set(["area": .ref(home)]), on: note)
        try phone.push(to: server)
        try workMac.pull(from: server)
        #expect(try workMac.store.record(note) == nil)
        let kept = try workMac.store.rejected()
        #expect(kept.count == 1)
        if case .noteEdit(_, let body, _)? = kept.first?.op.kind { #expect(body.contains("important thought")) }
    }

    @Test func agentsReadOnlyWhatTheyMay() throws {
        let server = try ServerStore()
        let phone = try Device("phone")
        try phone.store.perform(.create(["title": "Todo", "state": "open"]), on: RecordRef(.todo, .v7()))
        try phone.store.perform(.create(["kind": "journal", "body": "dear diary\n"]), on: RecordRef(.note, .v7()))
        try phone.store.perform(.create(["name": "scout"]), on: RecordRef(.agent, .v7()))
        try phone.push(to: server)
        let reader = AgentPolicy(name: "scout", permissions: may("read.todos"), scope: .all)
        let page = try server.pull(PullRequest(since: 0), as: .agent(reader, session: "s"))
        #expect(page.records.map(\.ref.type) == [.todo])
        var paused = reader
        paused.paused = true
        #expect(throws: PullError.agentPaused) { try server.pull(PullRequest(since: 0), as: .agent(paused, session: "s")) }
    }

    @Test func opIdsCantBeReplayedByOthers() throws {
        let server = try ServerStore()
        let op = Op(actor: .user(device: "mac"), record: RecordRef(.todo, .v7()), kind: .create(["title": "x", "state": "open"]),
                    clock: HLC(millis: 1, counter: 0, node: "mac"))
        _ = try server.push([op], as: .device(name: "mac", scope: .all))
        let replay = try server.push([op], as: .device(name: "phone", scope: .all))
        #expect(replay[op.id] == .rejected(code: "invalid", reason: "invalid: op id already used"))
    }
}
