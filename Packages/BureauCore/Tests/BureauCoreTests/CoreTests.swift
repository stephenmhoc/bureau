import Foundation
import Testing
@testable import BureauCore

@Suite struct ClockTests {
    @Test func localEventsAlwaysMoveForward() {
        final class Wall: @unchecked Sendable { var ms: UInt64 = 1_000 }
        let wall = Wall()
        var clock = HybridClock(node: "mac", wallClock: { wall.ms })
        let a = clock.now()
        let b = clock.now()      // same millisecond
        wall.ms = 900            // wall clock jumped back
        let c = clock.now()
        #expect(a < b && b < c)
    }

    @Test func observingAFutureClockOrdersLaterEventsAfterIt() {
        var clock = HybridClock(node: "phone", wallClock: { 1_000 })
        let remote = HLC(millis: 5_000, counter: 3, node: "mac")
        clock.observe(remote)
        #expect(clock.now() > remote)
    }

    @Test func textFormSortsLikeTheClock() {
        let clocks = [HLC(millis: 2, counter: 0, node: "a"), HLC(millis: 10, counter: 0, node: "a"),
                      HLC(millis: 10, counter: 1, node: "a"), HLC(millis: 10, counter: 1, node: "b-c")]
        #expect(clocks.map(\.description).sorted() == clocks.map(\.description))
        for c in clocks { #expect(HLC(c.description) == c) }
    }
}

@Suite struct SortKeyTests {
    @Test func betweenIsStrictlyBetween() throws {
        var keys = [try SortKey.between(nil, nil)]
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            let i = Int.random(in: 0...keys.count, using: &rng)
            let k = try SortKey.between(i == 0 ? nil : keys[i - 1], i == keys.count ? nil : keys[i])
            #expect(SortKey.isValid(k))
            keys.insert(k, at: i)
        }
        #expect(keys == keys.sorted())
        #expect(Set(keys).count == keys.count)
    }

    @Test func repeatedPrependsStayShort() throws {
        var first = try SortKey.between(nil, nil)
        for _ in 0..<500 { first = try SortKey.between(nil, first) }
        #expect(first.count < 100)
    }

    @Test func rejectsBadInput() {
        #expect(throws: SortKey.Failure.notOrdered) { try SortKey.between("b", "a") }
        #expect(throws: SortKey.Failure.invalidKey("a0")) { try SortKey.between("a0", nil) }
    }
}

@Suite struct ValidationTests {
    let me = Actor.user(device: "mac")
    let clock = HLC(millis: 1, counter: 0, node: "mac")

    func op(_ type: RecordType, _ kind: Op.Kind) -> Op {
        Op(actor: me, record: RecordRef(type, .v7()), kind: kind, clock: clock)
    }

    @Test func requiredFieldsAndTypes() {
        #expect(throws: OpError.invalid("title is required")) { try OpValidator.validate(op(.todo, .create(["state": "open"]))) }
        #expect(throws: OpError.invalid("state must be one of suggested, open, dismissed, completed, canceled")) {
            try OpValidator.validate(op(.todo, .create(["title": "x", "state": "maybe"])))
        }
        #expect(throws: OpError.invalid("when must be a day, someday or anytime")) {
            try OpValidator.validate(op(.todo, .create(["title": "x", "state": "open", "when": "tomorrow"])))
        }
        for when: Value in ["someday", "anytime", "2026-12-23", .null] {
            #expect(throws: Never.self) { try OpValidator.validate(op(.todo, .create(["title": "x", "state": "open", "when": when]))) }
            #expect(throws: Never.self) { try OpValidator.validate(op(.project, .set(["when": when]))) }
        }
        #expect(throws: Never.self) { try OpValidator.validate(op(.todo, .set(["discarded": true]))) }
        #expect(throws: OpError.invalid("discarded has the wrong type")) { try OpValidator.validate(op(.area, .set(["discarded": "yes"]))) }
        #expect(throws: Never.self) {
            try OpValidator.validate(op(.todo, .create(["title": "x", "state": "open", "when": "2026-12-23", "tags": .array(["work"])])))
        }
    }

    @Test func bodiesChangeOnlyThroughNoteEdit() {
        #expect(throws: OpError.invalid("change a note's body with noteEdit")) {
            try OpValidator.validate(op(.note, .set(["body": "x"])))
        }
        #expect(throws: OpError.invalid("revision is set by the server")) {
            try OpValidator.validate(op(.note, .set(["revision": 3])))
        }
    }

    @Test func actorsRoundTrip() throws {
        for a in [Actor.user(device: "work-mbp"), .agent(agent: "claude-code", session: "4ab1"), .system(job: "transcriber")] {
            #expect(Actor(a.description) == a)
            #expect(try JSONDecoder().decode(Actor.self, from: JSONEncoder().encode(a)) == a)
        }
        #expect(Actor("agent/only-one-part") == nil)
    }
}

