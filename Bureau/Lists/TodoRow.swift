import BureauCore
import BureauKit
import SwiftUI

/// A to-do's collapsed row (.row): checkbox, title, and the small line of what else it has.
struct TodoRow: View {
    let todo: Todo
    let model: ScreenModel
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var textSize

    private var deadline: Day? { todo.isOpen && model.session.list != .logbook ? todo.deadline : nil }

    var body: some View {
        let list = model.session.list
        let selected = model.selection.contains(todo.id)
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                if model.isSelecting {
                    SelectionCircle(isOn: selected).transition(.scale(scale: 0.4).combined(with: .opacity))
                } else {
                    TodoCheckbox(state: todo.state, size: 23) { if list != .trash { model.toggleDone(todo.id) } }
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                        .accessibilityHidden(true)   // the row says it and does it
                }
            }
            .frame(width: 23, height: 23)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .top, spacing: 6) {
                    if isForToday {
                        // As tall as a line, so it sits in the middle of the first one.
                        Text(" ").lineHeight(.multiple(factor: 22 / 17)).accessibilityHidden(true).frame(width: 16)
                            .overlay { Glyph("star", size: 16).foregroundStyle(Palette.star).accessibilityHidden(false).accessibilityLabel("Today") }
                    }
                    Text(todo.title.isEmpty ? "New To-Do" : todo.title)
                        .strikethrough(todo.state == .canceled)
                        .foregroundStyle(isMuted ? Palette.muted : Palette.ink)
                        .lineLimit(textSize.isAccessibilitySize ? 6 : 3)
                        .lineHeight(.multiple(factor: 22 / 17))
                }
                if textSize.isAccessibilitySize, let deadline { DeadlineText(deadline: deadline) }
                if case .asking(let question) = todo.work {
                    Text(question).type(15).foregroundStyle(Palette.ink).lineLimit(textSize.isAccessibilitySize ? 5 : 2)
                }
                TodoMeta(todo: todo, list: list, isGrouped: list == .today && model.session.groupsToday && !todo.evening && !todo.focus)
                if let note = result { ResultChip(note: note) { open(note) }.padding(.top, 4) }
            }
            Spacer(minLength: 0)
            // Beside the title, unless the text is so large that they'd squeeze each other.
            if !textSize.isAccessibilitySize, let deadline { DeadlineText(deadline: deadline) }
        }
        .padding(10)
        .frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Palette.rowSelection : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
        .sensoryFeedback(.impact(weight: .light), trigger: todo.isDone) { _, done in done }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction { tap() }
        .accessibilityValue(todo.state == .completed ? "Completed" : todo.state == .canceled ? "Canceled" : "")
        .accessibilityActions {
            if list != .trash { Button(todo.isDone ? "Mark as Open" : "Complete") { model.toggleDone(todo.id) } }
            if let note = result { Button("Open \(note.displayTitle)") { open(note) } }
        }
    }

    /// Lists other than Today mark what's in it with a star, as Things does.
    private var isForToday: Bool {
        let list = model.session.list
        return !list.usesTodayOrder && list != .logbook && todo.isOpen && todo.when.map { $0 <= library.today } ?? false
    }

    private var isMuted: Bool {
        todo.title.isEmpty || todo.state == .canceled || (todo.isDone && model.session.list != .logbook)
    }

    /// What the agent that finished it made.
    private var result: Note? {
        guard model.session.list != .trash, case .done(let id?) = todo.work else { return nil }
        return library.snapshot.note(id)
    }

    private func open(_ note: Note) { if model.isSelecting || model.isEditing { tap() } else { model.openNote(note.id) } }

    private func tap() {
        if model.isSelecting { model.select(todo.id) }
        // A tap away from an open to-do only closes it, as in Things.
        else if model.isEditing { model.close() }
        else if model.session.list != .trash { model.open(todo.id) }
    }
}

