import AppKit
import BureauCore
import BureauKit
import Observation

/// The open note's History, read when it's asked for or when there's something to review, and where in the page the
/// changes I haven't reviewed are.
@Observable
final class NoteReview {
    enum Changes { case loaded(NoteDiff), failed(String) }

    let history: NoteHistoryModel
    /// Whether there's a server to ask at all.
    private(set) var isConnected: Bool
    /// What each revision shown changed. A revision never changes, so neither does this.
    private(set) var changes: [Int64: Changes] = [:]
    /// Agents' sessions, for undoing a whole one. Empty on a device without the whole library.
    private(set) var sessions: [AgentSession] = []

    @ObservationIgnored weak var editor: NoteEditor?
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private let library: Library
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var loading: Set<Int64> = []
    @ObservationIgnored private var marking: Task<Void, Never>?

    init(_ note: UUID, library: Library, app: AppModel? = nil, source: (any RevisionSource)? = nil) {
        (self.library, self.app) = (library, app)
        isConnected = source != nil || app?.revisionSource != nil
        history = NoteHistoryModel(note: note, library: library, source: source ?? CurrentSource(app: app))
    }

    // MARK: Reading

    func start() async {
        if let app { isConnected = app.revisionSource != nil }
        isStarted = true
        await history.load()
        await refresh()
    }

    /// Something synced.
    func syncChanged() async {
        guard isStarted else { return }
        await history.syncChanged()
        await refresh()
    }

    func loadMore() async {
        await history.loadMore()
        await refresh()
    }

    /// After a decision, and whenever the list is read again.
    private func refresh() async {
        sessions = library.agentSessions()
        for item in history.items where item.revision.kind == .edit && item.review == .unreviewed { await load(item.id) }
        mark()
    }

    func load(_ id: Int64, again: Bool = false) async {
        switch changes[id] {
        case .loaded?: return
        case .failed? where !again: return
        default: break
        }
        guard loading.insert(id).inserted else { return }
        defer { loading.remove(id); mark() }
        do { changes[id] = .loaded(try await history.diff(for: id)) } catch {
            // The card scrolled away, or History was opened meanwhile: it's asked for again when it's needed.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            changes[id] = .failed(HistoryWords.couldntLoadChange)
        }
    }

    // MARK: Deciding

    func keep(_ id: Int64) { history.keep(id); mark() }

    func undo(_ id: Int64) {
        editor?.flush()
        history.undo(id)
        mark()
    }

    /// Fetching a version to use, or older edits to undo.
    private(set) var isBusy = false

    /// A version's whole text. nil, once the note has said so, when it can't be had.
    func text(of item: NoteHistoryModel.Item) async -> String? {
        do { return try await history.text(of: item.id) } catch {
            editor?.problem = HistoryWords.couldntLoadVersion
            return nil
        }
    }

    /// An earlier version, or one set aside, in place of the note's text.
    func use(_ item: NoteHistoryModel.Item) async {
        guard !isBusy, let editor else { return }
        isBusy = true
        defer { isBusy = false }
        let was = editor.text
        guard let text = await text(of: item) else { return }
        // It may have been dismissed, or something typed, while it loaded.
        if item.revision.kind == .conflict, history.items.first(where: { $0.id == item.id })?.canKeep != true { return }
        guard editor.text == was else { return editor.problem = HistoryWords.changedMeanwhile }
        guard editor.use(text) else { return editor.problem = "This version couldn’t be put in the note. Try again." }
        if item.revision.kind == .conflict { keep(item.id) }
    }

    /// Agents with changes here still to review.
    var agents: [String] {
        var seen: Set<String> = []
        return history.unreviewedSessions.compactMap(\.agentName).filter { seen.insert($0).inserted }
    }

    /// All of one agent's, older pages of the list too.
    func undoRemaining(of agent: String) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        editor?.flush()
        if await !history.undoRemaining(ofAgent: agent) { editor?.problem = HistoryWords.couldntUndoAll }
        mark()
    }

    func session(of actor: Actor) -> AgentSession? {
        guard let id = actor.sessionID else { return nil }
        return sessions.first { $0.session == id && $0.agent == actor.agentName }
    }

    func undoSession(_ id: UUID) {
        editor?.flush()
        library.undoSession(id)
    }

    // MARK: In the page

    /// The text changed: what's marked has moved with it, but may not be the same words any more.
    func textChanged() {
        guard !history.unreviewedSessions.isEmpty else { return }
        marking?.cancel()
        marking = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { mark() }
        }
    }

    /// Marks the words agents wrote that I haven't reviewed, where that's certain: on a line that's still exactly as the
    /// agent left it, and the only one like it.
    private func mark() {
        guard let editor else { return }
        // Once an input method has finished: until then the page isn't the note.
        guard !editor.page.hasMarkedText() else { return textChanged() }
        let waiting = history.items.filter { $0.revision.kind == .edit && $0.review == .unreviewed }
        var tints: [NoteLayoutManager.Tint] = []
        if !waiting.isEmpty {
            var places: [String: Int?] = [:]
            let s = editor.page.string as NSString
            s.enumerateSubstrings(in: NSRange(location: 0, length: s.length), options: .byLines) { line, range, _, _ in
                guard let line, !line.allSatisfy(\.isWhitespace) else { return }
                places[line] = .some(places[line] == nil ? range.location : nil)
            }
            for item in waiting {
                guard case .loaded(let diff)? = changes[item.id] else { continue }
                for line in diff.lines where line.kind == .added && NoteImages.image(in: line.text) == nil {
                    guard case .some(.some(var at)) = places[line.text] else { continue }
                    for span in line.joined {
                        let length = span.text.utf16.count
                        if span.changed, !span.text.allSatisfy(\.isWhitespace) { tints.append(.init(range: NSRange(location: at, length: length), agent: item.name)) }
                        at += length
                    }
                }
            }
        }
        // Newest first: a line changed twice belongs to the last to change it.
        var taken = IndexSet()
        tints = tints.filter { t in
            guard let r = Range(t.range), !taken.intersects(integersIn: r) else { return false }
            taken.insert(integersIn: r)
            return true
        }.sorted { $0.range.location < $1.range.location }
        guard tints != editor.page.marks.tints else { return }
        editor.page.marks.tints = tints
        editor.page.needsDisplay = true
    }
}

/// The server as it's connected now, since the connection can change while a note stays open.
private struct CurrentSource: RevisionSource {
    weak let app: AppModel?

    private func source() async throws -> any RevisionSource {
        guard let source = await app?.revisionSource else { throw URLError(.notConnectedToInternet) }
        return source
    }
    func revisions(_ request: RevisionsRequest) async throws -> RevisionsResponse { try await source().revisions(request) }
    func revision(_ request: RevisionRequest) async throws -> RevisionResponse { try await source().revision(request) }
}

extension NoteDiff.Line {
    /// Its spans, with the space between two changed words counted as changed too, so a phrase is marked as one.
    var joined: [NoteDiff.Span] {
        var out: [NoteDiff.Span] = []
        for (i, span) in spans.enumerated() {
            let isGap = !span.changed && span.text.allSatisfy(\.isWhitespace) && i > 0 && i + 1 < spans.count && spans[i - 1].changed && spans[i + 1].changed
            var span = span
            if isGap { span.changed = true }
            if out.last?.changed == span.changed { out[out.count - 1].text += span.text } else { out.append(span) }
        }
        return out
    }
}
