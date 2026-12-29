import BureauCore
import BureauKit
import BureauPublish
import SwiftUI

/// The open note, filling the space it's given, with the question about a change made in two places when there is one.
struct NotePane: View {
    let editor: NoteEditor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var showsHistory: Bool
    @Environment(AppModel.self) private var app

    /// Narrower than this, History lies over the page.
    private static let roomForBoth: CGFloat = NoteHistoryPanel.width + 340

    var body: some View {
        @Bindable var editor = editor
        let note = editor.library.snapshot.note(editor.id)
        GeometryReader { geo in
            NotePage(editor: editor)
                .id(ObjectIdentifier(editor))
                .ignoresSafeArea(.container, edges: .top)
                .overlay(alignment: .bottom) {
                    if editor.session.conflict != nil { ConflictBanner(editor: editor).transition(.opacity.combined(with: .offset(y: 8))) }
                }
                // From the top of the pane, since the note's own top may be scrolled out of sight.
                .overlay(alignment: .top) {
                    HStack(spacing: 0) {
                        Color.clear.frame(width: 1, height: 1).popover(isPresented: $editor.isMoving, arrowEdge: .bottom) {
                            NotePlacePicker(ids: [editor.id], library: editor.library, undo: editor.undoManager()) { editor.isMoving = false }
                        }
                        Color.clear.frame(width: 1, height: 1).popover(isPresented: $editor.isTagging, arrowEdge: .bottom) {
                            TagPicker(ids: [editor.id], library: editor.library, undo: editor.undoManager())
                        }
                        Color.clear.frame(width: 1, height: 1).popover(isPresented: $editor.isLinking, arrowEdge: .bottom) {
                            LinkPicker(from: editor.session.ref, to: .todo, library: editor.library, undo: editor.undoManager()) { editor.isLinking = false }
                        }
                    }
                }
                .padding(.trailing, showsHistory && geo.size.width >= Self.roomForBoth ? NoteHistoryPanel.width + 8 : 0)
                .overlay(alignment: .trailing) {
                    if showsHistory {
                        NoteHistoryPanel(editor: editor).id(ObjectIdentifier(editor))
                            .frame(width: NoteHistoryPanel.width)
                            .padding(.init(top: 4, leading: 0, bottom: 8, trailing: 8))
                            .transition(.opacity.combined(with: .offset(x: 12)))
                    }
                }
        }
        .background { (editor.isNight ? NightStyle.background : Palette.pane).ignoresSafeArea() }
        .alert("That Didn’t Work", isPresented: Binding(get: { editor.problem != nil }, set: { if !$0 { editor.problem = nil } })) {
            Button("OK") { editor.problem = nil }
        } message: {
            Text(editor.problem ?? "")
        }
        .modifier(PublishPresenter(editor: editor, publishing: app.publishing))
        .animation(Motion.popover(reduce: reduceMotion), value: editor.session.conflict != nil)
        .animation(Motion.popover(reduce: reduceMotion), value: showsHistory)
        // Asked for only when there's something to show: most notes have nothing to review.
        .task(id: [AnyHashable(editor.id), AnyHashable(showsHistory), AnyHashable(note?.unreviewed), AnyHashable(note?.conflicts)]) {
            if showsHistory || (note?.unreviewed ?? 0) > 0 || !editor.page.marks.tints.isEmpty { await editor.review.start() }
        }
        .onChange(of: [AnyHashable(app.syncStatus.lastSynced), AnyHashable(app.syncStatus.unconfirmed)]) { Task { await editor.review.syncChanged() } }
    }
}

/// The journal is read at night: the whole window goes dark while it's showing, sidebar and toolbar too.
struct NightWindow: ViewModifier {
    let isNight: Bool
    @State private var system: ColorScheme?

    func body(content: Content) -> some View {
        content
            // Going back to nil leaves the window half dark (macOS 27), so once it's been dark it's told what the Mac is.
            .preferredColorScheme(isNight ? .dark : system)
            .onChange(of: isNight) { was, _ in if was { system = Self.current } }
            .onReceive(NSApplication.shared.publisher(for: \.effectiveAppearance)) { _ in if system != nil { system = Self.current } }
    }

    private static var current: ColorScheme {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }
}

/// Puts the editor's own scroll view in the window. The editor keeps it when this goes, with its place and selection.
private struct NotePage: NSViewRepresentable {
    let editor: NoteEditor

    final class Host: NSView {
        func hold(_ scroll: NSScrollView) {
            guard scroll.superview !== self else { return }
            scroll.removeFromSuperview()
            scroll.frame = bounds
            scroll.autoresizingMask = [.width, .height]
            addSubview(scroll)
        }
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.hold(editor.scroll)
        return host
    }

    func updateNSView(_ host: Host, context: Context) { host.hold(editor.scroll) }

    static func dismantleNSView(_ host: Host, coordinator: ()) { host.subviews.forEach { $0.removeFromSuperview() } }
}