@Suite struct AccessTests {
    let work = UUID.v7(), personal = UUID.v7()
    var scout: AgentPolicy { AgentPolicy(name: "scout", permissions: [.suggestTodos, .readTodos], scope: Scope(areas: [work])) }
    var claude: AgentPolicy {
        AgentPolicy(name: "claude-code", permissions: [.suggestTodos, .flagNeedsYou, .completeTodos, .writeNotes], scope: Scope(areas: [work]))
    }
    let clock = HLC(millis: 1, counter: 0, node: "x")

    func agentOp(_ agent: String, _ type: RecordType, _ kind: Op.Kind) -> Op {
        Op(actor: .agent(agent: agent, session: "s1"), record: RecordRef(type, .v7()), kind: kind, clock: clock)
    }

    @Test func agentsSuggestButDontAddToMyList() throws {
        try AccessCheck.check(agentOp("scout", .todo, .create(["title": "Read", "state": "suggested"])), agent: scout, existing: nil, placement: .init(area: work))
        #expect(throws: OpError.forbidden("agent to-dos start as suggestions, or as Needs you")) {
            try AccessCheck.check(agentOp("scout", .todo, .create(["title": "Read", "state": "open"])), agent: scout, existing: nil, placement: .init(area: work))
        }
        #expect(throws: OpError.forbidden("agents can't place items in my lists")) {
            try AccessCheck.check(agentOp("scout", .todo, .create(["title": "Read", "state": "suggested", "sortKey": "V"])), agent: scout, existing: nil, placement: .init(area: work))
        }
    }

    @Test func needsYouNeedsItsOwnPermission() throws {
        let flag = Op.Kind.create(["title": "Decide", "state": "open", "needsYou": true])
        #expect(throws: OpError.forbidden("can't flag Needs you")) {
            try AccessCheck.check(agentOp("scout", .todo, flag), agent: scout, existing: nil, placement: .init(area: work))
        }
        try AccessCheck.check(agentOp("claude-code", .todo, flag), agent: claude, existing: nil, placement: .init(area: work))
    }

    @Test func scopeAndPause() {
        #expect(throws: OpError.outOfScope) {
            try AccessCheck.check(agentOp("scout", .todo, .create(["title": "x", "state": "suggested"])), agent: scout, existing: nil, placement: .init(area: personal))
        }
        var paused = scout
        paused.paused = true
        #expect(throws: OpError.agentPaused) {
            try AccessCheck.check(agentOp("scout", .todo, .create(["title": "x", "state": "suggested"])), agent: paused, existing: nil, placement: .init(area: work))
        }
    }

    @Test func agentsCompleteOnlyTheirOwnOrAssigned() throws {
        let mine = ExistingRecord(fields: ["title": "Merge", "state": "open"], createdBy: .agent(agent: "claude-code", session: "old"), deleted: false)
        let yours = ExistingRecord(fields: ["title": "Roadmap", "state": "open"], createdBy: .user(device: "mac"), deleted: false)
        var assigned = yours
        assigned.fields["assignee"] = "claude-code"
        let complete = Op.Kind.set(["state": "completed"])
        try AccessCheck.check(agentOp("claude-code", .todo, complete), agent: claude, existing: mine, placement: .init(area: work))
        try AccessCheck.check(agentOp("claude-code", .todo, complete), agent: claude, existing: assigned, placement: .init(area: work))
        #expect(throws: OpError.forbidden("only to-dos it made or was assigned")) {
            try AccessCheck.check(agentOp("claude-code", .todo, complete), agent: claude, existing: yours, placement: .init(area: work))
        }
    }

    @Test func journalNeedsJournalScope() {
        #expect(Scope(areas: [work]).contains(.init(isJournal: true)) == false)
        #expect(Scope(journal: true).contains(.init(isJournal: true)))
        #expect(Scope.all.contains(.init(area: personal)))
    }
}

