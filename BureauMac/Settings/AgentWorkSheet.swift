import BureauCore
import BureauKit
import SwiftUI

/// What It Did: an agent's sessions, newest first, with what each made and changed, to go to or to undo at once.
struct AgentWorkSheet: View {
    let agent: String
    let library: Library
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var sessions: [AgentSessionWork]?
    @State private var undoing: AgentSession?
    /// Asked for, and not done by the server yet.
    @State private var asked: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("What \(AgentStyle.name(agent)) Did").font(.headline)
                Text("Each time it ran, and what’s still there from it. For an agent on the web, chats less than 30 minutes apart count as one.").foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.pane)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 520, height: 540)
        .onExitCommand { dismiss() }
        .onChange(of: library.snapshot, initial: true) { read() }
        // Sessions aren't in the snapshot.
        .onChange(of: app.syncStatus.lastSynced) { read() }
        .alert("Undo everything \(AgentStyle.name(agent)) did in this session?", isPresented: Binding(get: { undoing != nil }, set: { if !$0 { undoing = nil } }), presenting: undoing) { session in
            Button("Undo Session", role: .destructive) { library.undoSession(session.id); read() }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("What it made goes to the Trash, and what it changed or deleted goes back to how it was. What you’ve kept or changed since stays as it is.")
        }
    }

    private func read() {
        let now = library.agentWork(of: agent)
        asked = Set(now.map(\.id).filter { id in
            ((try? library.store.unconfirmed(for: RecordRef(.session, id))) ?? []).contains { if case .undoSession = $0.kind { true } else { false } }
        })
        sessions = now
    }

    @ViewBuilder private var content: some View {
        if let sessions, sessions.isEmpty {
            ContentUnavailableView("Nothing Yet", systemImage: "sparkles", description: Text("What it adds and changes shows here."))
        } else if let sessions {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sessions) { work in
                        SessionRow(work: work, library: library, isUndoing: asked.contains(work.id), show: show) { undoing = work.session }
                        if work.id != sessions.last?.id { Divider().padding(.horizontal, 20) }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func show(_ ref: RecordRef) {
        dismiss()
        app.run({ $0.follow(.record(ref.id)) }, openWindow: OpenedLinks.openMain)
    }
}

private struct SessionRow: View {
    let work: AgentSessionWork
    let library: Library
    let isUndoing: Bool
    let show: (RecordRef) -> Void
    let undo: () -> Void
    @State private var showsAll = false
    private static let few = 6

    var body: some View {
        let session = work.session
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(session.startedAt.map { NoteDates.moment($0, library) } ?? "Some time ago").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                Text(AgentWorkWords.summary(work)).font(.system(size: 12)).foregroundStyle(Palette.muted)
                Spacer(minLength: 8)
                if isUndoing { Text("Undone once this syncs").font(.system(size: 12)).foregroundStyle(Palette.muted) }
                else if session.undoneAt == nil || !work.isEmpty { Button("Undo Session…", action: undo).controlSize(.small) }
            }
            let rows = work.made.map { ($0, "Made") } + work.changed.map { ($0, "Changed") } + work.deleted.map { ($0.ref, "Deleted") }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(showsAll ? rows : Array(rows.prefix(Self.few)), id: \.0) { ref, did in RecordRow(ref: ref, did: did, library: library) { show(ref) } }
                if rows.count > Self.few {
                    Button(showsAll ? "Show Fewer" : "Show All \(rows.count)") { showsAll.toggle() }
                        .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.textButton).padding(.leading, 8).padding(.top, 5)
                }
            }
            .padding(.horizontal, -8)
            if !isUndoing, session.undone != nil { undone(session) }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func undone(_ session: AgentSession) -> some View {
        let n = session.undone ?? 0
        VStack(alignment: .leading, spacing: 4) {
            Label("Undone: \(n) change\(n == 1 ? "" : "s")" + (session.skipped.isEmpty ? "" : ". These stayed as they are:"), systemImage: "arrow.uturn.backward")
                .labelStyle(.tightIcon).foregroundStyle(Palette.muted)
            ForEach(session.skipped, id: \.self) { s in
                Text("\(Text(AgentWorkWords.title(s.record, library)).foregroundStyle(Palette.ink)) \(AgentWorkWords.why(s.reason))")
                    .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true).padding(.leading, 15)
            }
        }
        .font(.system(size: 12))
    }
}

private struct RecordRow: View {
    let ref: RecordRef, did: String
    let library: Library
    let show: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: show) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(ref.type == .note ? Palette.note : Palette.metaIcon).frame(width: 15)
                Text(AgentWorkWords.title(ref, library)).font(.system(size: 13)).foregroundStyle(Palette.ink).lineLimit(1)
                Spacer(minLength: 8)
                Text(did).font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 8).frame(height: 25)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.pill).opacity(hovering ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(did == "Deleted")
        .onHover { hovering = $0 && did != "Deleted" }
        .help(did == "Deleted" ? "In the Trash" : "Show in Bureau")
    }

    private var symbol: String {
        switch ref.type {
        case .note: "note.text"
        case .project: "circle"
        default: library.snapshot.todo(ref.id)?.isDone == true ? "checkmark.square" : "square"
        }
    }
}

enum AgentWorkWords {
    /// "Made 3 to-dos and a note, changed 2"
    static func summary(_ work: AgentSessionWork) -> String {
        func count(_ type: RecordType, _ one: String, _ many: String) -> String? {
            let n = work.made.count { $0.type == type }
            return n == 0 ? nil : n == 1 ? "a \(one)" : "\(n) \(many)"
        }
        let made = [count(.project, "project", "projects"), count(.todo, "to-do", "to-dos"), count(.note, "note", "notes")].compactMap(\.self)
        let parts = (made.isEmpty ? [] : ["made " + made.formatted(.list(type: .and))]) + (work.changed.isEmpty ? [] : ["changed \(work.changed.count)"])
            + (work.deleted.isEmpty ? [] : ["deleted \(work.deleted.count)"])
        if parts.isEmpty { return work.session.undoneAt == nil ? "Changed since, or gone" : "" }
        return parts.joined(separator: ", ").capitalizedFirst
    }

    @MainActor static func title(_ ref: RecordRef, _ library: Library) -> String {
        if let note = library.snapshot.note(ref.id) { return note.displayTitle }
        // From the store only for what's in the Trash.
        let title = library.snapshot.todo(ref.id)?.title ?? library.snapshot.project(ref.id)?.title ?? (try? library.store.record(ref))?.fields["title"]?.string ?? ""
        return title.isEmpty ? "Untitled" : title
    }

    /// After its title: why undoing a session left it.
    static func why(_ reason: String) -> String {
        switch reason {
        case "kept": "is as you kept it."
        case "changed since": "has changed since."
        case "conflicts with later changes": "has later changes in the same place."
        case "built on by a later session": "was changed again in a later session. Undo that one first, then this one."
        default: "was left alone."
        }
    }
}
