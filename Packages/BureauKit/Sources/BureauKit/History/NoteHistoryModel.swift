import BureauClient
import BureauCore
import BureauEngine
import Foundation
import Observation

/// Where a note's revisions come from. `SealedClient` is the real one.
public protocol RevisionSource: Sendable {
    func revisions(_ request: RevisionsRequest) async throws -> RevisionsResponse
    func revision(_ request: RevisionRequest) async throws -> RevisionResponse
}

extension SealedClient: RevisionSource {}

/// A note's History, for a view: its revisions and conflict copies, newest first, what changed in each, and keeping or
/// undoing an agent's changes. Reviewing works offline; reading needs the server.
@MainActor
@Observable
public final class NoteHistoryModel {
    public struct Item: Identifiable, Hashable, Sendable {
        public var id: Int64 { revision.id }
        public var revision: Revision
        /// What I made of it, counting decisions not synced yet. nil for my own changes.
        public var review: Revision.Review?
        /// My decision hasn't reached the server.
        public var isWaiting: Bool
        /// The device or agent that wrote it.
        public var name: String
        public var isThisDevice: Bool
        public var canKeep: Bool { review == .unreviewed || review == .conflict }
        public var canUndo: Bool { revision.kind == .edit && review != nil && review != .undone }
    }

    public let note: UUID
    public private(set) var phase: HistoryModel.Phase = .loading
    public private(set) var items: [Item] = []
    public private(set) var isLoadingMore = false
    public var hasMore: Bool { next != nil }

    private let library: Library
    private let source: (any RevisionSource)?
    private let pageSize: Int
    private var revisions: [Revision] = []
    private var next: Int64?
    private var generation = 0
    @ObservationIgnored private var texts: [Int64: RevisionResponse] = [:]
    /// The note's last change when last read, to know when to read again. nil when it wasn't there.
    @ObservationIgnored private var seen: Int64?

    /// - Parameter source: the server; nil when there's none.
    public init(note: UUID, library: Library, pageSize: Int = 50, source: (any RevisionSource)?) {
        (self.note, self.library, self.pageSize, self.source) = (note, library, pageSize, source)
    }

    private var ref: RecordRef { RecordRef(.note, note) }

    /// Reads the newest page. Call when the inspector opens.
    public func load() async {
        generation += 1
        let mine = generation
        seen = marks()
        guard let source else { phase = .offline; return }
        if revisions.isEmpty { phase = .loading }
        do {
            // As many as are shown, since an older one's review may have changed.
            let page = try await source.revisions(RevisionsRequest(note: note, limit: min(200, max(pageSize, revisions.count))))
            guard mine == generation else { return }
            revisions = page.revisions
            next = page.next
            // An older page asked for while this was on its way continues the list from before it, and would leave a gap.
            generation += 1
            phase = .loaded
        } catch {
            guard mine == generation, !Self.isCancellation(error) else { return }
            forget(ifGone: error)
            phase = HistoryModel.phase(for: error)
        }
        rebuild()
    }

