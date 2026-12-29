import BureauCore
import BureauKit
import SwiftUI

/// Whose history a window is showing.
struct HistoryTarget: Identifiable, Equatable {
    let record: RecordRef
    let title: String
    var id: RecordRef { record }
}

extension WindowModel {
    /// What Items › History… is about: the one open or selected to-do; with nothing selected, the project or area shown.
    var historyRecord: RecordRef? {
        if list == .trash, !isSearching {
            guard selection.count == 1, let id = selection.first else { return nil }
            return library.trashedLists().first { $0.id == id }?.ref ?? RecordRef(.todo, id)
        }
        if targets.count == 1, let id = targets.first { return RecordRef(.todo, id) }
        guard targets.isEmpty, draft == nil, !isSearching, noteEditor == nil else { return nil }
        switch list {
        case .project(let id): return RecordRef(.project, id)
        case .area(let id): return RecordRef(.area, id)
        case .folder(let id): return RecordRef(.folder, id)
        default: return nil
        }
    }

    func showHistory(of record: RecordRef? = nil) {
        guard let record = record ?? historyRecord else { return }
        popover = nil
        // From the store, since the snapshot leaves out what's in the Trash.
        let title = (try? library.store.record(record))?.fields["title"]?.string ?? ""
        history = HistoryTarget(record: record, title: title)
    }
}

/// Every change to a to-do, project or area, newest first: who, when, what, and what didn't take effect. Read only.
struct HistorySheet: View {
    let target: HistoryTarget
    let connected: Bool
    @State private var history: HistoryModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    init(target: HistoryTarget, history: HistoryModel, connected: Bool) {
        self.target = target
        self.connected = connected
        _history = State(initialValue: history)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("History").font(.headline)
                if !target.title.isEmpty {
                    Text(target.title).foregroundStyle(Palette.muted).lineLimit(1)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
            HistoryList(history: history, connected: connected)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.pane)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 460, height: 480)
        .onExitCommand { dismiss() }
        // Read again when what's waiting to sync changes, so "Not synced yet" goes once it has.
        .onChange(of: app.syncStatus.unconfirmed) { Task { await history.syncChanged() } }
        .task { await history.load() }
    }
}

struct HistoryList: View {
    let history: HistoryModel
    /// Whether there's a server to ask at all.
    let connected: Bool

    var body: some View {
        if history.items.isEmpty {
            switch history.phase {
            case .loading:
                ProgressView().controlSize(.small)
            case .loaded:
                ContentUnavailableView("No History", systemImage: "clock.arrow.circlepath", description: Text("Nothing has been recorded for this yet."))
            case .offline:
                ContentUnavailableView {
                    Label("History Needs a Connection", systemImage: "wifi.slash")
                } description: {
                    Text(offlineReason)
                } actions: {
                    if connected { retry }
                }
            case .failed(let reason):
                ContentUnavailableView {
                    Label("Can't Show History", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(reason)
                } actions: {
                    retry
                }
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(history.items) { item in
                        HistoryRow(item: item)
                        if item.id != history.items.last?.id { Divider().padding(.leading, 20) }
                    }
                    ending
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var offlineReason: String {
        connected ? "Bureau can't reach your server." : "Connect Bureau to your server in Settings."
    }

    private var retry: some View { Button("Try Again") { Task { await history.retry() } } }

    /// What comes after the rows: older ones, or why there aren't any.
    @ViewBuilder private var ending: some View {
        switch history.phase {
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(14)
        case .loaded:
            if history.hasMore {
                Button("Show Earlier Changes") { Task { await history.loadMore() } }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textButton)
                    .disabled(history.isLoadingMore)
                    .frame(maxWidth: .infinity)
                    .padding(14)
            }
        case .offline:
            problem("History needs a connection. \(offlineReason)", canRetry: connected)
        case .failed(let reason):
            problem(reason, canRetry: true)
        }
    }

    private func problem(_ text: String, canRetry: Bool) -> some View {
        VStack(spacing: 8) {
            Text(text).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
            if canRetry { retry }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity)
        .padding(16)
    }
}

/// One change: what it did, then who and when, in the style of a to-do's meta line.
private struct HistoryRow: View {
    let item: HistoryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(item.lines.enumerated()), id: \.offset) { _, line in
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.text)
                        .font(.system(size: 13))
                        .foregroundStyle(line.status == .applied ? Palette.ink : Palette.muted)
                    if let note = line.note {
                        Label(note, systemImage: line.status == .superseded ? "xmark.circle" : "equal.circle")
                            .labelStyle(.tightIcon)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if case .agent(let name, _) = item.actor {
                    AgentBadge(name: name)
                } else {
                    Text(item.isThisDevice ? "\(item.name) (this Mac)" : item.name).fontWeight(.semibold)
                }
                Text(item.time)
                if item.notSynced {
                    Label("Not synced yet", systemImage: "arrow.triangle.2.circlepath").labelStyle(.tightIcon)
                } else if let synced = item.synced {
                    Label(synced, systemImage: "arrow.triangle.2.circlepath").labelStyle(.tightIcon)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.muted)
            .lineLimit(1)
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }
}

/// Presents a window's History sheet.
struct HistoryPresenter: ViewModifier {
    @Bindable var model: WindowModel
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.sheet(item: $model.history) { target in
            let fetch = app.historyFetch
            HistorySheet(target: target, history: HistoryModel(record: target.record, library: model.library, fetch: fetch), connected: fetch != nil)
        }
    }
}