/// Cases from the code review.
@Suite struct ReviewRegressions {
    let clock = HLC(millis: 1, counter: 0, node: "x")

    @Test func exhaustedCountersDontCrash() {
        var c = HybridClock(node: "mac", wallClock: { 1_000 })
        c.observe(HLC(millis: 1_000, counter: .max, node: "agent"))
        let next = c.now()
        #expect(next > HLC(millis: 1_000, counter: .max, node: "agent"))
    }

    @Test func clocksFarInTheFutureAreIgnoredByDevices() {
        var c = HybridClock(node: "mac", wallClock: { 1_000 })
        c.observe(HLC(millis: 1_000 + 365 * 86_400_000, counter: 0, node: "evil"))
        #expect(c.now().millis == 1_000)
    }

    @Test func createOnAnExistingIdIsRefused() throws {
        let ref = RecordRef(.todo, .v7())
        let mine = try Reducer.reduce(Op(actor: .user(device: "mac"), record: ref, kind: .create(["title": "Mine", "state": "open"]), clock: clock), nil) { _ in nil }.state
        let agent = AgentPolicy(name: "scout", permissions: [.suggestTodos], scope: .all)
        let op = Op(actor: .agent(agent: "scout", session: "s"), record: ref, kind: .create(["title": "pwned", "state": "suggested"]), clock: clock)
        #expect(throws: OpError.forbidden("that record already exists")) {
            try AccessCheck.check(op, agent: agent, existing: ExistingRecord(fields: mine.fields, createdBy: mine.createdBy, deleted: false), placement: .init())
        }
        #expect(throws: OpError.invalid("that record already exists")) { try Reducer.reduce(op, mine) { _ in nil } }
    }

    @Test func agentsCantTurnNotesIntoJournalEntries() {
        let agent = AgentPolicy(name: "scout", permissions: [.writeNotes], scope: .all)
        let existing = ExistingRecord(fields: ["kind": "note"], createdBy: .agent(agent: "scout", session: "s"), deleted: false)
        let op = Op(actor: .agent(agent: "scout", session: "s"), record: RecordRef(.note, .v7()), kind: .set(["kind": "nightly_note"]), clock: clock)
        #expect(throws: OpError.forbidden("agents can't change kind")) {
            try AccessCheck.check(op, agent: agent, existing: existing, placement: .init())
        }
    }

    @Test func agentNoteEditsRespectJournalAndDeletion() {
        let agent = AgentPolicy(name: "scout", permissions: [.writeNotes, .editMyNotes], scope: .all)
        let edit = Op(actor: .agent(agent: "scout", session: "s"), record: RecordRef(.note, .v7()), kind: .noteEdit(baseRevision: 0, body: "x"), clock: clock)
        let journal = ExistingRecord(fields: ["kind": "journal"], createdBy: .user(device: "mac"), deleted: false)
        #expect(throws: OpError.forbidden("agents can only edit their own journal entries")) {
            try AccessCheck.check(edit, agent: agent, existing: journal, placement: .init(isJournal: true))
        }
        let deleted = ExistingRecord(fields: ["kind": "note"], createdBy: .user(device: "mac"), deleted: true)
        #expect(throws: OpError.notFound) { try AccessCheck.check(edit, agent: agent, existing: deleted, placement: .init()) }
    }
}
