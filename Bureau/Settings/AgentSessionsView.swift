import BureauCore
import BureauKit
import SwiftUI

/// What an agent did, a session at a time, and undoing one.
struct AgentSessionsView: View {
    let agent: String
    let library: Library
    @Environment(AppModel.self) private var app
    @State private var work: [AgentSessionWork]?
    /// Those the server hasn't undone yet.
    @State private var undoing: Set<UUID> = []
    @State private var problem: String?

    var body: some View {
        List {
            ForEach(work ?? []) { session in SessionSection(work: session, isUndoing: undoing.contains(session.id), library: library) { undo(session.id) } }
        }
        .overlay {
            if work?.isEmpty == true {
                ContentUnavailableView("Nothing yet", systemImage: "sparkles", description: Text("What \(AgentStyle.name(agent)) adds and changes will be listed here."))
            }
        }
        .navigationTitle("What It Did").navigationBarTitleDisplayMode(.inline)
        .onChange(of: library.snapshot, initial: true) { read() }
        .onChange(of: app.syncStatus) { read() }
        .refreshable { app.syncNow() }
        .alert("Couldn’t undo that session", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {} message: { Text(problem ?? "") }
    }

    private func read() {
        let new = library.agentWork(of: agent).filter { !$0.isEmpty || $0.session.undoneAt != nil }
        let waiting = Set(((try? library.store.pending(limit: .max)) ?? []).compactMap { op in if case .undoSession = op.kind { op.record.id } else { nil } })
        withAnimation(work == nil ? nil : Motion.rows(reduce: UIAccessibility.isReduceMotionEnabled)) { (work, undoing) = (new, waiting) }
    }

    private func undo(_ id: UUID) {
        library.reportingErrors(to: { problem = $0 }) { library.undoSession(id) }
        read()
    }
}

private struct SessionSection: View {
    let work: AgentSessionWork
    let isUndoing: Bool
    let library: Library
    let undo: () -> Void
    @State private var isAsking = false
    @State private var showsAll = false

    /// More than this are behind Show All.
    private static let few = 6

    var body: some View {
        // Headings, and what has since been deleted, have no row to open.
        let session = work.session, all = (work.made.map { ($0, false) } + work.changed.map { ($0, true) }).filter { SessionItem($0.0, library) != nil }
        // The server says what it undid a moment after it has.
        let isUndoing = isUndoing || session.undoneAt != nil && session.undone == nil
        let shown = showsAll || all.count <= Self.few + 1 ? all : Array(all.prefix(Self.few))
        Section {
            ForEach(shown, id: \.0) { ref, isChange in ItemRow(ref: ref, isChange: isChange, library: library) }
            ForEach(showsAll ? work.deleted : Array(work.deleted.prefix(Self.few)), id: \.self) { DeletedRow(item: $0) }
            if all.isEmpty, work.deleted.isEmpty, session.undoneAt == nil { Text("What it did has been deleted since.").foregroundStyle(Palette.muted) }
            if shown.count < all.count || !showsAll && work.deleted.count > Self.few { Button("Show All \(all.count + work.deleted.count)") { withAnimation { showsAll = true } } }
            if let undone = session.undoneAt, !isUndoing { undoneRow(undone) }
            if isUndoing {
                HStack(spacing: 10) { ProgressView(); Text("Undone once this syncs").foregroundStyle(Palette.muted) }
            } else if !all.isEmpty || !work.deleted.isEmpty || session.skipped.contains(where: { $0.reason.hasPrefix("built on") }) {
                Button("Undo Session…") { isAsking = true }
                    .confirmationDialog("Undo this session?", isPresented: $isAsking, titleVisibility: .visible) {
                        Button("Undo Session", role: .destructive, action: undo)
                    } message: { Text("What it made is deleted, and what it changed or deleted goes back. Anything you’ve changed or kept since stays as it is.") }
            }
        } header: {
            if let at = session.startedAt { Text(Self.when(at, library)) }
        }
    }

    private func undoneRow(_ at: Date) -> some View {
        let session = work.session
        return VStack(alignment: .leading, spacing: 6) {
            Label("You undid \(session.undone == 1 ? "1 change" : "\(session.undone ?? 0) changes")", systemImage: "arrow.uturn.backward").foregroundStyle(Palette.ink)
            if !session.skipped.isEmpty {
                Text("Left as they are:").font(.subheadline).foregroundStyle(Palette.muted)
                ForEach(session.skipped.prefix(20), id: \.self) { s in
                    Text("\(SessionItem(s.record, library)?.title ?? "Something deleted"): \(SessionWords.why(s.reason))").font(.subheadline).foregroundStyle(Palette.muted)
                }
                if session.skipped.count > 20 { Text("and \(session.skipped.count - 20) more").font(.subheadline).foregroundStyle(Palette.muted) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private static func when(_ at: Date, _ library: Library) -> String {
        DayText.logbook(Day(at, calendar: library.calendar), today: library.today, calendar: library.calendar) + ", " + DayText.time(at)
    }
}

enum SessionWords {
    /// Why the server left something of a session alone.
    static func why(_ reason: String) -> String {
        switch reason {
        case "kept": "you kept it"
        case "changed since": "changed since"
        case "conflicts with later changes": "the same lines changed later"
        case _ where reason.hasPrefix("built on"): "a later session went on from it. Undo that one first."
        default: reason
        }
    }
}

/// A to-do, note or project as it is now.
struct SessionItem {
    var title: String
    var symbol: String
    var tint: Color
    var isDone = false

    init?(_ ref: RecordRef, _ library: Library) {
        let s = library.snapshot
        switch ref.type {
        case .todo:
            guard let t = s.todo(ref.id) else { return nil }
            (title, symbol, tint, isDone) = (t.title.isEmpty ? "New To-Do" : t.title, t.isDone ? "checkmark.circle.fill" : "circle", t.isDone ? Palette.blue : Palette.checkBorder, t.isDone)
        case .note:
            guard let n = s.note(ref.id) else { return nil }
            (title, symbol, tint) = (n.displayTitle, "note.text", Palette.note)
        case .project:
            guard let p = s.project(ref.id) else { return nil }
            (title, symbol, tint) = (p.title.isEmpty ? "New Project" : p.title, "circle.circle", Palette.blue)
        default: return nil
        }
    }
}

/// What it put in the Trash, which has nowhere to go to.
private struct DeletedRow: View {
    let item: AgentSessionWork.Deleted
    @ScaledMetric private var icon: CGFloat = 24

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "trash").foregroundStyle(Palette.metaIcon).frame(width: icon).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).foregroundStyle(Palette.ink).lineLimit(3)
                Text("Deleted, in the Trash").font(.subheadline).foregroundStyle(Palette.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ItemRow: View {
    let ref: RecordRef
    let isChange: Bool
    let library: Library
    @Environment(\.showFromSettings) private var show
    @ScaledMetric private var icon: CGFloat = 24

    var body: some View {
        if let item = SessionItem(ref, library) {
            Button { show(ref.id) } label: {
                HStack(spacing: 12) {
                    Image(systemName: item.symbol).foregroundStyle(item.tint).frame(width: icon).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).foregroundStyle(Palette.ink).lineLimit(3)
                        Text((isChange ? "Changed" : "Added") + (item.isDone ? ", now done" : "")).font(.subheadline).foregroundStyle(Palette.muted)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