    public func loadMore() async {
        guard let source, let from = next, !isLoadingMore else { return }
        let mine = generation
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await source.revisions(RevisionsRequest(note: note, before: from, limit: pageSize))
            guard mine == generation else { return }
            revisions += page.revisions
            next = page.next
            phase = .loaded
        } catch {
            guard mine == generation, !Self.isCancellation(error) else { return }
            forget(ifGone: error)
            phase = HistoryModel.phase(for: error)
        }
        rebuild()
    }

    /// Reads again if the note has changed. Call when anything syncs.
    public func syncChanged() async {
        if marks() != seen { await load() } else { rebuild() }
    }

    private func marks() -> Int64? { (try? library.store.record(ref))?.seq }

    private func forget(ifGone error: any Error) {
        guard case SealedClient.Failure.server(404, HistoryRequest.noRecord) = error else { return }
        (revisions, next, texts) = ([], nil, [:])
    }

    private func rebuild() {
        var decided: [Int64: Op.ReviewDecision] = [:]
        // Oldest first, so the last decision stands. One the server has but whose result hasn't come back counts too.
        for op in ((try? library.store.unconfirmed(for: ref)) ?? []) {
            if case .review(let id, let decision) = op.kind { decided[id] = decision }
        }
        let me = library.store.actor
        items = revisions.map { r in
            let decision = r.review == nil ? nil : decided[r.id]
            let name = switch r.actor { case .user(let device): device; case .agent(let agent, _): agent; case .system: "Bureau" }
            let review: Revision.Review? = switch decision { case .keep?: .kept; case .undo?: .undone; case nil: r.review }
            return Item(revision: r, review: review, isWaiting: decision != nil, name: name, isThisDevice: r.actor == me)
        }
    }

    // MARK: Text

    /// A revision's whole text, to show or to copy from.
    public func text(of id: Int64) async throws -> String { try await fetch(id).body }

    /// What a revision changed. For a conflict copy: how it differs from the note as it was then.
    public func diff(for id: Int64) async throws -> NoteDiff {
        let r = try await fetch(id)
        return await Task.detached(priority: .userInitiated) { NoteDiff(from: r.previous ?? "", to: r.body) }.value
    }

    private func fetch(_ id: Int64) async throws -> RevisionResponse {
        if let known = texts[id] { return known }
        guard let source else { throw URLError(.notConnectedToInternet) }
        let r = try await source.revision(RevisionRequest(note: note, id: id))
        texts[id] = r   // a revision's text never changes
        return r
    }

    // MARK: Review

    /// Marks an agent's change kept, or a conflict copy dealt with.
    public func keep(_ id: Int64) { decide(id, .keep) }

    /// Reverses an agent's change in the note as it is now. If later changes overlap, the note stays as it is and the
    /// text from before the change arrives as a conflict copy. The note changes once the server has done it.
    public func undo(_ id: Int64) { decide(id, .undo) }

    private func decide(_ id: Int64, _ decision: Op.ReviewDecision) {
        guard let item = items.first(where: { $0.id == id }), decision == .undo ? item.canUndo : item.canKeep else { return }
        // What's typed and not saved yet is part of the text it's undone in.
        library.saveNotes()
        _ = library.run { try library.store.perform(.review(revision: id, decision: decision), on: ref) }
        rebuild()
    }

    /// The agent sessions with changes to this note still unreviewed, for "Undo remaining edits".
    public var unreviewedSessions: [Actor] {
        var seen: Set<Actor> = []
        return items.filter { $0.revision.kind == .edit && $0.review == .unreviewed }.map(\.revision.actor).filter { seen.insert($0).inserted }
    }

    /// Undoes, newest first, every change of a session to this note that I haven't kept or undone.
    public func undoRemaining(of session: Actor) {
        for item in items where item.revision.actor == session && item.revision.kind == .edit && item.review == .unreviewed { undo(item.id) }
    }

    /// Undoes every change of an agent to this note that I haven't kept or undone, those on pages not read yet too.
    /// Returns false, having undone nothing, when the older ones can't be read.
    public func undoRemaining(ofAgent agent: String) async -> Bool {
        // As the server counts them, before decisions still on their way there. More here than that means the note hasn't caught up
        // with the server, so it can't say how many there are.
        while hasMore, items.count(where: { $0.revision.kind == .edit && $0.revision.review == .unreviewed }) != library.snapshot.note(note)?.unreviewed {
            guard !Task.isCancelled else { return false }
            // The list may be reading them already.
            if isLoadingMore { try? await Task.sleep(for: .milliseconds(50)); continue }
            await loadMore()
            if phase != .loaded || revisions.isEmpty { return false }
        }
        // Newest first, whichever session made each: one undone before a later one on the same lines would conflict with it.
        let ids = items.filter { $0.revision.kind == .edit && $0.review == .unreviewed && $0.revision.actor.agentName == agent }.map(\.id)
        library.saveNotes()
        // The library says so if this fails.
        _ = library.run { for id in ids { try library.store.perform(.review(revision: id, decision: .undo), on: ref) } }
        rebuild()
        return true
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}

/// One run of an agent: everything it changed under one session id.
public struct AgentSession: Identifiable, Hashable, Sendable {
    public struct Skipped: Hashable, Sendable {
        public var record: RecordRef
        /// `kept`, `changed since`, `conflicts with later changes` or `built on by a later session` (of the same agent:
        /// undo that one first, then this one again).
        public var reason: String
    }

    public var id: UUID
    public var agent: String
    public var session: String
    public var startedAt: Date?
    /// When I last undid it, how many changes that undid, and which it left alone. nil until the server has done it.
    public var undoneAt: Date?
    public var undone: Int?
    public var skipped: [Skipped]

    init?(_ s: RecordState) {
        guard s.ref.type == .session, !s.deleted, let agent = s.fields["agent"]?.string, let session = s.fields["session"]?.string else { return nil }
        id = s.ref.id
        (self.agent, self.session) = (agent, session)
        startedAt = s.fields["startedAt"]?.string.flatMap(ISO.date)
        undoneAt = s.fields["undoneAt"]?.string.flatMap(ISO.date)
        undone = s.fields["undone"]?.int.map(Int.init)
        let lines: [String] = if case .array(let a)? = s.fields["skipped"] { a.compactMap(\.string) } else { [] }
        skipped = lines.compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, let record = Schema.parseRef(parts[0]) else { return nil }
            return Skipped(record: record, reason: parts[1])
        }
    }
}

public extension Library {
    /// Agents' sessions that changed something, newest first. Only a device with the whole library has them.
    func agentSessions() -> [AgentSession] {
        ((try? store.records(.session)) ?? []).compactMap(AgentSession.init).sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
    }

    /// Undoes everything a session did that I haven't kept or changed since. The server does it: what was undone
    /// arrives with the next pull, and `AgentSession.skipped` says what was left.
    func undoSession(_ id: UUID) {
        guard let session = agentSessions().first(where: { $0.id == id }) else { return }
        saveNotes()
        _ = run { try store.perform(.undoSession(session.session), on: RecordRef(.session, id)) }
    }
}
