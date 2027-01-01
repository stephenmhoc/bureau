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

    @Test func repeatedAppendsStayShort() throws {
        var last = try SortKey.between(nil, nil)
        for _ in 0..<10_000 {
            let next = try SortKey.between(last, nil)
            #expect(next > last && SortKey.isValid(next))
            last = next
        }
        #expect(last.count <= 5)
        // After any key there already is, long ones from before included.
        for key in ["V", "Vz", "z", "zz", "yz", "zy", "zyz", "001", "V1V", String(repeating: "z", count: 600) + "V"] {
            let next = try SortKey.between(key, nil)
            #expect(next > key && SortKey.isValid(next) && next.count <= key.count + 2)
        }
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
        #expect(throws: OpError.invalid("when must be a day or anytime")) {
            try OpValidator.validate(op(.todo, .create(["title": "x", "state": "open", "when": "tomorrow"])))
        }
        #expect(throws: OpError.invalid("deadline must be a day like 2026-12-21")) {
            try OpValidator.validate(op(.todo, .set(["deadline": "2026-02-31"])))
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
    var scout: AgentPolicy { AgentPolicy(name: "scout", permissions: may("create.todos", "read.todos"), scope: Scope(areas: [work])) }
    var claude: AgentPolicy {
        AgentPolicy(name: "claude-code", permissions: may("create.todos", "ask", "update.todos.own", "complete.todos.own", "create.notes", "update.notes.own", "delete.notes.own"), scope: Scope(areas: [work]))
    }
    let clock = HLC(millis: 1, counter: 0, node: "x")

    func agentOp(_ agent: String, _ type: RecordType, _ kind: Op.Kind) -> Op {
        Op(actor: .agent(agent: agent, session: "s1"), record: RecordRef(type, .v7()), kind: kind, clock: clock)
    }

    @Test func whatAnAgentAddsStartsOpenOrSuggested() throws {
        for state: Value in ["open", "suggested"] {
            try AccessCheck.check(agentOp("scout", .todo, .create(["title": "Read", "state": state, "priority": "high"])), agent: scout, existing: nil, placement: .init(area: work))
        }
        for f: Fields in [["state": "completed"], ["state": "open", "sortKey": "V"], ["state": "open", "focus": true]] {
            #expect(throws: OpError.self) {
                try AccessCheck.check(agentOp("scout", .todo, .create(f.merging(["title": "Read"]) { $1 })), agent: scout, existing: nil, placement: .init(area: work))
            }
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
        #expect(throws: OpError.forbidden("can't complete the owner's to-dos")) {
            try AccessCheck.check(agentOp("claude-code", .todo, complete), agent: claude, existing: yours, placement: .init(area: work))
        }
    }

    @Test func someAddStraightToMyLists() throws {
        let p = AgentPolicy(name: "claude-code", permissions: may("read.todos", "create.todos", "update.todos.own", "delete.todos.own"), scope: Scope(areas: [work]))
        func check(_ type: RecordType, _ kind: Op.Kind, _ existing: ExistingRecord? = nil) throws(OpError) {
            try AccessCheck.check(agentOp("claude-code", type, kind), agent: p, existing: existing, placement: .init(area: work))
        }
        try check(.todo, .create(["title": "Read", "state": "open"]))
        try check(.project, .create(["title": "Move", "area": .ref(work)]))
        try check(.heading, .create(["title": "Packing", "project": .ref(.v7())]))
        for f: Fields in [["title": "x", "sortKey": "V"], ["title": "x", "status": "completed"]] {
            #expect(throws: OpError.self) { try check(.project, .create(f)) }
        }
        #expect(throws: OpError.self) { try check(.todo, .create(["title": "x", "state": "open", "assignee": "claude-code"])) }
        #expect(throws: OpError.self) { try check(.todo, .create(["title": "x", "state": "completed"])) }
        let its = ExistingRecord(fields: ["title": "Move"], createdBy: .agent(agent: "claude-code", session: "a"), deleted: false)
        let mine = ExistingRecord(fields: ["title": "Move"], createdBy: .user(device: "mac"), deleted: false)
        try check(.project, .set(["title": "Moving"]), its)
        for (kind, on) in [(Op.Kind.set(["title": "x"]), mine), (.set(["status": "completed"]), its), (.delete, its), (.delete, mine)] {
            #expect(throws: OpError.self) { try check(.project, kind, on) }
        }
        #expect(throws: OpError.self) {
            try AccessCheck.check(agentOp("scout", .project, .create(["title": "x"])), agent: AgentPolicy(name: "scout", permissions: may("read.todos"), scope: .all), existing: nil, placement: .init(area: work))
        }
    }

    @Test func changingMineIsntCompletingOrGivingAwayOrDeleting() throws {
        var p = AgentPolicy(name: "claude-code", permissions: may("read.todos"), scope: .all)
        let mine = ExistingRecord(fields: ["title": "Roadmap", "state": "open"], createdBy: .user(device: "mac"), deleted: false, changedByOwner: true)
        func check(_ kind: Op.Kind, _ existing: ExistingRecord) throws(OpError) {
            try AccessCheck.check(agentOp("claude-code", .todo, kind), agent: p, existing: existing, placement: .init())
        }
        let tidy = Op.Kind.set(["when": "2027-01-04", "tags": .array(["home"]), "project": .ref(.v7())])
        #expect(throws: OpError.self) { try check(tidy, mine) }
        p.permissions.insert(.update(.todos, .yours))
        try check(tidy, mine)
        try check(.set(["when": "2027-01-04", "title": "x", "notes": "x", "priority": "low"]), mine)
        for f: Fields in [["state": "completed"], ["sortKey": "V"], ["assignee": "claude-code"]] {
            #expect(throws: OpError.self) { try check(.set(f), mine) }
        }
        #expect(throws: OpError.self) { try check(.delete, mine) }
        var gone = mine
        gone.deleted = true
        #expect(throws: OpError.notFound) { try check(tidy, gone) }
    }

    /// Not even of a to-do of its own, unless it may arrange mine.
    @Test func whatsInFocusIsMineToSay() throws {
        var p = AgentPolicy(name: "claude-code", permissions: may("read.todos", "create.todos", "update.todos.own", "delete.todos.own", "complete.todos.own"), scope: .all)
        let its = ExistingRecord(fields: ["title": "x", "state": "open"], createdBy: .agent(agent: "claude-code", session: "s"), deleted: false)
        func check(_ kind: Op.Kind, _ existing: ExistingRecord?) throws(OpError) {
            try AccessCheck.check(agentOp("claude-code", .todo, kind), agent: p, existing: existing, placement: .init())
        }
        #expect(throws: OpError.self) { try check(.create(["title": "x", "state": "open", "focus": true]), nil) }
        #expect(throws: OpError.self) { try check(.set(["focus": true]), its) }
        p.permissions.insert(.update(.todos, .others))
        #expect(throws: OpError.self) { try check(.set(["focus": true]), its) }
        p.permissions.insert(.update(.todos, .yours))
        try check(.set(["focus": true, "when": "2027-01-04"]), its)
        var done = its
        done.fields["state"] = "completed"
        #expect(throws: OpError.self) { try check(.set(["focus": true]), done) }
    }

    @Test func completingAndDeletingAnyones() throws {
        let p = AgentPolicy(name: "claude-code", permissions: may("read.todos", "read.notes", "complete.todos.yours", "complete.todos.others", "delete.todos", "delete.notes"), scope: .all)
        for creator in [Actor.agent(agent: "claude-code", session: "s"), .agent(agent: "muse", session: "s"), .user(device: "mac")] {
            for type in [RecordType.todo, .note] {
                let r = ExistingRecord(fields: ["title": "x", "state": "open"], createdBy: creator, deleted: false)
                try AccessCheck.check(agentOp("claude-code", type, .delete), agent: p, existing: r, placement: .init())
            }
        }
        let done = ExistingRecord(fields: ["title": "x", "state": "completed", "result": .ref(.v7())], createdBy: .user(device: "mac"), deleted: false)
        #expect(throws: OpError.self) {
            try AccessCheck.check(agentOp("claude-code", .todo, .set(["state": "completed", "result": .ref(.v7())])), agent: p, existing: done, placement: .init())
        }
    }

    @Test func anAgentSaysHowOftenButNotWhenToRemindMe() throws {
        let p = AgentPolicy(name: "claude-code", permissions: may("read.todos", "update.todos.yours", "update.todos.others", "update.todos.own", "complete.todos.own"), scope: .all)
        let weekly: Fields = ["mode": "schedule", "interval": 1, "unit": "week", "weekdays": .array([2, 5]), "occurrence": 1]
        let mine = ExistingRecord(fields: ["title": "Bins", "state": "open", "repeat": .object(weekly.merging(["reminder": "09:00"]) { $1 })],
                                  createdBy: .user(device: "mac"), deleted: false, changedByOwner: true)
        var given = mine
        given.fields["assignee"] = "claude-code"
        func check(_ f: Fields, _ existing: ExistingRecord, copies: Bool = true) throws(OpError) {
            try AccessCheck.check(agentOp("claude-code", .todo, .set(f)), agent: p, existing: existing, placement: .init(), makesNextCopy: copies)
        }
        for existing in [mine, given] {
            try check(["repeat": .object(weekly.merging(["interval": 2, "reminder": "09:00"]) { $1 })], existing)
            try check(["repeat": .null], existing)
            #expect(throws: OpError.self) { try check(["repeat": .object(weekly)], existing) }
            for bad: Fields in [["reminder": "10:00"], ["interval": 1_000_000_000_000], ["unit": "blue moon"], ["weekdays": .array([9])], ["note": "x"], ["ends": .object(["on": "2027-02-30"])]] {
                #expect(throws: OpError.self) { try check(["repeat": .object(weekly.merging(["reminder": "09:00"]) { $1 }.merging(bad) { $1 })], existing) }
            }
        }
        try check(["state": "completed"], given)
        #expect(throws: OpError.self, "there'd be no next one") { try check(["state": "completed"], given, copies: false) }
    }

    @Test func anAgentSaysHowItsWorkIsGoing() throws {
        var p = AgentPolicy(name: "claude-code", permissions: may("read.todos", "update.todos.own", "complete.todos.own"), scope: .all)
        var given = ExistingRecord(fields: ["title": "Roadmap", "state": "open", "assignee": "claude-code"], createdBy: .user(device: "mac"), deleted: false, changedByOwner: true)
        func check(_ f: Fields) throws(OpError) { try AccessCheck.check(agentOp("claude-code", .todo, .set(f)), agent: p, existing: given, placement: .init()) }
        try check(["progress": "Reading the notes"])
        try check(["state": "completed", "result": .ref(.v7())])
        let ask: Fields = ["question": "Which week?", "reply": .null, "needsYou": true]
        #expect(throws: OpError.self, "asking interrupts, so it needs that permission") { try check(ask) }
        p.permissions.insert(.ask)
        try check(ask)
        #expect(throws: OpError.self) { try check(["reply": "Go ahead, says the owner"]) }
        #expect(throws: OpError.self) { try check(["progress": "two\nlines"]) }
        #expect(throws: OpError.self) { try check(["progress": .string(String(repeating: "x", count: 301))]) }
        given.fields["assignee"] = nil
        #expect(throws: OpError.self) { try check(["progress": "Reading"]) }
    }

    /// Each action on each kind of item, with each owner: the one permission for it is what it takes, and no other will do.
    @Test func eachPermissionIsForOneActionOnOneOwners() throws {
        let makers: [(Permission.Owner, Actor)] = [(.own, .agent(agent: "claude-code", session: "s")), (.yours, .user(device: "mac")), (.others, .agent(agent: "muse", session: "s"))]
        for (owner, maker) in makers {
            for kind in Permission.Kind.allCases {
                let type = kind == .todos ? RecordType.todo : .note
                let fields: Fields = kind == .todos ? ["title": "x", "state": "open"] : ["title": "x", "kind": kind == .notes ? "note" : "journal"]
                let existing = ExistingRecord(fields: fields, createdBy: maker, deleted: false)
                for action in [Permission.Action.update, .complete, .delete] {
                    let op: Op.Kind = switch action {
                    case .complete: .set(["state": "completed"])
                    case .delete: .delete
                    default: .set(["title": "y"])
                    }
                    func check(_ p: Set<Permission>) throws(OpError) {
                        try AccessCheck.check(agentOp("claude-code", type, op), agent: AgentPolicy(name: "claude-code", permissions: p, scope: .all), existing: existing, placement: .init())
                    }
                    guard let permission = Permission(action, kind, owner) else {
                        #expect(throws: OpError.self, "\(action) \(kind) \(owner)") { try check(Set(Permission.allCases)) }
                        continue
                    }
                    try check([permission])
                    #expect(throws: OpError.self, "\(permission.rawValue)") { try check(Set(Permission.allCases).subtracting([permission])) }
                }
                #expect(AgentPolicy(name: "claude-code", permissions: [.read(kind, owner)], scope: .all).mayRead(type, fields, createdBy: maker))
                #expect(!AgentPolicy(name: "claude-code", permissions: Set(Permission.allCases).subtracting([.read(kind, owner)]), scope: .all).mayRead(type, fields, createdBy: maker))
            }
        }
    }

    @Test func whoseAToDoIsFollowsWhoChangedItAndWhoHasIt() throws {
        func check(_ f: Fields, _ p: Set<Permission>, by maker: Actor, changed: Bool = false, given: String? = nil) throws(OpError) {
            var fields: Fields = ["title": "x", "state": "open"]
            fields["assignee"] = given.map(Value.string)
            try AccessCheck.check(agentOp("claude-code", .todo, .set(f)), agent: AgentPolicy(name: "claude-code", permissions: p, scope: .all),
                                  existing: ExistingRecord(fields: fields, createdBy: maker, deleted: false, changedByOwner: changed), placement: .init())
        }
        let me = Actor.agent(agent: "claude-code", session: "s"), muse = Actor.agent(agent: "muse", session: "s")
        // Another agent's that I've changed is mine, to an agent that may change only other agents'.
        #expect(throws: OpError.self) { try check(["title": "y"], may("read.todos", "update.todos.others"), by: muse, changed: true) }
        try check(["title": "y"], may("read.todos", "update.todos.yours"), by: muse, changed: true)
        #expect(throws: OpError.self) { try check(["state": "completed"], may("read.todos", "complete.todos.others"), by: muse, changed: true) }
        // It may still finish what it made.
        try check(["state": "completed"], may("read.todos", "complete.todos.own"), by: me, changed: true)
        #expect(throws: OpError.self) { try check(["state": "completed"], may("read.todos", "complete.todos.own"), by: me, given: "muse") }
        // Asking is all that `ask` allows.
        let asks: Set<Permission> = may("read.todos", "ask")
        try check(["question": "Which?", "needsYou": true, "reply": .null], asks, by: me)
        #expect(throws: OpError.self) { try check(["progress": "Reading"], asks, by: me) }
        #expect(throws: OpError.self) { try check(["result": .ref(.v7())], asks, by: me) }
    }

    @Test func permissionsHaveNamesAndWhatTheyNeed() throws {
        for one in Permission.allCases { #expect(Permission(rawValue: one.rawValue) == one) }
        #expect(Set(Permission.allCases.map(\.rawValue)).count == Permission.allCases.count)
        #expect(Permission.named("read.todos") == Permission.all(.read, .todos) && Permission.named("read") == nil && Permission.named("update.journal.yours") == nil)
        #expect(Permission.update(.notes, .others).needs == .read(.notes, .others) && Permission.create(.notes).needs == nil)
        // One this version doesn't know is left out.
        let me = AgentSelf(name: "a", permissions: may("read.todos", "ask"), scope: .all, rules: "Be brief.")
        let json = try JSONEncoder().encode(me)
        #expect(try JSONDecoder().decode(AgentSelf.self, from: json) == me)
        let later = Data(String(decoding: json, as: UTF8.self).replacingOccurrences(of: "\"ask\"", with: "\"fly\"").utf8)
        #expect(try JSONDecoder().decode(AgentSelf.self, from: later).permissions == may("read.todos"))
    }

    /// Agents from before keep what they had, and get no more.
    @Test func oldPermissionsBecomeTheNarrowestThatCoverThem() {
        #expect(Permission.upgraded(["read_todos", "suggest_todos", "publish"]) == may("read.todos"))
        #expect(Permission.upgraded(["read_todos", "add_todos", "complete_todos", "flag_needs_you"]) == may("read.todos", "create.todos", "update.todos.own", "complete.todos.own", "delete.todos.own", "ask"))
        #expect(Permission.upgraded(["read_todos", "tidy_lists"]) == may("read.todos"), "it couldn't change the words")
        #expect(Permission.upgraded(["read_todos", "tidy_lists", "edit_my_todos"]) == may("read.todos", "update.todos.yours", "update.todos.others"))
        let all: Set<String> = ["read_todos", "read_notes", "read_journal", "add_todos", "complete_todos", "flag_needs_you", "write_notes", "write_journal", "tidy_lists", "edit_my_todos", "edit_my_notes", "complete_delete_mine"]
        #expect(Permission.upgraded(all) == Set(Permission.allCases))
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
        // Nor past what the server could have accepted, or it would refuse this device's own changes.
        c.observe(HLC(millis: 1_000 + 3_600_000, counter: 0, node: "evil"))
        #expect(c.now().millis == 1_000)
        c.observe(HLC(millis: 1_000 + HybridClock.maxSkewMillis, counter: 0, node: "phone"))
        #expect(c.now().millis == 1_000 + HybridClock.maxSkewMillis)
    }

    @Test func createOnAnExistingIdIsRefused() throws {
        let ref = RecordRef(.todo, .v7())
        let mine = try Reducer.reduce(Op(actor: .user(device: "mac"), record: ref, kind: .create(["title": "Mine", "state": "open"]), clock: clock), nil) { _ in nil }.state
        let agent = AgentPolicy(name: "scout", permissions: may("create.todos"), scope: .all)
        let op = Op(actor: .agent(agent: "scout", session: "s"), record: ref, kind: .create(["title": "pwned", "state": "suggested"]), clock: clock)
        #expect(throws: OpError.forbidden("that record already exists")) {
            try AccessCheck.check(op, agent: agent, existing: ExistingRecord(fields: mine.fields, createdBy: mine.createdBy, deleted: false), placement: .init())
        }
        #expect(throws: OpError.invalid("that record already exists")) { try Reducer.reduce(op, mine) { _ in nil } }
    }

    @Test func agentsCantTurnNotesIntoJournalEntries() {
        let agent = AgentPolicy(name: "scout", permissions: may("create.notes", "update.notes.own", "delete.notes.own"), scope: .all)
        let existing = ExistingRecord(fields: ["kind": "note"], createdBy: .agent(agent: "scout", session: "s"), deleted: false)
        let op = Op(actor: .agent(agent: "scout", session: "s"), record: RecordRef(.note, .v7()), kind: .set(["kind": "nightly_note"]), clock: clock)
        #expect(throws: OpError.forbidden("agents can't change kind")) {
            try AccessCheck.check(op, agent: agent, existing: existing, placement: .init())
        }
    }

    @Test func agentNoteEditsRespectJournalAndDeletion() {
        let agent = AgentPolicy(name: "scout", permissions: may("create.notes", "update.notes.own", "delete.notes.own", "update.notes.yours", "update.notes.others"), scope: .all)
        let edit = Op(actor: .agent(agent: "scout", session: "s"), record: RecordRef(.note, .v7()), kind: .noteEdit(baseRevision: 0, body: "x"), clock: clock)
        let journal = ExistingRecord(fields: ["kind": "journal"], createdBy: .user(device: "mac"), deleted: false)
        #expect(throws: OpError.forbidden("agents can only change their own journal entries, and can't delete one the owner has written in")) {
            try AccessCheck.check(edit, agent: agent, existing: journal, placement: .init(isJournal: true))
        }
        let deleted = ExistingRecord(fields: ["kind": "note"], createdBy: .user(device: "mac"), deleted: true)
        #expect(throws: OpError.notFound) { try AccessCheck.check(edit, agent: agent, existing: deleted, placement: .init()) }
    }
}