/// Shown when the same lines were changed here and somewhere else: the other version is on the page, and mine is kept
/// until one is chosen.
private struct ConflictBanner: View {
    let editor: NoteEditor

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(Palette.muted)
            VStack(alignment: .leading, spacing: 1) {
                Text("This note was also changed somewhere else").fontWeight(.semibold)
                Text("You’re looking at the other version. Yours is still here.").foregroundStyle(Palette.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Keep Mine") { editor.keepMine() }
            Button("Keep This One") { editor.session.keepTheirs() }.buttonStyle(.borderedProminent)
        }
        .font(.system(size: 12))
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.card)
                .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.rim, lineWidth: 0.5))
        }
        .frame(maxWidth: 560)
        .padding(16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("This note was also changed somewhere else")
    }
}

/// Above the title: the list the note is in, which goes there, who wrote it, and when.
struct NoteContextLine: View {
    let editor: NoteEditor
    @Environment(Library.self) private var library

    var body: some View {
        // A note deleted a moment ago has nothing to say.
        let note = library.snapshot.note(editor.id)
        // What I've decided and the server hasn't heard of changes History, not the note.
        let left = note.map(library.toReview) ?? (0, 0)
        // What's waiting for me stays readable in a narrow page; the rest makes way for it.
        ViewThatFits(in: .horizontal) {
            if note?.page != nil {
                line(note, left, place: true, date: true, short: false, scan: 3)
                line(note, left, place: false, date: true, short: false, scan: 3)
                line(note, left, place: false, date: false, short: false, scan: 3)
                line(note, left, place: false, date: false, short: false, scan: 2)
                line(note, left, place: false, date: false, short: true, scan: 1)
            }
            line(note, left, place: true, date: true, short: false)
            line(note, left, place: true, date: false, short: false)
            line(note, left, place: false, date: false, short: false)
            line(note, left, place: false, date: false, short: true)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(editor.isNight ? NightStyle.quiet : Palette.muted)
        .lineLimit(1)
        .frame(height: 18)
        .onChange(of: note?.page) { editor.page.pageChanged() }
    }

    /// - Parameter scan: how much to say of where a handwritten page is from: which it is, and who read it.
    private func line(_ note: Note?, _ left: (edits: Int, conflicts: Int), place showsPlace: Bool, date: Bool, short: Bool, scan parts: Int = 0) -> some View {
        // The agent whose change is waiting for me, when it was the last to change the note.
        let edited = left.edits > 0 ? note?.updatedBy.agentName : nil
        return HStack(spacing: 8) {
            if parts > 0, let scan = note?.scan {
                Label(parts > 1 ? scan.place : scan.pageName, systemImage: "pencil").labelStyle(.tightIcon(Palette.note)).help(scan.folder.isEmpty ? "" : scan.folder.joined(separator: " › "))
                if parts > 2 { Text(scan.readBy) }
            }
            if showsPlace, let place = note.flatMap({ library.snapshot.place(of: $0) }) {
                Button { editor.onOpenList(place.list) } label: {
                    Label(place.path, systemImage: place.symbol).labelStyle(.tightIcon(place.tint))
                }
                .buttonStyle(.plain)
                .help("Show \(place.path)")
            }
            if let edited {
                AgentBadge(name: edited, label: short ? nil : "Edited by \(AgentStyle.name(edited))")
            } else if let agent = note?.agentName {
                AgentBadge(name: agent)
            }
            if let words = HistoryWords.toReview(left, short: short) {
                Button(words) { editor.onShowHistory() }
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                    .foregroundStyle(edited.map(AgentStyle.text) ?? Palette.due)
                    .help("Show History")
            }
            if date, let note {
                if note.page != nil, note.scan?.written != nil {
                    Text("Written " + NoteDates.written(note, today: library.today, calendar: library.calendar))
                } else { Text(editor.isNight ? NoteDates.entry(note.createdAt) : NoteDates.edited(note.editedAt, today: library.today, calendar: library.calendar))
                    .foregroundStyle(editor.isNight ? NightStyle.quiet : Palette.muted) }
            }
            if let note, let publishing = editor.publishing { PublishStatusLine(note: note, publishing: publishing, size: 11.5) { editor.publish() } }
            if note?.pinned == true { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Palette.metaIcon).help("Pinned") }
        }
    }
}

/// Below the title: the note's tags, its to-dos, then the notes that link here.
struct NoteBelowTitle: View {
    let editor: NoteEditor
    @Environment(Library.self) private var library

