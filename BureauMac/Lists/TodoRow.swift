import BureauCore
import BureauKit
import SwiftUI

/// A to-do's collapsed row: checkbox, title, and the small line of what else it has.
struct TodoRow: View {
    let todo: Todo
    let list: ListID
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            TodoCheckbox(state: todo.state) { toggle() }
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if showsTodayStar {
                        Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Palette.star)
                    }
                    Text(todo.title.isEmpty ? "New To-Do" : todo.title)
                        .font(.system(size: 14))
                        .foregroundStyle(todo.isDone || todo.title.isEmpty ? Palette.muted : Palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let d = todo.deadline, list != .logbook, todo.isOpen {
                        DeadlineText(deadline: d)
                    }
                }
                .frame(minHeight: 20)
                TodoMeta(todo: todo, list: list)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .modifier(RowHighlight(selected: model.selection.contains(todo.id)))
        .contentShape(Rectangle())
        .background(ViewProbe { [model, id = todo.id] in model.rowViews[id] = WeakView($0) })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(todo.isDone ? .isSelected : [])
    }

    /// Anytime and projects mark what's also in Today, as Things does.
    private var showsTodayStar: Bool {
        guard !list.usesTodayOrder, list != .logbook, todo.isOpen else { return false }
        return todo.when.map { $0 <= library.today } ?? false
    }

    private func toggle() {
        if list == .trash { return }
        WindowModel.animated { library.toggleDone(todo.id, undo: undoManager) }
    }
}

/// The meta line under a title: Needs you, the agent, reminder, list, tags, checklist, repeat, notes, deadline.
struct TodoMeta: View {
    let todo: Todo
    let list: ListID
    @Environment(Library.self) private var library

    var body: some View {
        let items = parts
        if !items.isEmpty {
            HStack(spacing: 10) {
                ForEach(items) { $0.view }
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.muted)
            .lineLimit(1)
        }
    }

    private struct Part: Identifiable {
        let id: String
        let view: AnyView
        init(_ id: String, _ view: some View) {
            self.id = id
            self.view = AnyView(view)
        }
    }

    private var parts: [Part] {
        let s = library.snapshot
        let today = library.today
        let cal = library.calendar
        var out: [Part] = []
        if todo.needsYou {
            out.append(Part("needs", Text("Needs you").fontWeight(.semibold).foregroundStyle(Palette.needsYou)))
        }
        if let agent = todo.agentName {
            out.append(Part("agent", AgentBadge(name: agent)))
        }
        if let r = todo.reminder {
            out.append(Part("reminder", Label(DayText.time(r), systemImage: "clock").labelStyle(.tightIcon)))
        }
        if !list.usesTodayOrder, list != .logbook {
            if let w = todo.when, w > today {
                out.append(Part("when", Label(DayText.when(w, evening: todo.evening, today: today, calendar: cal), systemImage: "calendar")
                    .labelStyle(.tightIcon)))
            } else if todo.isSomeday, list != .someday {
                out.append(Part("when", Label("Someday", systemImage: "archivebox").labelStyle(.tightIcon)))
            }
        }
        if list.showsContext {
            if let p = s.project(s.projectID(of: todo)) {
                var text = p.title
                if let h = s.heading(todo.heading) { text += " › " + h.title }
                out.append(Part("list", Label(text, systemImage: "circle").labelStyle(.tightIcon)))
            } else if let a = s.area(todo.area) {
                out.append(Part("list", Label(a.title, systemImage: areaSymbol(a.title)).labelStyle(.tightIcon)))
            }
        }
        for tag in todo.tags {
            out.append(Part("tag-" + tag, TagChip(tag: tag)))
        }
        if !todo.checklist.isEmpty {
            let done = todo.checklist.filter(\.done).count
            out.append(Part("checklist", Label("\(done)/\(todo.checklist.count)", systemImage: "checklist").labelStyle(.tightIcon)))
        }
        if todo.isRepeating {
            out.append(Part("repeat", Image(systemName: "repeat").help(RepeatRule(todo.repeatRule ?? .null)?.summary ?? "Repeats")))
        }
        if !todo.notes.isEmpty {
            out.append(Part("notes", Image(systemName: "note.text").help("Has notes")))
        }
        // A done to-do's deadline no longer matters; an open one's is at the end of the title line (`DeadlineText`).
        if let d = todo.deadline, list != .logbook, !todo.isOpen {
            out.append(Part("deadline", Label(DayText.deadline(d, today: today, calendar: cal), systemImage: "flag")
                .labelStyle(.tightIcon)))
        }
        return out
    }
}

/// A to-do's deadline at the right of its row, as Things shows it: a flag and "2 days left" in grey, red once it's due
/// ("today", "1 day ago").
struct DeadlineText: View {
    let deadline: Day
    @Environment(Library.self) private var library