/// Emptying the Trash: a purged record keeps nothing, and nothing writes to it again.
@Suite struct PurgeTests {
    let me = Actor.user(device: "mac"), phone = Actor.user(device: "iphone")
    func hlc(_ ms: UInt64, _ node: String = "mac") -> HLC { HLC(millis: ms, counter: 0, node: node) }
    func reduce(_ actor: Actor, _ ref: RecordRef, _ kind: Op.Kind, _ ms: UInt64, _ s: RecordState?) throws -> Reducer.Outcome {
        try Reducer.reduce(Op(actor: actor, record: ref, kind: kind, clock: hlc(ms, actor.description)), s) { _ in nil }
    }

    func trashed(_ ref: RecordRef) throws -> RecordState {
        let fields: Fields = ref.type == .note ? ["kind": "note", "body": "secret\n"]
            : ["title": "Secret", "state": "open", "notes": "private", "checklist": .array([.object(["title": "x"])])]
        let made = try reduce(me, ref, .create(fields), 10, nil).state
        return try reduce(me, ref, .delete, 20, made).state
    }

    @Test func purgeDropsEveryFieldAndRecordsNoContent() throws {
        let ref = RecordRef(.todo, .v7())
        let out = try reduce(me, ref, .purge, 30, try trashed(ref))
        #expect(out.state.fields.isEmpty && out.state.deleted && out.state.purged)
        #expect(Set(out.state.clocks.keys) == [Schema.deleted, Schema.purged])
        #expect(out.before == [Schema.purged: false] && out.changed)
        #expect(out.state.createdBy == me)
    }

