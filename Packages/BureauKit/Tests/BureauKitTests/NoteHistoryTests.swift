import BureauClient
import BureauCore
import BureauEngine
import Foundation
import Observation
import Testing
@testable import BureauKit

struct LocalRevisions: RevisionSource {
    let server: ServerStore
    let principal: Principal
    func revisions(_ request: RevisionsRequest) async throws -> RevisionsResponse {
        do { return try server.revisions(request, as: principal) } catch OpError.outOfScope { throw SealedClient.Failure.server(status: 404, error: HistoryRequest.noRecord) }
    }
    func revision(_ request: RevisionRequest) async throws -> RevisionResponse { try server.revision(request, as: principal) }
}

@Suite @MainActor struct NoteHistory {
    @Test func diffsShowLinesAndWords() {
        let d = NoteDiff(from: "# Plan\n\nBook the inn by Friday\nCall Sam\nlast\n", to: "# Plan\n\nBook the hotel by Friday\nlast\nPack\n")
        #expect(d.lines.map(\.kind) == [.same, .same, .removed, .removed, .added, .same, .added])
        #expect(d.added == 2 && d.removed == 2)
        #expect(d.lines[2].spans == [.init(text: "Book the ", changed: false), .init(text: "inn", changed: true), .init(text: " by Friday", changed: false)])
        #expect(d.lines[4].spans.map(\.changed) == [false, true, false] && d.lines[4].text == "Book the hotel by Friday")
        #expect(d.lines[3].spans == [.init(text: "Call Sam", changed: true)])
        #expect(d.lines.map(\.oldNumber) == [1, 2, 3, 4, nil, 5, nil] && d.lines.map(\.newNumber) == [1, 2, nil, nil, 3, 4, 5])
        #expect(NoteDiff(from: "a\n", to: "a\n").isEmpty && NoteDiff(from: "", to: "").lines.isEmpty)
        #expect(NoteDiff(from: "a", to: "a\n").lines.map(\.text) == ["a", "a"], "only the line ending differs")
        #expect(NoteDiff(from: "completely different words here", to: "nothing of it left").lines.allSatisfy { $0.spans.allSatisfy(\.changed) })
    }

    @Test func aChangeIsSummedUpInAFewWords() {
        #expect(NoteDiff(from: "a\nb\n", to: "a\nc\n").summary == "changed a line")
        #expect(NoteDiff(from: "a\n", to: "a\n\nb\nc\n").summary == "added 2 lines")
        #expect(NoteDiff(from: "a\nb\n", to: "a\n").summary == "removed a line")
        #expect(NoteDiff(from: "| a | b |\n", to: "| a | c |\n").summary == "changed a table row")
        #expect(NoteDiff(from: "a\nb\n", to: "a\n\nb\n").summary == "changed the spacing")
    }

    @Test func longUnchangedStretchesFold() {
        let old = (1...30).map { "line \($0)\n" }.joined(), d = NoteDiff(from: old, to: old.replacingOccurrences(of: "line 15\n", with: "line fifteen\n"))
        let shape = d.sections().map { section -> Int in switch section { case .lines(let l): l.count; case .unchanged(let l): -l.count } }
        #expect(shape == [-12, 6, -13])
        // Tens of thousands of lines on both sides don't hang or fill memory.
        let huge = NoteDiff(from: (0..<9_000).map { "a\($0)\n" }.joined(), to: (0..<9_000).map { "b\($0)\n" }.joined())
        #expect(huge.added == 9_000 && huge.removed == 9_000)
    }

    @Test func reviewsShowAtOnceAndSettleAfterSync() async throws {
        let server = try ServerStore(), mac = try SyncDevice("mac", server: server), library = Library(store: mac.store)
        let note = try #require(library.addNote("Plan", body: "one\ntwo\nthree\n")), ref = RecordRef(.note, note)
        let policy = AgentPolicy(name: "scout", permissions: may("read.notes", "update.notes.yours", "update.notes.others"), scope: .all)
        let source = LocalRevisions(server: server, principal: .device(name: "mac", scope: .all))
        let model = NoteHistoryModel(note: note, library: library, source: source)
        await model.load()
        #expect(model.phase == .loaded && model.items.isEmpty, "not on the server yet")
        await mac.engine.syncNow()
        for (i, body) in ["one\nTWO\nthree\n", "one\nTWO\nTHREE\n"].enumerated() {
            let op = Op(actor: .agent(agent: "scout", session: "s"), record: ref, kind: .noteEdit(baseRevision: Int64(i), body: body),
                        clock: HLC(millis: HybridClock.systemMillis(), counter: 0, node: "agent"))
            #expect(try server.push([op], as: .agent(policy, session: "s"))[op.id]?.seq != nil)
        }
        await mac.engine.syncNow()
        library.reload()
        await model.syncChanged()
        #expect(model.items.map(\.name) == ["scout", "scout", "mac"] && model.items.map(\.canUndo) == [true, true, false])
        #expect(try await model.diff(for: 2).lines.filter { $0.kind != .same }.map(\.text) == ["three", "THREE"])

        model.keep(2)
        model.keep(0)   // mine: nothing to keep
        #expect(model.items.map(\.review) == [.kept, .unreviewed, nil] && model.items.map(\.isWaiting) == [true, false, false])
        model.undoRemaining(of: .agent(agent: "scout", session: "s"))
        #expect(model.items.map(\.review) == [.kept, .undone, nil])
        #expect(library.snapshot.note(note)?.unreviewed == 2 && library.snapshot.note(note).map { library.toReview($0).edits } == 0, "decided here before the server hears of it")
        #expect(library.snapshot.note(note)?.body == "one\nTWO\nTHREE\n", "the server does the undoing")
        await mac.engine.syncNow()
        library.reload()
        await model.syncChanged()
        #expect(library.snapshot.note(note)?.body == "one\ntwo\nTHREE\n")
        #expect(model.items.map(\.id) == [3, 2, 1, 0] && model.items.map(\.review) == [nil, .kept, .undone, nil] && model.items.allSatisfy { !$0.isWaiting })
        #expect(library.agentSessions().map(\.agent) == ["scout"] && model.unreviewedSessions.isEmpty)
    }