    var body: some View {
        let due = deadline <= library.today
        Label(DayText.deadlineRelative(deadline, today: library.today, calendar: library.calendar), systemImage: "flag.fill")
            .labelStyle(.tightIcon(due ? Palette.due : Palette.metaIcon))
            .font(.system(size: 12, weight: due ? .semibold : .regular))
            .foregroundStyle(due ? Palette.due : Palette.muted)
            .lineLimit(1)
            .fixedSize()
            .help("Deadline: " + DayText.when(deadline, today: library.today, calendar: library.calendar))
    }
}

/// An icon and title with less room between them than the default, for the meta line.
/// The meta line's icon and text (.meta span.i): an 11pt icon in the meta grey, 4pt from its text.
struct TightIconLabelStyle: LabelStyle {
    var iconColor: Color = Palette.metaIcon

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(iconColor)
            configuration.title
        }
    }
}

extension LabelStyle where Self == TightIconLabelStyle {
    static var tightIcon: TightIconLabelStyle { TightIconLabelStyle() }
    static func tightIcon(_ color: Color) -> TightIconLabelStyle { TightIconLabelStyle(iconColor: color) }
}

struct TagChip: View {
    let tag: String

    var body: some View {
        Text(tag)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(Palette.pill))
    }
}

/// Who made it (.badge): a pill in the agent's pale tint, its initial in a 14pt circle, and its name.
struct AgentBadge: View {
    let name: String

    var body: some View {
        HStack(spacing: 4) {
            AgentAvatar(name: name, size: 14)
            Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(AgentStyle.text(name))
        }
        .padding(.leading, 3)
        .padding(.trailing, 7)
        .padding(.vertical, 1)
        .background(Capsule().fill(AgentStyle.tint(name)))
    }
}

struct AgentAvatar: View {
    let name: String
    var size: CGFloat = 14

    var body: some View {
        Circle()
            .fill(AgentStyle.color(name))
            .frame(width: size, height: size)
            .overlay(Text(AgentStyle.initial(name)).font(.system(size: size * 0.6, weight: .bold)).foregroundStyle(.white))
    }
}

/// Things' checkbox: a rounded square, filled blue when done, crossed when canceled, dashed for a suggestion.
struct TodoCheckbox: View {
    let state: TodoState
    var tint: Color = .blue
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                switch state {
                case .completed:
                    RoundedRectangle(cornerRadius: 5).fill(Palette.blue)
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                case .canceled:
                    RoundedRectangle(cornerRadius: 5).fill(Palette.checkBorder)
                    Image(systemName: "xmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                case .suggested:
                    Circle().strokeBorder(tint, style: StrokeStyle(lineWidth: 1.5, dash: [2.6, 2]))
                default:
                    RoundedRectangle(cornerRadius: 5).fill(Palette.checkFill)
                    RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.checkBorder, lineWidth: 1.5)
                }
            }
            .frame(width: 18, height: 18)
            .contentShape(Rectangle().inset(by: -4))
            // The box fills when checked; the row stays where it is until the to-do goes to the Logbook.
            .animation(Motion.check(reduce: reduceMotion), value: state)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state == .completed ? "Completed" : state == .canceled ? "Canceled" : "Complete")
    }
}

/// The right-click menu on one or more to-dos.
struct TodoContextMenu: View {
    let ids: [UUID]
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let todos = ids.compactMap(library.snapshot.todo)
        if model.list == .trash {
            Button("Put Back") {
                undoManager?.beginUndoGrouping()
                for t in todos { library.restore(t.ref, undo: undoManager) }
                undoManager?.endUndoGrouping()
                undoManager?.setActionName("Put Back")
            }
        } else {
            if ids.count == 1, let id = ids.first {
                Button("Open") { model.open(id) }
                Divider()
            }
            Button(todos.allSatisfy(\.isDone) ? "Mark as Open" : "Complete") { act { model.complete() } }
            Button("Cancel To-Do") { act { model.complete(canceled: true) } }
            Divider()
            Menu("When") {
                Button("Today") { act { model.setWhen(.day(library.today)) } }
                Button("This Evening") { act { model.setWhen(.day(library.today, evening: true)) } }
                Button("Tomorrow") { act { model.setWhen(.day(library.today.adding(days: 1, calendar: library.calendar))) } }
                Button("Anytime") { act { model.setWhen(nil) } }
                Button("Someday") { act { model.setWhen(.someday) } }
                Divider()
                Button("Choose…") { act { model.show(.when) } }
            }
            Button("Deadline…") { act { model.show(.deadline) } }
            Button("Tags…") { act { model.show(.tags) } }
            Button("Move…") { act { model.show(.move) } }
            Divider()
            Button("Duplicate") { act { model.duplicate() } }
            Button("Delete", role: .destructive) { act { model.delete() } }
        }
    }

    /// Acts on exactly the right-clicked rows.
    private func act(_ body: () -> Void) {
        model.expanded = nil
        model.selection = Set(ids)
        body()
    }
}