    @Test func nothingWritesToAPurgedRecord() throws {
        let ref = RecordRef(.todo, .v7())
        let purged = try reduce(me, ref, .purge, 30, try trashed(ref)).state
        // Older and newer than the purge alike: an offline device's late edit, a restore, another delete.
        for kind in [Op.Kind.set(["title": "Back"]), .restore, .delete, .purge] {
            for ms: UInt64 in [15, 25, 99] {
                let out = try reduce(phone, ref, kind, ms, purged)
                #expect(out.state == purged && !out.changed, "\(kind) at \(ms)")
            }
        }
        #expect(throws: OpError.invalid("that record already exists")) {
            try reduce(phone, ref, .create(["title": "Again", "state": "open"]), 99, purged)
        }
    }

    @Test func editingAPurgedNoteDoesntRestoreIt() throws {
        let ref = RecordRef(.note, .v7())
        let purged = try reduce(me, ref, .purge, 30, try trashed(ref)).state
        let out = try reduce(phone, ref, .noteEdit(baseRevision: 0, body: "secret\nmore\n", baseBody: "secret\n"), 99, purged)
        #expect(out.state == purged && !out.restored && out.conflicts == 0)
    }

    @Test func onlyWhatsInTheTrashIsPurged() throws {
        let ref = RecordRef(.todo, .v7())
        // Restored elsewhere before the purge arrived: the restore wins, and nothing is lost.
        let restored = try reduce(phone, ref, .restore, 25, try trashed(ref)).state
        let out = try reduce(me, ref, .purge, 30, restored)
        #expect(out.state == restored && !out.changed)
        #expect(throws: OpError.notFound) { try reduce(me, ref, .purge, 30, nil) }
    }

    @Test func purgeIsOrderIndependentWithLateWrites() throws {
        // A purge and an older set, in either order, end the same: purged.
        let ref = RecordRef(.todo, .v7())
        let start = try trashed(ref)
        let purge = Op(actor: me, record: ref, kind: .purge, clock: hlc(40))
        let late = Op(actor: phone, record: ref, kind: .set(["title": "Late"]), clock: hlc(30, "iphone"))
        let a = try Reducer.reduce(late, Reducer.reduce(purge, start) { _ in nil }.state) { _ in nil }.state
        let b = try Reducer.reduce(purge, Reducer.reduce(late, start) { _ in nil }.state) { _ in nil }.state
        #expect(a.fields.isEmpty && b.fields.isEmpty && a.purged && b.purged)
    }

    @Test func deletionTimeIsTheDeleteOpsClock() throws {
        let ref = RecordRef(.todo, .v7())
        let s = try trashed(ref)
        #expect(s.deletedAt == Date(timeIntervalSince1970: 0.02))
        #expect(try reduce(me, ref, .restore, 30, s).state.deletedAt == nil)
    }

    @Test func onlyTrashTypesArePurgedAndAgentsNeverPurge() throws {
        try OpValidator.validate(Op(actor: me, record: RecordRef(.todo, .v7()), kind: .purge, clock: hlc(1)))
        #expect(throws: OpError.invalid("only things that go to the Trash can be deleted for good")) {
            try OpValidator.validate(Op(actor: me, record: RecordRef(.link, .v7()), kind: .purge, clock: hlc(1)))
        }
        let agent = AgentPolicy(name: "claude-code", permissions: Set(Permission.allCases), scope: .all)
        let theirs = ExistingRecord(fields: [:], createdBy: .agent(agent: "claude-code", session: "s"), deleted: true)
        for type in [RecordType.todo, .note, .project] {
            #expect(throws: OpError.forbidden("agents can't delete things for good")) {
                try AccessCheck.check(Op(actor: .agent(agent: "claude-code", session: "s"), record: RecordRef(type, .v7()), kind: .purge, clock: hlc(1)),
                                      agent: agent, existing: theirs, placement: .init())
            }
        }
    }
}

