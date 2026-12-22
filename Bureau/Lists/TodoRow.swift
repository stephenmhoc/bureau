import BureauCore
import BureauKit
import SwiftUI

/// A to-do's collapsed row: checkbox, title, and the small line of what else it has.
struct TodoRow: View {
    let todo: Todo
    let model: ScreenModel
    @Environment(Library.self) private var library

    var body: some View {
        let list = model.session.list
        let selected = model.selection.contains(todo.id)
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Group {
                if model.isSelecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(selected ? Palette.blue : Palette.checkBorder)
                        .frame(width: 23)
                } else {
                    TodoCheckbox(state: todo.state, size: 23) { if list != .trash { model.toggleDone(todo.id) } }
                }
            }
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
            VStack(alignment: .leading, spacing: 3) {
                Text(todo.title.isEmpty ? "New To-Do" : todo.title)
                    .strikethrough(todo.state == .canceled)
                    .foregroundStyle(isMuted ? Palette.muted : Palette.ink)
                    .lineLimit(2)
                TodoMeta(todo: todo, list: list)
            }
            Spacer(minLength: 0)
            if let d = todo.deadline, todo.isOpen, list != .logbook { DeadlineText(deadline: d) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Palette.blue.opacity(0.18) : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction { tap() }
        .accessibilityAction(named: todo.isDone ? "Mark as Open" : "Complete") { model.toggleDone(todo.id) }
    }

    private var isMuted: Bool {
        todo.title.isEmpty || todo.state == .canceled || (todo.isDone && model.session.list != .logbook)
    }

    private func tap() {
        if model.isSelecting { model.select(todo.id) }
        // A tap away from an open to-do only closes it, as in Things.
        else if model.isEditing { model.close() }
        else if model.session.list != .trash { model.open(todo.id) }
    }
}

/// Needs you, the agent, reminder, date, list, tags, checklist, repeat and notes, wrapping as text grows.
struct TodoMeta: View {
    let todo: Todo
    let list: ListID
    @Environment(Library.self) private var library

    var body: some View {
        let s = library.snapshot
        FlowLayout(spacing: 10, lineSpacing: 3) {
            if todo.needsYou { Text("Needs you").fontWeight(.semibold).foregroundStyle(Palette.needsYou) }
            if let agent = todo.agentName { AgentBadge(name: agent) }
            if let r = todo.reminder { Label(DayText.time(r), systemImage: "clock") }
            if !list.usesTodayOrder, list != .logbook, let w = todo.when {
                if w > library.today {
                    Label(DayText.when(w, evening: todo.evening, today: library.today, calendar: library.calendar), systemImage: "calendar")
                } else if todo.isOpen {
                    Image(systemName: "star.fill").foregroundStyle(Palette.star).accessibilityLabel("Today")
                }
            }
            if list.showsContext {
                if let p = s.project(s.projectID(of: todo)) {
                    Label(p.title, systemImage: "circle")
                } else if let a = s.area(todo.area) {
                    Label(a.title, systemImage: areaSymbol(a.title))
                }
            }
            ForEach(todo.tags, id: \.self) { TagChip(tag: $0) }
            if !todo.checklist.isEmpty {
                Label("\(todo.checklist.count(where: \.done))/\(todo.checklist.count)", systemImage: "checklist")
            }
            if todo.isRepeating { Image(systemName: "repeat").accessibilityLabel(RepeatRule(todo.repeatRule ?? .null)?.summary ?? "Repeats") }
            if !todo.notes.isEmpty { Image(systemName: "note.text").accessibilityLabel("Has notes") }
        }
        .labelStyle(.tightIcon)
        .font(.footnote)
        .foregroundStyle(Palette.muted)
        .lineLimit(1)
    }
}

/// "2 days left" in grey, or red once it's due.
struct DeadlineText: View {
    let deadline: Day
    @Environment(Library.self) private var library

    var body: some View {
        let due = deadline <= library.today
        Label(DayText.deadlineRelative(deadline, today: library.today, calendar: library.calendar), systemImage: "flag.fill")
            .labelStyle(.tightIcon(due ? Palette.due : Palette.metaIcon))
            .font(.subheadline.weight(due ? .semibold : .regular))
            .foregroundStyle(due ? Palette.due : Palette.muted)
            .fixedSize()
    }
}

/// Lays views out in lines, starting a new one when they no longer fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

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
            if x > 0, x + size.width > width {
                endLine()
                y += height + lineSpacing
                (x, height) = (0, 0)
            }
            points.append(CGPoint(x: x, y: 0))
            line.append(i)
            x += size.width + spacing
            widest = max(widest, x - spacing)
            height = max(height, size.height)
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
            let done = ids.compactMap(library.snapshot.todo).allSatisfy(\.isDone)
            Button(done ? "Mark as Open" : "Complete", systemImage: "checkmark") { model.complete(ids) }
            Button("Cancel To-Do", systemImage: "xmark") { model.complete(ids, canceled: true) }
            Divider()
            Button("Today", systemImage: "star") { model.setWhen(ids, .day(library.today)) }
            Button("When…", systemImage: "calendar") { model.edit(.when, ids) }
            Button("Deadline…", systemImage: "flag") { model.edit(.deadline, ids) }
            Button("Tags…", systemImage: "tag") { model.edit(.tags, ids) }
            Button("Move…", systemImage: "arrow.right") { model.edit(.move, ids) }
            Divider()
            Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate(ids) }
            Button("Delete", systemImage: "trash", role: .destructive) { model.delete(ids) }
        }
    }
}

/// When, Move, Delete and more for the to-dos selected.
struct SelectionBar: View {
    let model: ScreenModel

    var body: some View {
        let ids = model.targets
        HStack(spacing: 2) {
            button("When", "calendar") { model.edit(.when, ids) }
            button("Move", "arrow.right") { model.edit(.move, ids) }
            button("Delete", "trash") { model.delete(ids) }
            Menu { TodoMenu(ids: ids, model: model) } label: { label("More", "ellipsis") }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .glassEffect(.regular.interactive(), in: .capsule)
        .disabled(ids.isEmpty)
        .padding(.bottom, 6)
    }

    private func button(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { label(title, symbol) }
    }

    private func label(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.subheadline.weight(.medium)).padding(.horizontal, 10).frame(height: 50).contentShape(Rectangle())
    }
}
