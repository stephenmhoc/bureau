import AppKit
import BureauCore
import BureauKit
import SwiftUI

/// The open note's History, beside the page: every change to its text, newest first, with agents' to keep or undo.
struct NoteHistoryPanel: View {
    static let width: CGFloat = 312

    let editor: NoteEditor
    @Environment(Library.self) private var library
    @State private var undoing: AgentSession?

    private var review: NoteReview { editor.review }
    private var history: NoteHistoryModel { review.history }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("History").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.ink)
                Spacer()
                if let last = history.items.first { Text(NoteDates.moment(last.revision.made, library)).font(.system(size: 11.5)).foregroundStyle(Palette.muted) }
            }
            .padding(.horizontal, 17).padding(.top, 15).padding(.bottom, 9)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if !review.agents.isEmpty { undoAll }
        }
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.pane)
                .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
        }
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.rim, lineWidth: 0.5) }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous).inset(by: -30))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("History")
        .alert("Undo everything \(undoing?.agent ?? "") did in this session?", isPresented: Binding(get: { undoing != nil }, set: { if !$0 { undoing = nil } })) {
            Button("Undo Session", role: .destructive) { if let undoing { review.undoSession(undoing.id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This also undoes its changes to other notes and to-dos. What you’ve kept or changed since stays as it is.")
        }
    }

    @ViewBuilder private var content: some View {
        if history.items.isEmpty {
            if let words = HistoryWords.empty(history.phase, isConnected: review.isConnected) {
                nothing(words.title, words.symbol, words.why, canRetry: history.phase != .loaded && review.isConnected)
            } else { ProgressView().controlSize(.small) }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { row in
                        if let item = row.items.first, row.isCard {
                            RevisionCard(item: item, review: review) { undoing = $0 }
                        } else {
                            MyEdits(items: row.items, review: review)
                        }
                    }
                    ending
                }
                .padding(.horizontal, 13).padding(.top, 3).padding(.bottom, 16)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
        }
    }

    private func nothing(_ title: String, _ symbol: String, _ why: String, canRetry: Bool = false) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(.tertiary)
            Text(title).fontWeight(.semibold).foregroundStyle(Palette.ink)
            Text(why).foregroundStyle(Palette.muted)
            if canRetry { Button(HistoryWords.tryAgain) { Task { await review.start() } }.padding(.top, 3) }
        }
        .font(.system(size: 12))
        .multilineTextAlignment(.center)
        .padding(24)
    }

    /// After the last one read: more, or why there isn't.
    @ViewBuilder private var ending: some View {
        switch history.phase {
        case .loading: ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        case .loaded:
            if history.hasMore {
                Button("Show Earlier Changes") { Task { await review.loadMore() } }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.textButton)
                    .disabled(history.isLoadingMore)
                    .frame(maxWidth: .infinity)
            }
        case .offline: problem(HistoryWords.stillOffline, canRetry: review.isConnected)
        case .failed(let why): problem(why, canRetry: true)
        }
    }

    private func problem(_ why: String, canRetry: Bool) -> some View {
        VStack(spacing: 6) {
            Text(why).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
            if canRetry { Button(HistoryWords.tryAgain) { Task { await review.start() } } }
        }
        .font(.system(size: 11.5))
        .frame(maxWidth: .infinity)
    }

    private var undoAll: some View {
        VStack(spacing: 7) {
            ForEach(review.agents, id: \.self) { agent in
                Button { Task { await review.undoRemaining(of: agent) } } label: {
                    Text(HistoryWords.undoRemaining(of: agent)).font(.system(size: 12, weight: .semibold)).lineLimit(1).frame(maxWidth: .infinity).frame(height: 28)
                        .background(Capsule().fill(Palette.pill)).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.ink)
                .disabled(review.isBusy)
            }
            Text(HistoryWords.editsKeptStay).font(.system(size: 11)).foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 17).padding(.top, 11).padding(.bottom, 13)
        .overlay(alignment: .top) { Rectangle().fill(Palette.separator).frame(height: 1).padding(.horizontal, 17) }
    }

    private struct Row: Identifiable {
        var items: [NoteHistoryModel.Item]
        var isCard: Bool
        var id: Int64 { items[0].id }
    }

    /// My own changes in a row, on one device and one day, are one line.
    private var rows: [Row] {
        var out: [Row] = []
        for item in history.items {
            let isMine = item.revision.actor.isUser && item.revision.kind == .edit
            if isMine, let last = out.last, !last.isCard, let before = last.items.last, before.revision.actor == item.revision.actor,
               library.calendar.isDate(before.revision.made, inSameDayAs: item.revision.made) {
                out[out.count - 1].items.append(item)
            } else {
                out.append(Row(items: [item], isCard: !isMine))
            }
        }
        return out
    }
}

