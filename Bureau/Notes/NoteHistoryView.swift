import BureauCore
import BureauKit
import SwiftUI

/// A note's History: what agents changed, to keep or undo, what was changed in two places at once, and every earlier version.
struct NoteHistoryView: View {
    let editor: NoteEditor
    let history: NoteHistoryModel
    let close: () -> Void
    @Environment(Library.self) private var library
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    /// The agent whose changes are about to be undone.
    @State private var undoing: String?
    @State private var isFetching = false
    @State private var couldntFetch = false
    @State private var path: [NoteHistoryModel.Item] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !history.items.isEmpty { trouble }
                    ForEach(Entry.grouped(history.items, calendar: library.calendar)) { entry in
                        if let item = entry.review { ReviewCard(item: item, history: history, editor: editor) { path.append(item) } } else { MineCard(items: entry.items) }
                    }
                    if history.hasMore, history.phase == .loaded {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
                            .task(id: history.items.count) { await history.loadMore() }
                    } else if history.hasMore { trouble }
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 20)
                .animation(Motion.rows(reduce: reduceMotion), value: history.items)
            }
            .overlay { if history.items.isEmpty { empty } }
            .safeAreaBar(edge: .bottom) { remaining }
            .background(Palette.tray)
            .navigationTitle("History").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark", role: .close, action: close) } }
            .navigationDestination(for: NoteHistoryModel.Item.self) { VersionView(item: $0, history: history, editor: editor, close: close) }
        }
        .task { await history.load() }
        .alert("Couldn’t undo them all", isPresented: $couldntFetch) {} message: { Text("Older edits couldn’t be read, so nothing was undone. Try again when you’re online.") }
        .onChange(of: app.syncStatus.lastSynced) { Task { await history.syncChanged() } }
    }

    // MARK: When there's nothing to show

    @ViewBuilder private var empty: some View {
        switch history.phase {
        case .loading: ProgressView("Loading History").foregroundStyle(Palette.muted)
        case .loaded: ContentUnavailableView("No history yet", systemImage: "clock", description: Text("It starts once this note has synced."))
        case .offline:
            ContentUnavailableView { Label("You’re offline", systemImage: "icloud.slash") } description: { Text("History is kept on your server, and shows when Bureau can reach it.") } actions: { again }
        case .failed(let why): ContentUnavailableView { Label("Couldn’t load History", systemImage: "exclamationmark.triangle") } description: { Text(why) } actions: { again }
        }
    }

    private var again: some View { Button("Try Again") { Task { await history.load() } }.buttonStyle(.bordered).buttonBorderShape(.capsule) }

    /// Over what was read before.
    @ViewBuilder private var trouble: some View {
        let words: String? = switch history.phase { case .offline: "You’re offline. What you decide is sent later."; case .failed(let why): why; default: nil }
        if let words {
            HStack(spacing: 10) {
                Text(words).font(.footnote).foregroundStyle(Palette.muted)
                Spacer(minLength: 0)
                Button("Try Again") { Task { await history.load() } }.font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: All of an agent's at once

    @ViewBuilder private var remaining: some View {
        // One has an Undo of its own.
        let left = history.items.filter { $0.revision.kind == .edit && $0.review == .unreviewed }.map(\.name)
        let agents = left.reduce(into: [String]()) { out, name in if !out.contains(name), left.count(where: { $0 == name }) > 1 { out.append(name) } }
        if !agents.isEmpty {
            VStack(spacing: 6) {
                ForEach(agents.prefix(2), id: \.self) { agent in
                    Button { undoing = agent } label: {
                        Text("Undo \(agent)’s Remaining Edits").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                            .multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).disabled(isFetching)
                    .confirmationDialog("Undo every edit by \(agent) that you haven’t kept?", isPresented: Binding(get: { undoing == agent }, set: { if !$0 { undoing = nil } }), titleVisibility: .visible) {
                        Button("Undo Edits", role: .destructive) { undoAll(of: agent) }
                    }
                }
                if !textSize.isAccessibilitySize { Text("Edits you kept stay as they are").font(.caption).foregroundStyle(Palette.muted) }
            }
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
    }

    private func undoAll(of agent: String) {
        isFetching = true
        Task {
            // The oldest may be further back than has been read.
            let wanted = library.snapshot.note(editor.id)?.unreviewed ?? 0
            while history.hasMore, history.items.count(where: { $0.revision.kind == .edit && $0.revision.review == .unreviewed }) < wanted {
                // The list may be reading them already.
                if history.isLoadingMore { try? await Task.sleep(for: .milliseconds(50)); continue }
                await history.loadMore()
                if history.phase != .loaded { (isFetching, couldntFetch) = (false, true); return }
            }
            for session in history.unreviewedSessions where session.agentName == agent { history.undoRemaining(of: session) }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            isFetching = false
        }
    }

    /// A change to review, or a run of my own on one device in one day.
    struct Entry: Identifiable {
        var items: [NoteHistoryModel.Item]
        var id: Int64 { items[0].id }
        var review: NoteHistoryModel.Item? { items[0].review == nil && items[0].revision.actor.agentName == nil ? nil : items[0] }

        static func grouped(_ items: [NoteHistoryModel.Item], calendar: Calendar) -> [Entry] {
            var out: [Entry] = []
            for item in items {
                let new = Entry(items: [item])
                if new.review == nil, let last = out.last, last.review == nil, last.items[0].name == item.name, calendar.isDate(last.items[0].revision.made, inSameDayAs: item.revision.made) {
                    out[out.count - 1].items.append(item)
                } else { out.append(new) }
            }
            return out
        }
    }
}

/// One change to look at.
private struct ReviewCard: View {
    let item: NoteHistoryModel.Item
    let history: NoteHistoryModel
    let editor: NoteEditor
    let show: () -> Void
    @Environment(Library.self) private var library
    @State private var diff: NoteDiff?
    @State private var failed = false

    private var isCopy: Bool { item.revision.kind == .conflict }
    private var isOpen: Bool { item.canKeep }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowLayout(spacing: 8, lineSpacing: 4, minLineHeight: 22) {
                if isCopy {
                    Label("Changed in two places", systemImage: "arrow.triangle.branch").fontWeight(.semibold).foregroundStyle(Palette.ink)
                } else {
                    AgentBadge(name: item.name)
                    Text(item.review == nil ? "wrote this note" : diff?.summary ?? "changed the text").foregroundStyle(Palette.ink)
                }
                Text(HistoryDate.text(item.revision.made, library)).foregroundStyle(Palette.muted)
            }
            .font(.subheadline)
            if isCopy {
                Text("This version, from \(item.isThisDevice ? "this device" : item.name), couldn’t be merged with the note, so it was set aside. Green is what only it has.")
                    .font(.footnote).foregroundStyle(Palette.muted)
            }
            if item.review != nil { change }
            actions
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(Palette.trayRow)
            if isOpen { shape.strokeBorder(isCopy ? Palette.star.opacity(0.6) : AgentStyle.color(item.name).opacity(0.4), lineWidth: 1.5) }
        }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contextMenu { Button("Show Whole Version", systemImage: "doc.text", action: show) }
        .task { if item.review != nil, diff == nil { await load() } }
        .accessibilityElement(children: .contain)
    }

    private func load() async {
        failed = false
        do { diff = try await history.diff(for: item.id) } catch { if !Task.isCancelled { failed = true } }
    }

    @ViewBuilder private var change: some View {
        if let diff { DiffView(diff: diff) } else if failed {
            Button("Couldn’t load this change. Try Again") { Task { await load() } }.font(.footnote.weight(.medium))
        } else {
            RoundedRectangle(cornerRadius: 6).fill(Palette.pill).frame(height: 40).accessibilityLabel("Loading")
        }
    }

    @ViewBuilder private var actions: some View {
        switch item.review {
        case .unreviewed where isCopy:
            buttons {
                Button("Use This Version") { Task { await use() } }.buttonStyle(.borderedProminent)
                Button("Dismiss") { history.keep(item.id) }.buttonStyle(.bordered).tint(Palette.ink)
            }
        case .unreviewed:
            buttons {
                Button("Keep") { history.keep(item.id) }.buttonStyle(.borderedProminent)
                Button("Undo") { history.undo(item.id) }.buttonStyle(.bordered).tint(Palette.ink)
            }
        case .conflict:
            Text("This couldn’t be undone, because the same lines changed later. The text from before it was set aside as a version of its own.").font(.footnote).foregroundStyle(Palette.muted)
            buttons { Button("Keep It") { history.keep(item.id) }.buttonStyle(.bordered).tint(Palette.ink) }
        case .kept:
            HStack {
                status(isCopy ? "Dealt with" : "You kept this", "checkmark", Color(light: Color(hex: 0x1F7A36), dark: Palette.syncGreen))
                Spacer(minLength: 8)
                if item.canUndo { Button("Undo") { history.undo(item.id) }.font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted).buttonStyle(.plain).contentShape(Rectangle().inset(by: -10)) }
            }
        case .undone: status(item.isWaiting ? "Undone once this syncs" : "You undid this", "arrow.uturn.backward", Palette.muted)
        case nil: EmptyView()
        }
    }

    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        FlowLayout(spacing: 8, lineSpacing: 8) { content() }.buttonBorderShape(.capsule).font(.subheadline.weight(.semibold))
    }

    private func status(_ words: String, _ symbol: String, _ color: Color) -> some View {
        Label(words, systemImage: symbol).font(.footnote.weight(.semibold)).foregroundStyle(color)
    }

    private func use() async {
        guard let text = try? await history.text(of: item.id) else { failed = true; return }
        editor.use(text)
        history.keep(item.id)
    }
}