    /// Older pages come slowly, or not at all.
    private struct SlowPages: RevisionSource {
        let real: LocalRevisions
        let fails: Bool
        func revisions(_ request: RevisionsRequest) async throws -> RevisionsResponse {
            if request.before != nil {
                try await Task.sleep(for: .milliseconds(30))
                if fails { throw URLError(.notConnectedToInternet) }
            }
            return try await real.revisions(request)
        }
        func revision(_ request: RevisionRequest) async throws -> RevisionResponse { try await real.revision(request) }
    }

    @Test(arguments: [false, true]) func undoingAllReachesOlderPagesOrUndoesNothing(offline: Bool) async throws {
        let server = try ServerStore(), mac = try SyncDevice("mac", server: server), library = Library(store: mac.store)
        let note = try #require(library.addNote("Plan", body: "0\n")), ref = RecordRef(.note, note)
        await mac.engine.syncNow()
        let policy = AgentPolicy(name: "scout", permissions: may("read.notes", "update.notes.yours", "update.notes.others"), scope: .all)
        for i in 1...7 {
            let op = Op(actor: .agent(agent: "scout", session: "s\(i % 2)"), record: ref, kind: .noteEdit(baseRevision: Int64(i - 1), body: "\(i)\n"),
                        clock: HLC(millis: HybridClock.systemMillis(), counter: 0, node: "agent"))
            #expect(try server.push([op], as: .agent(policy, session: "s\(i % 2)"))[op.id]?.seq != nil)
        }
        await mac.engine.syncNow()
        library.reload()
        let source = SlowPages(real: LocalRevisions(server: server, principal: .device(name: "mac", scope: .all)), fails: offline)
        let model = NoteHistoryModel(note: note, library: library, pageSize: 2, source: source)
        await model.load()
        #expect(model.items.count == 2)
        // The list is reading the next page as it's asked for.
        async let scrolling: Void = model.loadMore()
        while !model.isLoadingMore { await Task.yield() }
        let done = await model.undoRemaining(ofAgent: "scout")
        await scrolling
        #expect(done == !offline)
        let waiting = try mac.store.pending().count
        let order = try mac.store.pending().compactMap { if case .review(let id, .undo) = $0.kind { id } else { nil } }
        #expect(order == order.sorted(by: >), "newest first, across sessions")
        #expect(waiting == (offline ? 0 : 7) && model.items.count { $0.review == .undone } == waiting)
    }

    /// Holds an older page back until told, so the newest can be read again meanwhile.
    private actor HeldPages: RevisionSource {
        let real: LocalRevisions
        private var held: CheckedContinuation<Void, Never>?
        private var holds = true
        var isHolding: Bool { held != nil }
        init(real: LocalRevisions) { self.real = real }
        func release() { held?.resume(); held = nil }
        func revisions(_ request: RevisionsRequest) async throws -> RevisionsResponse {
            let page = try await real.revisions(request)
            if request.before != nil, holds { holds = false; await withCheckedContinuation { held = $0 } }
            return page
        }
        func revision(_ request: RevisionRequest) async throws -> RevisionResponse { try await real.revision(request) }
    }

    @Test func anEditArrivingWhileOlderOnesLoadLeavesNoGap() async throws {
        let server = try ServerStore(), mac = try SyncDevice("mac", server: server), library = Library(store: mac.store)
        let note = try #require(library.addNote("Plan", body: "0\n")), ref = RecordRef(.note, note)
        await mac.engine.syncNow()
        let policy = AgentPolicy(name: "scout", permissions: may("read.notes", "update.notes.yours", "update.notes.others"), scope: .all)
        func edit(_ i: Int) throws {
            let op = Op(actor: .agent(agent: "scout", session: "s"), record: ref, kind: .noteEdit(baseRevision: Int64(i - 1), body: "\(i)\n"),
                        clock: HLC(millis: HybridClock.systemMillis(), counter: 0, node: "agent"))
            #expect(try server.push([op], as: .agent(policy, session: "s"))[op.id]?.seq != nil)
        }
        for i in 1...6 { try edit(i) }
        await mac.engine.syncNow()
        library.reload()
        let source = HeldPages(real: LocalRevisions(server: server, principal: .device(name: "mac", scope: .all)))
        let model = NoteHistoryModel(note: note, library: library, pageSize: 2, source: source)
        await model.load()
        async let older: Void = model.loadMore()
        while await !source.isHolding { await Task.yield() }
        try edit(7)
        await model.load()
        await source.release()
        await older
        while model.hasMore { await model.loadMore() }
        #expect(model.items.map(\.id) == [7, 6, 5, 4, 3, 2, 1, 0])

        // Deciding tells whoever shows the count, though the note itself is as it was.
        await mac.engine.syncNow()
        library.reload()
        let told = Told(), shown = try #require(library.snapshot.note(note))
        withObservationTracking { _ = library.toReview(shown) } onChange: { told.isTold = true }
        model.keep(7)
        #expect(told.isTold && library.toReview(shown).edits == 6)
    }
}