/// An agent's change, or text a merge set aside: what it did, word by word, and what I made of it.
private struct RevisionCard: View {
    let item: NoteHistoryModel.Item
    let review: NoteReview
    let undoSession: (AgentSession) -> Void
    @Environment(Library.self) private var library

    private var isConflict: Bool { item.revision.kind == .conflict }
    private var isOpen: Bool { item.canKeep }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                if isConflict {
                    Label(HistoryWords.changedInTwoPlaces, systemImage: "arrow.triangle.branch").labelStyle(.tightIcon(Palette.due)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink)
                } else {
                    if let agent = item.revision.actor.agentName { AgentBadge(name: agent).fixedSize() } else { Text(item.name).fontWeight(.semibold) }
                    Text(did).foregroundStyle(Palette.ink)
                }
                Spacer(minLength: 0)
                Menu {
                    VersionItems(item: item, review: review)
                    if let session = review.session(of: item.revision.actor) {
                        Divider()
                        Button("Undo Session…") { undoSession(session) }
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 18, height: 16).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(Palette.metaIcon).fixedSize()
                    .accessibilityLabel("More")
            }
            .font(.system(size: 12)).lineLimit(1)
            if isConflict {
                Text(HistoryWords.setAside(item))
                    .font(.system(size: 11.5)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            RevisionChanges(id: item.id, review: review)
            if isOpen {
                if item.review == .conflict {
                    Text(HistoryWords.couldntUndo)
                        .font(.system(size: 11.5)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                }
                let made = Text(NoteDates.moment(item.revision.made, library)).font(.system(size: 11)).foregroundStyle(Palette.muted)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { decisions; Spacer(minLength: 0); made }
                    VStack(alignment: .leading, spacing: 8) { HStack(spacing: 8) { decisions }; made }
                }
            } else {
                HStack(spacing: 5) {
                    if let settled = HistoryWords.settled(item) { Label(settled, systemImage: item.review == .undone ? "arrow.uturn.backward" : "checkmark").labelStyle(.tightIcon(tint)).fontWeight(.semibold).foregroundStyle(tint) }
                    Spacer(minLength: 0)
                    Text(NoteDates.moment(item.revision.made, library))
                }
                .font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
            if let session = review.session(of: item.revision.actor), session.undoneAt != nil, let undone = session.undone {
                Text("Session undone: \(undone) change\(undone == 1 ? "" : "s")\(session.skipped.isEmpty ? "" : ", \(session.skipped.count) left as they were").")
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(isOpen ? Palette.card : .clear))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(isOpen ? (item.revision.actor.agentName.map { AgentStyle.color($0).opacity(0.45) } ?? Palette.checkBorder) : Palette.separator, lineWidth: isOpen ? 1.5 : 1)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var decisions: some View {
        if isConflict {
            if review.editor?.isEditable == true { pill(HistoryWords.use, isMain: true) { Task { await review.use(item) } }.disabled(review.isBusy) }
            pill(HistoryWords.dismiss, isMain: false) { review.keep(item.id) }
        } else if item.review == .conflict {
            pill(HistoryWords.keepIt, isMain: false) { review.keep(item.id) }
        } else {
            pill(HistoryWords.keep, isMain: true) { review.keep(item.id) }
            pill(HistoryWords.undo, isMain: false) { review.undo(item.id) }
        }
    }

    private var did: String {
        if case .loaded(let diff)? = review.changes[item.id] { HistoryWords.did(item, diff) } else { HistoryWords.did(item, nil) }
    }

    private var tint: Color { item.review == .undone ? Palette.muted : DiffColor.added }

    private func pill(_ title: String, isMain: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 13).frame(height: 26)
                .background(Capsule().fill(isMain ? Palette.blue : Palette.pill)).contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isMain ? .white : Palette.ink)
    }
}

/// What can be done with a whole version: put it in place of the note's text, or copy it.
private struct VersionItems: View {
    let item: NoteHistoryModel.Item
    let review: NoteReview