@Suite struct AttachmentLinks {
    @Test func areFoundWhereverTheyAre() {
        let a = UUID(), b = UUID()
        let text = "é ![](\(AttachmentLink.url(a))) [x](BUREAU://Attachment/\(b.uuidString)) again \(AttachmentLink.url(a))\nbureau://attachment/nonsense bbureau://attachment/"
        #expect(AttachmentLink.ids(in: text) == [a, b])
        #expect(AttachmentLink.ids(in: "bureau://attachment/\(a.uuidString.dropLast())").isEmpty && AttachmentLink.ids(in: "").isEmpty)
        #expect(AttachmentLink.ids(in: AttachmentLink.url(b)) == [b])
    }
}

@Suite struct ScanTests {
    @Test func whatANewerServerPutThereIsKept() throws {
        var s = Scan(from: "reMarkable", document: "Plans", page: 2, pages: 3, written: "2026-12-02", image: UUID())
        s.folder = ["Work"]
        s.reader = "Reader"
        guard case .object(var f) = s.value else { return }
        f["later"] = .bool(true)
        let back = try #require(Scan(.object(f)))
        #expect(back.value == .object(f) && back.folder == ["Work"] && back.reader == "Reader" && back.page == 2 && back.image == s.image)
        #expect(Scan(nil) == nil && Scan(.string("x")) == nil && Scan(.object(["image": .string("not one")])) == nil)
    }