/// The circle that takes the checkbox's place while selecting.
private struct SelectionCircle: View {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().strokeBorder(Palette.checkBorder, lineWidth: 1.7).opacity(isOn ? 0 : 1)
            Circle().fill(Palette.blue).scaleEffect(isOn ? 1 : 0.3).opacity(isOn ? 1 : 0)
            Glyph("checkmark", size: 14).foregroundStyle(.white).scaleEffect(isOn ? 1 : 0.2).opacity(isOn ? 1 : 0)
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.4), value: isOn)
    }
}

/// Icon and words in the small line (.m span).
private struct MetaItem: View {
    let text: String
    let symbol: String

    var body: some View {
        HStack(spacing: 5) {
            Glyph(symbol, size: 14).foregroundStyle(Palette.metaIcon)
            Text(text)
        }
    }
}

/// Needs you, the agent, reminder, date, list, tags, checklist, repeat and notes, wrapping as text grows.
struct TodoMeta: View {
    let todo: Todo
    let list: ListID
    /// It's under a header that names its project or area.
    var isGrouped = false
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let s = library.snapshot
        FlowLayout(spacing: 12, lineSpacing: 2, minLineHeight: 19) {
            if todo.focus, todo.isOpen, list != .today { Glyph("target", size: 14).foregroundStyle(Palette.focus).accessibilityHidden(false).accessibilityLabel("Focus") }
            if todo.needsYou, !todo.isAsking { Text("Needs you").fontWeight(.semibold).foregroundStyle(Palette.needsYou) }
            if let agent = todo.worker, let work = todo.work {
                AgentBadge(name: AgentStyle.name(agent), label: work.label(AgentStyle.name(agent)))
                if let detail = work.detail { Text(detail).lineLimit(textSize.isAccessibilitySize ? 3 : 1) }
            }
            if todo.showsMaker, let agent = todo.agentName { AgentBadge(name: AgentStyle.name(agent)) }
            if let r = todo.reminder { MetaItem(text: DayText.time(r), symbol: "clock") }
            if !list.usesTodayOrder, list != .logbook, let w = todo.when, w > library.today {
                MetaItem(text: DayText.when(w, evening: todo.evening, today: library.today, calendar: library.calendar), symbol: "calendar")
            }
            if list.showsContext, !isGrouped {
                if let p = s.project(s.projectID(of: todo)) {
                    MetaItem(text: p.title, symbol: "circle")
                } else if let a = s.area(todo.area) {
                    MetaItem(text: a.title, symbol: areaSymbol(a.title))
                }
            }
            ForEach(todo.tags, id: \.self) { TagChip(tag: $0) }
            if !todo.notes.isEmpty { icon("note.text", "Has notes") }
            if !todo.checklist.isEmpty { icon("checklist", "Checklist, \(todo.checklist.count(where: \.done)) of \(todo.checklist.count) done") }
            if todo.isRepeating { icon("repeat", RepeatRule(todo.repeatRule ?? .null)?.summary ?? "Repeats") }
        }
        .type(14)
        .foregroundStyle(Palette.muted)
        .lineLimit(1)
    }

    private func icon(_ symbol: String, _ label: String) -> some View {
        Glyph(symbol, size: 14).foregroundStyle(Palette.metaIcon).accessibilityHidden(false).accessibilityLabel(label)
    }
}

/// "2 days left" in grey, or red once it's due (.dl).
struct DeadlineText: View {
    let deadline: Day
    @Environment(Library.self) private var library

    var body: some View {
        let due = deadline <= library.today
        HStack(spacing: 5) {
            Glyph("flag.fill", size: 13)
            Text(DayText.deadlineRelative(deadline, today: library.today, calendar: library.calendar))
        }
        .type(15, due ? .semibold : .regular)
        .foregroundStyle(due ? Palette.due : Palette.muted)
        .frame(minHeight: 22)
        .fixedSize()
    }
}