    var body: some View {
        let tags = library.snapshot.note(editor.id)?.tags ?? []
        VStack(alignment: .leading, spacing: 6) {
            if !tags.isEmpty {
                NoteTagLine {
                    ForEach(tags, id: \.self) { tag in
                        Button { editor.isTagging = true } label: { TagChip(tag: tag) }
                            .buttonStyle(.plain)
                            .disabled(!editor.isEditable)
                            .help("Tags (⇧⌘T in the list)")
                            .contextMenu {
                                if editor.isEditable { Button("Remove “\(tag)”") { library.changeTags([editor.id], [tag], adding: false, undo: editor.undoManager()) } }
                            }
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(editor.isNight ? NightStyle.quiet : Palette.muted)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Tags")
            }
            VStack(alignment: .leading, spacing: 2) {
                NoteLinkedTodos(editor: editor)
                LinkedFrom(note: editor.id, color: editor.isNight ? NightStyle.quiet : Palette.muted, size: 11.5) { editor.linking.follow(.record($0), inNewWindow: NSEvent.modifierFlags.contains(.command)) }
            }
        }
    }
}

/// Tags one after another, on as many lines as they need.
struct NoteTagLine: Layout {
    private let gap: CGFloat = 6

    private func places(_ width: CGFloat, _ views: Subviews) -> (points: [CGPoint], size: CGSize) {
        var out: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for v in views {
            let s = v.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + s.width > width { (x, y, line) = (0, y + line + gap, 0) }
            out.append(CGPoint(x: x, y: y))
            (x, line, widest) = (x + s.width + gap, max(line, s.height), max(widest, x + s.width))
        }
        return (out, CGSize(width: widest, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { places(proposal.width ?? .infinity, subviews).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, places(bounds.width, subviews).points) {
            v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

/// Below the title: the to-dos linked to the note. Clicking one shows it in its list.
struct NoteLinkedTodos: View {
    let editor: NoteEditor
    @Environment(Library.self) private var library

    var body: some View {
        // Those on a handwritten page are listed after it.
        let onPage = Set(library.snapshot.note(editor.id).map(library.snapshot.pageTodos)?.map(\.id) ?? [])
        let todos = library.snapshot.linkedTodos(of: editor.session.ref).filter { $0.state != .dismissed && !onPage.contains($0.id) }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(todos) { t in
                HStack(spacing: 8) {
                    TodoCheckbox(state: t.state, size: 14) { library.toggleDone(t.id, undo: editor.undoManager()) }
                    Button { editor.onOpenTodo(t.id) } label: {
                        Text(t.title.isEmpty ? "New To-Do" : t.title)
                            .foregroundStyle(t.isDone ? Palette.muted : Palette.ink)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Show in List")
                }
                .font(.system(size: 13))
                .lineLimit(1)
                .frame(height: 24)
                .contextMenu {
                    Button("Show in List") { editor.onOpenTodo(t.id) }
                    Button("Remove Link") { library.unlink(editor.session.ref, t.ref, undo: editor.undoManager()) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Where a note is, for its context line and its rows.
struct NotePlaceName {
    var list: ListID
    /// "Personal › Blog"
    var path: String
    /// "Blog"
    var name: String
    var symbol: String
    var tint: Color
}

extension LibrarySnapshot {
    func place(of note: Note) -> NotePlaceName? {
        if let p = project(note.project) {
            let name = p.title.isEmpty ? "New Project" : p.title
            return NotePlaceName(list: .project(p.id), path: (area(p.area).map { $0.title + " › " } ?? "") + name, name: name, symbol: "circle", tint: Palette.blue)
        }
        if let a = area(note.area) {
            let name = a.title.isEmpty ? "New Area" : a.title
            return NotePlaceName(list: .area(a.id), path: name, name: name, symbol: areaSymbol(a.title), tint: Palette.metaIcon)
        }
        if let f = folder(note.area) {
            let name = f.title.isEmpty ? "New Folder" : f.title
            return NotePlaceName(list: .folder(f.id), path: name, name: name, symbol: "folder", tint: Palette.note)
        }
        return nil
    }
}

enum NoteDates {
    /// In a row: the time today, then "Yesterday", a weekday within the week, or the date.
    static func row(_ date: Date, today: Day, calendar: Calendar) -> String {
        let day = Day(date, calendar: calendar), ago = day.days(until: today, calendar: calendar)
        switch ago {
        case ...0: return DayText.time(date)
        case 1: return "Yesterday"
        case 2...6: return DayText.upcomingWeekday(day, today: today, calendar: calendar)
        default: return DayText.deadline(day, today: today, calendar: calendar)
        }
    }

    /// The day a page was written: "today", "yesterday", "Friday" or the date.
    static func written(_ note: Note, today: Day, calendar: Calendar) -> String {
        let words = DayText.written(note.written(calendar), today: today, calendar: calendar)
        return ["Today", "Yesterday"].contains(words) ? words.lowercased() : words
    }

    /// The date on a note's row, in a list that goes by it.
    static func row(_ note: Note, in list: ListID, by order: NoteOrder, today: Day, calendar: Calendar) -> String {
        let date = note.date(in: list, by: order, calendar: calendar)
        return note.page != nil && order.by != .edited && order.by != .title ? DayText.written(date, today: today, calendar: calendar) : row(date, today: today, calendar: calendar)
    }

    static func edited(_ date: Date, today: Day, calendar: Calendar) -> String {
        guard date > Date(timeIntervalSince1970: 0) else { return "" }
        let day = Day(date, calendar: calendar), words = row(date, today: today, calendar: calendar)
        return day >= today ? "Edited at \(words)" : "Edited \(words == "Yesterday" ? "yesterday" : words)"
    }

    /// A journal entry's: "Sunday, December 21 at 2:11 AM".
    static func entry(_ date: Date) -> String {
        "\(date.formatted(.dateTime.weekday(.wide).month(.wide).day())) at \(DayText.time(date))"
    }
}