/// My own edits, in a line: "12 edits on macbook". It opens to each of them.
private struct MineCard: View {
    let items: [NoteHistoryModel.Item]
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(Motion.rows(reduce: reduceMotion)) { isOpen.toggle() } } label: {
                HStack(spacing: 8) {
                    Text(words).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").imageScale(.small).rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            if isOpen {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            HStack {
                                Text(DayText.time(item.revision.made)).foregroundStyle(Palette.ink)
                                Spacer()
                                Text("Show").foregroundStyle(Palette.textButton)
                            }
                            .padding(.vertical, 9).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 6)
                .transition(.opacity)
            }
        }
        .font(.subheadline).foregroundStyle(Palette.muted)
        .padding(.horizontal, 6).padding(.vertical, 6)
    }

    private var words: String {
        let day = Day(items[0].revision.made, calendar: library.calendar), ago = day.days(until: library.today, calendar: library.calendar)
        let when = ago <= 0 ? "today" : ago == 1 ? "yesterday" : DayText.edited(items[0].revision.made, today: library.today, calendar: library.calendar)
        return "Your \(items.count == 1 ? "edit" : "\(items.count) edits") on \(items[0].isThisDevice ? "this device" : items[0].name), \(when)"
    }
}

/// One version, whole.
private struct VersionView: View {
    let item: NoteHistoryModel.Item
    let history: NoteHistoryModel
    let editor: NoteEditor
    let close: () -> Void
    @Environment(Library.self) private var library
    @State private var lines: [String]?
    @State private var failed = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(Array((lines ?? []).enumerated()), id: \.offset) { _, line in
                    Text(DiffView.shown(line).isEmpty ? " " : DiffView.shown(line)).font(.system(.body, design: .serif)).foregroundStyle(Palette.ink).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
        }
        .overlay {
            if failed {
                ContentUnavailableView { Label("Couldn’t load this version", systemImage: "icloud.slash") } actions: { Button("Try Again") { Task { await load() } }.buttonStyle(.bordered).buttonBorderShape(.capsule) }
            } else if lines == nil { ProgressView() }
        }
        .background(Palette.pane)
        .navigationTitle(HistoryDate.text(item.revision.made, library)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Copy Text", systemImage: "document.on.document") { UIPasteboard.general.string = lines?.joined(separator: "\n") }
                    Button("Use This Version", systemImage: "arrow.uturn.backward") {
                        guard let lines else { return }
                        editor.use(lines.joined(separator: "\n"))
                        if item.revision.kind == .conflict { history.keep(item.id) }
                        close()
                    }
                }
                .disabled(lines == nil)
            }
        }
        .task { await load() }
    }

    private func load() async {
        failed = false
        do { lines = try await history.text(of: item.id).components(separatedBy: "\n") } catch { if !Task.isCancelled { failed = true } }
    }
}