    var body: some View {
        if review.editor?.isEditable == true { Button(HistoryWords.use) { Task { await review.use(item) } } }
        Button(HistoryWords.copy) {
            let pasteboard = NSPasteboard.general, was = pasteboard.changeCount
            Task {
                guard let text = await review.text(of: item) else { return }
                // Unless something else has been copied while it loaded.
                guard pasteboard.changeCount == was else { return }
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
        }
    }
}

/// My own changes, closed until they're wanted.
private struct MyEdits: View {
    let items: [NoteHistoryModel.Item]
    let review: NoteReview
    @Environment(Library.self) private var library
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text(title).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(DayText.time(item.revision.made))
                            Spacer(minLength: 0)
                            Menu { VersionItems(item: item, review: review) } label: { Image(systemName: "ellipsis").frame(width: 18, height: 16).contentShape(Rectangle()) }
                                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(Palette.metaIcon).fixedSize()
                                .accessibilityLabel("More")
                        }
                        .font(.system(size: 11)).foregroundStyle(Palette.muted)
                        RevisionChanges(id: item.id, review: review)
                    }
                    .padding(.leading, 13)
                    .contentShape(Rectangle())
                    .contextMenu { VersionItems(item: item, review: review) }
                }
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(Palette.muted)
        .padding(.horizontal, 4)
    }

    private var title: String { HistoryWords.mine(items, day: NoteDates.day(items[0].revision.made, library)) }
}

enum DiffColor {
    static let added = Color(light: Color(hex: 0x1C6B34), dark: Color(hex: 0x7FD79A))
    static let addedFill = Color(light: Color(hex: 0xDDF3E2), dark: Color(hex: 0x2E9E4B, alpha: 0.26))
    static let removed = Color(light: Color(hex: 0xB3261E), dark: Color(hex: 0xFF8A80))
}

/// The lines a revision took out and put in, with the words that differ marked.
private struct RevisionChanges: View {
    let id: Int64
    let review: NoteReview
    @State private var showsAll = false
    private static let few = 14

    var body: some View {
        Group {
            switch review.changes[id] {
            case nil: ProgressView().controlSize(.small)
            case .failed(let why)?:
                HStack(spacing: 6) {
                    Text(why).foregroundStyle(Palette.muted)
                    Button(HistoryWords.tryAgain) { Task { await review.load(id, again: true) } }.buttonStyle(.plain).foregroundStyle(Palette.textButton)
                }
                .font(.system(size: 11.5))
            case .loaded(let diff)?:
                let lines = diff.lines.filter { $0.kind != .same && !$0.text.allSatisfy(\.isWhitespace) }
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(showsAll ? lines : Array(lines.prefix(Self.few))) { line in
                        Text(Self.words(line)).font(.system(size: 13, design: .serif)).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel((line.kind == .removed ? "Removed: " : "Added: ") + String(Self.words(line).characters))
                    }
                    if lines.isEmpty { Text(HistoryWords.onlySpacing).font(.system(size: 11.5)).foregroundStyle(Palette.muted) }
                    if lines.count > Self.few {
                        Button(showsAll ? "Show Less" : HistoryWords.showAll(lines.count)) { showsAll.toggle() }
                            .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Palette.textButton)
                    }
                }
                .textSelection(.enabled)
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            review.editor?.linking.follow(url, inNewWindow: NSEvent.modifierFlags.contains(.command))
            return .handled
        })
        .task(id: id) { await review.load(id) }
    }

    private static func words(_ line: NoteDiff.Line) -> AttributedString {
        var out = AttributedString()
        // An image is its description, not its address.
        if let image = NoteImages.image(in: line.text) {
            var words = AttributedString("Image" + (image.alt.isEmpty ? "" : ": " + image.alt))
            words.foregroundColor = line.kind == .removed ? DiffColor.removed : DiffColor.added
            if line.kind == .removed { words.strikethroughStyle = .single }
            return words
        }
        var changed: [NSRange] = [], at = 0
        for span in line.joined {
            if span.changed { changed.append(NSRange(location: at, length: span.text.utf16.count)) }
            at += span.text.utf16.count
            var part = AttributedString(span.text)
            part.foregroundColor = Palette.muted
            if span.changed {
                if line.kind == .removed {
                    part.foregroundColor = DiffColor.removed
                    part.strikethroughStyle = .single
                } else {
                    part.foregroundColor = DiffColor.added
                    part.backgroundColor = DiffColor.addedFill
                }
            }
            out += part
        }
        out.followLinks(changed: changed, url: NoteLinks.url)
        return out
    }
}

extension NoteDates {
    /// "today", "yesterday", or the date.
    static func day(_ date: Date, _ library: Library) -> String {
        let day = Day(date, calendar: library.calendar)
        return day >= library.today ? "today" : { $0 == "Yesterday" ? "yesterday" : $0 }(row(date, today: library.today, calendar: library.calendar))
    }

    /// "Today, 3:12 PM"
    static func moment(_ date: Date, _ library: Library) -> String {
        let words = day(date, library)
        return words.prefix(1).uppercased() + words.dropFirst() + ", " + DayText.time(date)
    }
}