/// Lays views out in lines, starting a new one when they no longer fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4
    var minLineHeight: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, p) in zip(subviews, place(subviews, width: bounds.width).points) {
            view.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), anchor: .leading, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, points: [CGPoint]) {
        var points: [CGPoint] = [], line: [Int] = [], x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, widest: CGFloat = 0
        func endLine() {
            for i in line { points[i].y = y + height / 2 }
            line = []
        }
        for (i, v) in subviews.enumerated() {
            let size = v.sizeThatFits(ProposedViewSize(width: width, height: nil))
            // The width it asked for comes back rounded.
            if x > 0, x + size.width > width + 1 {
                endLine()
                y += height + lineSpacing
                (x, height) = (0, 0)
            }
            points.append(CGPoint(x: x, y: 0))
            line.append(i)
            x += size.width + spacing
            widest = max(widest, x - spacing)
            height = max(height, size.height, minLineHeight)
        }
        endLine()
        return (CGSize(width: widest, height: y + height), points)
    }
}

/// The long-press menu on one or more to-dos.
struct TodoMenu: View {
    let ids: [UUID]
    let model: ScreenModel
    @Environment(Library.self) private var library

    var body: some View {
        if model.session.list == .trash {
            Button("Put Back", systemImage: "arrow.uturn.backward") {
                for id in ids { library.restore(RecordRef(.todo, id), undo: model.undo) }
            }
        } else {
            let todos = ids.compactMap(library.snapshot.todo), done = todos.allSatisfy(\.isDone)
            Button(done ? "Mark as Open" : "Complete", systemImage: "checkmark") { model.complete(ids) }
            Button("Cancel To-Do", systemImage: "xmark") { model.complete(ids, canceled: true) }
            AgentMenuItems(ids: ids, model: model)
            Divider()
            Button("Today", systemImage: "star") { model.setWhen(ids, .day(library.today)) }
            if todos.contains(where: \.isOpen) {
                let open = todos.filter(\.isOpen), isFocus = !open.isEmpty && open.allSatisfy(\.focus)
                Button(isFocus ? "Remove from Focus" : "Focus", systemImage: "target") { model.setFocus(ids, !isFocus) }
            }
            Button("When…", systemImage: "calendar") { model.edit(.when, ids) }
            Button("Deadline…", systemImage: "flag") { model.edit(.deadline, ids) }
            Button("Tags…", systemImage: "tag") { model.edit(.tags, ids) }
            Button("Move…", systemImage: "arrow.right") { model.edit(.move, ids) }
            Divider()
            Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate(ids) }
            if ids.count == 1 { Button("Copy Link", systemImage: "link") { NoteLinker.copy(ids[0], in: library.snapshot) } }
            Button("Delete", systemImage: "trash", role: .destructive) { model.delete(ids) }
        }
    }
}

/// When, Move and the rest for the to-dos selected (.sbar). The iPad shows it for an open to-do too when there's a
/// keyboard, with the shortcuts beside the words.
struct SelectionBar: View {
    let model: ScreenModel
    var showsShortcuts = false

    var body: some View {
        let ids = model.targets
        HStack(spacing: 0) {
            button("When", "calendar", "⌘S") { model.edit(.when, ids) }
            button("Move", "arrow.right", "⇧⌘M") { model.edit(.move, ids) }
            if showsShortcuts {
                button("Tags", "tag", "⇧⌘T") { model.edit(.tags, ids) }
                button("Deadline", "flag", "⇧⌘D") { model.edit(.deadline, ids) }
            } else {
                button("Delete", "trash", "") { model.delete(ids) }
                Menu { TodoMenu(ids: ids, model: model) } label: { label("More", "ellipsis", "") }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .foregroundStyle(Palette.ink)
        .opacity(ids.isEmpty ? 0.4 : 1)
        .allowsHitTesting(!ids.isEmpty)
        .modifier(MockupGlass(shape: .capsule))
    }

    private func button(_ title: String, _ symbol: String, _ keys: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { label(title, symbol, keys) }
    }

    private func label(_ title: String, _ symbol: String, _ keys: String) -> some View {
        HStack(spacing: 7) {
            Glyph(symbol, size: 17)
            Text(title)
            if showsShortcuts { Text(keys).foregroundStyle(Palette.muted).accessibilityHidden(true) }
        }
        .type(15)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 46)
        .contentShape(Rectangle())
    }
}