/// The lines a change touched: what went in red, struck through, and what came in green.
struct DiffView: View {
    let diff: NoteDiff
    @State private var showsAll = false
    private static let few = 10, most = 400

    var body: some View {
        let lines = diff.lines.filter { $0.kind != .same && !$0.text.allSatisfy(\.isWhitespace) }, shown = lines.prefix(showsAll ? Self.most : lines.count <= Self.few + 2 ? lines.count : Self.few)
        VStack(alignment: .leading, spacing: 5) {
            ForEach(shown) { line in
                Text(Self.text(line)).font(.system(.callout, design: .serif)).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("\(line.kind == .added ? "Added" : "Removed"): \(Self.shown(line.text))")
            }
            if shown.count < lines.count {
                if showsAll { Text("And \(lines.count - shown.count) more lines").font(.footnote).foregroundStyle(Palette.muted) } else {
                    Button("Show All \(lines.count) Lines") { showsAll = true }.font(.footnote.weight(.semibold))
                }
            }
        }
    }

    private static let red = Color(light: Color(hex: 0xB3261E), dark: Color(hex: 0xFF8A80)), green = Color(light: Color(hex: 0x17602B), dark: Color(hex: 0x8FE0A4))
    private static let paleGreen = Color(light: Color(hex: 0xDDF3E1), dark: Color(hex: 0x1F4A2C))

    /// An image's line says so, not its address.
    static func shown(_ line: String) -> String { NoteImages.image(in: line).map { $0.alt.isEmpty ? "Image" : "Image: \($0.alt)" } ?? line }

    private static func text(_ line: NoteDiff.Line) -> AttributedString {
        let spans = NoteImages.image(in: line.text) == nil ? line.spans.map { ($0.text, $0.changed) } : [(shown(line.text), true)]
        return spans.reduce(into: AttributedString()) { out, span in
            var part = AttributedString(span.0)
            if !span.1 { part.foregroundColor = Palette.muted } else if line.kind == .removed {
                part.foregroundColor = red
                part.strikethroughStyle = Text.LineStyle.single
            } else {
                part.foregroundColor = green
                part.backgroundColor = paleGreen
            }
            out += part
        }
    }
}

private enum HistoryDate {
    /// "3:12pm", "Yesterday, 3:12pm", "Dec 3, 3:12pm".
    static func text(_ date: Date, _ library: Library) -> String {
        let day = DayText.edited(date, today: library.today, calendar: library.calendar), time = DayText.time(date)
        return day == time ? time : "\(day), \(time)"
    }
}
