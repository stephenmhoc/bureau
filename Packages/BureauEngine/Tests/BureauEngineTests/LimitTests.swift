import BureauCore
import Foundation
import Testing
@testable import BureauEngine

/// Daily limits, and the entry that says Nightly wrote none.
@Suite struct Limits {
    let server = try! ServerStore()
    static let zone = TimeZone(identifier: "America/New_York")!

    func at(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

    func act(_ kind: Op.Kind, on ref: RecordRef = RecordRef(.todo, .v7()), as name: String = "scout", session: String = "s1",
             limits: AgentLimits = AgentLimits(suggestions: 2, needsYou: 1), at now: Date, op id: UUID = .v7()) throws -> OpResult {
        let policy = AgentPolicy(name: name, permissions: Set(Permission.allCases), scope: .all, limits: limits)
        let op = Op(id: id, actor: .agent(agent: name, session: session), record: ref, kind: kind,
                    clock: HLC(millis: UInt64(now.timeIntervalSince1970 * 1000), counter: 0, node: "agent"))
        return try #require(try server.push([op], as: .agent(policy, session: session), now: now)[op.id])
    }

    func suggestion(_ title: String) -> Op.Kind { .create(["title": .string(title), "state": "suggested"]) }
    func flag(_ title: String) -> Op.Kind { .create(["title": .string(title), "state": "open", "needsYou": true]) }

    @Test func eachKindHasItsOwnCountThatStartsAgainAtMyMidnight() throws {
        try server.setTimeZone(Self.zone, now: at("2026-12-20T12:00:00Z"))
        // Ten in the evening in New York, which is the next day in UTC.
        let evening = at("2026-12-22T03:00:00Z")
        let over = OpResult.rejected(code: "limit_reached", reason: "limit reached: suggestions")
        #expect(try act(suggestion("a"), at: evening).seq != nil)
        #expect(try act(suggestion("b"), session: "s2", at: evening).seq != nil)
        let retried = UUID.v7()
        #expect(try act(suggestion("c"), session: "s3", at: evening, op: retried) == over, "another session is the same agent")
        #expect(try act(flag("d"), at: evening).seq != nil, "counted apart")
        #expect(try act(flag("e"), at: evening) == .rejected(code: "limit_reached", reason: "limit reached: needs_you"))
        #expect(try act(suggestion("a"), as: "other", at: evening).seq != nil)
        #expect(try server.usage(of: "scout", now: evening) == AgentUsage(day: "2026-12-21", suggestions: 2, needsYou: 1, blockedSuggestions: 1, blockedNeedsYou: 1))
        // Nothing of what was refused is kept.
        #expect(try !server.appliedOps().contains { if case .create(let f) = $0.kind { ["c", "e"].contains(f["title"]?.string) } else { false } })

        let midnight = at("2026-12-22T05:00:01Z")
        #expect(try act(suggestion("c"), session: "s3", at: midnight, op: retried).seq != nil, "the same op may succeed tomorrow")
        #expect(try server.usage(of: "scout", now: midnight) == AgentUsage(day: "2026-12-22", suggestions: 1))
    }

    @Test func changingATodoToNeedMeCountsAndOtherChangesDont() throws {
        let now = at("2026-12-22T12:00:00Z"), ref = RecordRef(.todo, .v7())
        #expect(try act(suggestion("a"), on: ref, at: now).seq != nil)
        #expect(try act(.set(["needsYou": true]), on: ref, at: now + 1).seq != nil)
        #expect(try act(.set(["needsYou": true, "title": "b"]), on: ref, at: now + 2).seq != nil, "it already did")
        #expect(try act(.set(["needsYou": false]), on: ref, at: now + 3).seq != nil)
        #expect(try act(.set(["needsYou": true]), on: ref, at: now + 4) == .rejected(code: "limit_reached", reason: "limit reached: needs_you"), "it would notify me again")
        // Deleting what it made doesn't give any back.
        #expect(try act(.delete, on: ref, at: now + 5).seq != nil)
        #expect(try server.usage(of: "scout", now: now) == AgentUsage(day: "2026-12-22", suggestions: 1, needsYou: 1, blockedNeedsYou: 1))
        #expect(try act(suggestion("z"), limits: AgentLimits(suggestions: 0, needsYou: 0), at: now).seq == nil)
    }

    @Test func aNightWithoutAnEntryIsNotedOnce() throws {
        try server.setTimeZone(Self.zone, now: at("2026-12-20T12:00:00Z"))
        let made = at("2026-12-20T12:00:00Z"), before = at("2026-12-22T11:59:00Z"), after = at("2026-12-22T12:01:00Z")
        #expect(try !server.noteMissedNightly(since: made, now: before), "six in the morning there")
        #expect(try !server.noteMissedNightly(since: at("2026-12-22T10:00:00Z"), now: after), "made in the night")
        #expect(try server.noteMissedNightly(since: made, now: after))
        #expect(try !server.noteMissedNightly(since: made, now: after + 600))
        try server.setTimeZone(TimeZone(identifier: "America/Chicago")!, now: after + 700)
        #expect(try !server.noteMissedNightly(since: made, now: after + 7200), "nor again in another zone")
        try server.setTimeZone(Self.zone, now: after + 7300)
        let entry = try #require(try server.allRecords().first { $0.ref.type == .note })
        #expect(entry.fields["kind"] == "journal" && entry.createdBy == .system(job: "nightly-check"))
        #expect(entry.fields["body"]?.string?.contains("note you left") == false)
        // The next night there's an entry, just before midnight.
        let written = try act(.create(["kind": "journal", "title": "Night", "body": "x"]), on: RecordRef(.note, .v7()), as: Nightly.agent, at: at("2026-12-23T04:50:00Z"))
        #expect(written.seq != nil)
        #expect(try !server.noteMissedNightly(since: made, now: after + 86_400))
        #expect(try server.noteMissedNightly(since: made, now: after + 2 * 86_400), "which doesn't count for the night after")
    }

    @Test func onlyTheJournalCountsAsAnEntry() throws {
        try server.setTimeZone(Self.zone, now: at("2026-12-20T12:00:00Z"))
        #expect(try act(.create(["kind": "note", "title": "Aside", "body": "x"]), on: RecordRef(.note, .v7()), as: Nightly.agent, at: at("2026-12-22T09:00:00Z")).seq != nil)
        #expect(try server.noteMissedNightly(since: at("2026-12-20T12:00:00Z"), now: at("2026-12-22T12:01:00Z")))
    }

    @Test func theSameEntryTwiceInARowIsTheFirst() throws {
        let entry = Op.Kind.create(["kind": "journal", "title": "Night", "body": "x"]), now = at("2026-12-22T09:00:00Z"), first = RecordRef(.note, .v7())
        #expect(try act(entry, on: first, as: Nightly.agent, at: now).seq != nil)
        guard case .rejected("duplicate", let reason) = try act(entry, on: RecordRef(.note, .v7()), as: Nightly.agent, at: now + 60) else { Issue.record("made twice"); return }
        #expect(reason.hasSuffix(first.id.uuidString.lowercased()))
    }

    @Test func nightsTurnAtSeven() {
        #expect(Nightly.night(at: at("2026-12-22T11:59:00Z"), in: Self.zone) == "2026-12-22")
        #expect(Nightly.night(at: at("2026-12-22T12:00:00Z"), in: Self.zone) == "2026-12-23")
        #expect(Nightly.due("2026-12-22", in: Self.zone) == at("2026-12-22T12:00:00Z"))
        #expect(Nightly.noteID("2026-12-22") == Nightly.noteID("2026-12-22") && Nightly.noteID("2026-12-22") != Nightly.noteID("2026-12-23"))
    }
}