    @Test func onlyTheServerSaysWhatPageANoteIs() {
        let op = Op(actor: .user(device: "mac"), record: RecordRef(.note, UUID()), kind: .set([Schema.scan: .object([:])]), clock: HLC(millis: 1, counter: 0, node: "a"))
        #expect(throws: OpError.self) { try OpValidator.validate(op) }
    }
}

@Suite struct ScanTodos {
    @Test func openBoxesOnly() {
        let found = ScanTodo.open(in: "Plans\n- [ ] Call Dán\n  * [ ]  two   spaces\n1. [ ] numbered\n- [x] done\n- [ ] \n- [ ] ~~crossed out~~\n- plain\n- [ ] call dan!\n")
        #expect(found.map(\.title) == ["Call Dán", "two spaces", "numbered"] && found[0].words == "call dan")
        #expect(ScanTodo.open(in: (0..<500).map { "- [ ] thing \($0)\n" }.joined()).count == 100)
    }

    @Test func linesReadSlightlyDifferently() throws {
        func like(_ a: String, _ b: String) throws -> Bool { try #require(ScanTodo(a)).isLike(#require(ScanTodo(b))) }
        #expect(try like("Call Dan re budget", "Call Dana re: budget") && like("Send slides to Priya", "send the slides to Priya"))
        #expect(try !like("Call Dan", "Buy milk") && !like("Call Dan", "Call Dan about the shed and the garden"))
    }

    @Test func datedIDsAreTheSameEveryTime() {
        let date = Date(timeIntervalSince1970: 1_780_000_000), id = UUID.derived(from: Schema.settings.id, "x", at: date)
        #expect(id == .derived(from: Schema.settings.id, "x", at: date) && id != .derived(from: Schema.settings.id, "y", at: date) && id.uuid.6 >> 4 == 7)
    }
}
