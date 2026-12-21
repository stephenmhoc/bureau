import BureauClient
import BureauCore
import Foundation
import Observation

/// One record's History, for a view: changes still waiting on this device, then the server's pages, newest first.
/// Read only.
@MainActor
@Observable
public final class HistoryModel {
    public typealias Fetch = @Sendable (HistoryRequest) async throws -> HistoryResponse

    public enum Phase: Equatable, Sendable {
        case loading
        case loaded
        /// Not connected to a server, or it can't be reached.
        case offline
        case failed(String)
    }

    public let record: RecordRef
    public private(set) var phase: Phase = .loading
    /// What to show whatever the phase: at least the changes not synced yet.
    public private(set) var items: [HistoryItem] = []
    public private(set) var isLoadingMore = false
    public var hasMore: Bool { next != nil && phase == .loaded }

    private let library: Library
    private let fetch: Fetch?
    private var entries: [HistoryEntry] = []
    private var next: Int64?
    private var purged = false
    /// Bumped by each load, so an answer to an older one is dropped.
    private var generation = 0
    private let pageSize: Int
    /// This record's changes waiting to be sent, as last shown.
    private var waiting: [UUID] = []
    private var failedLoadingMore = false

    /// - Parameter fetch: asks the server; nil when there's none to ask.
    public init(record: RecordRef, library: Library, pageSize: Int = 50, fetch: Fetch?) {
        self.record = record
        self.library = library
        self.pageSize = pageSize
        self.fetch = fetch
        rebuild()
    }

    /// Reads again if this record's changes waiting to sync have changed. Call when anything syncs.
    public func syncChanged() async {
        if ((try? library.store.unsent(for: record)) ?? []).map(\.id) != waiting { await load() }
    }

    /// Tries again whatever failed.
    public func retry() async {
        if failedLoadingMore { await loadMore() } else { await load() }
    }

    /// Reads the newest page. Older pages already read stay.
    public func load() async {
        generation += 1
        let mine = generation
        rebuild()
        guard let fetch else { phase = .offline; return }
        if entries.isEmpty { phase = .loading }
        do {
            let page = try await fetch(HistoryRequest(record: record, limit: pageSize))
            guard mine == generation else { return }
            let known = Set(entries.map(\.id))
            if page.purged == purged, page.entries.contains(where: { known.contains($0.id) }) {
                entries = page.entries.filter { !known.contains($0.id) } + entries
            } else {
                entries = page.entries
                next = page.next
            }
            purged = page.purged
            phase = .loaded
            failedLoadingMore = false
        } catch {
            guard mine == generation, !Self.isCancellation(error) else { return }
            failedLoadingMore = false
            forget(ifGone: error)
            phase = Self.phase(for: error)
        }
        rebuild()
    }

    /// Reads the next, older page.
    public func loadMore() async {
        guard let fetch, let from = next, !isLoadingMore else { return }
        let mine = generation
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await fetch(HistoryRequest(record: record, before: from, limit: pageSize))
            guard mine == generation else { return }
            entries += page.entries
            next = page.next
            purged = page.purged
            phase = .loaded
            failedLoadingMore = false
        } catch {
            guard mine == generation, !Self.isCancellation(error) else { return }
            failedLoadingMore = true
            forget(ifGone: error)
            phase = Self.phase(for: error)
        }
        rebuild()
    }

    /// The server no longer shows this record to this device: what it said before goes too.
    private func forget(ifGone error: Error) {
        guard case SealedClient.Failure.server(404, HistoryRequest.noRecord) = error else { return }
        entries = []
        next = nil
    }

    private func rebuild() {
        let store = library.store
        var titles: [RecordRef: String?] = [:]
        let text = HistoryText(me: store.actor, now: library.now(), calendar: library.calendar) { ref in
            if let known = titles[ref] { return known }
            let title = (try? store.record(ref))?.fields["title"]?.string
            titles[ref] = .some(title)
            return title
        }
        // The server may have one already whose answer hasn't arrived here.
        let known = Set(entries.map(\.id))
        let unsent = (try? store.unsent(for: record)) ?? []
        waiting = unsent.map(\.id)
        items = unsent.filter { !known.contains($0.id) }.map(text.item(unsent:)) + entries.map { text.item($0, type: record.type, purged: purged) }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    static func phase(for error: Error) -> Phase {
        switch error {
        case SealedClient.Failure.server(404, HistoryRequest.noRecord):
            // Not on the server yet: made here and still waiting, which `items` shows.
            return .loaded
        case SealedClient.Failure.server(404, _):
            return .failed("The server needs an update before it can show History.")
        case SealedClient.Failure.server(401, _):
            return .failed("The server didn't accept this device. Set it up again.")
        case SealedClient.Failure.server(426, _):
            return .failed("The server needs a newer version of Bureau.")
        case SealedClient.Failure.rateLimited:
            return .failed("The server asked Bureau to slow down. Try again in a moment.")
        case is URLError, SealedClient.Failure.transport:
            return .offline
        default:
            return .failed("History couldn't be loaded.")
        }
    }
}
