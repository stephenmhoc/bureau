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
                .accessibilityHidden(true)   // the row says it and does it
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if showsTodayStar {
                        Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Palette.star)
                    }
                    Text(todo.title.isEmpty ? "New To-Do" : todo.title)
                        .font(.system(size: 14))
                        .strikethrough(todo.state == .canceled)
                        .foregroundStyle(titleIsMuted ? Palette.muted : Palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let d = todo.deadline, list != .logbook, todo.isOpen {
                        DeadlineText(deadline: d)
                    }
                }
                .frame(minHeight: 20)
                TodoMeta(todo: todo, list: list, showsContext: model.showsContext(of: todo, in: list))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .modifier(RowHighlight(selected: model.selection.contains(todo.id)))
        .contentShape(Rectangle())
        .background(ViewProbe { [model, id = todo.id] in model.rowViews[id] = WeakView($0) })
        .accessibilityElement(children: .combine)
        .accessibilityValue(todo.state == .completed ? "Completed" : todo.state == .canceled ? "Canceled" : "")
        .accessibilityAction(named: todo.isDone ? "Mark as Open" : "Complete") { toggle() }
    }

    /// Things greys a title as its box is checked, but the Logbook lists completed titles in full ink;
    /// a canceled one stays grey and struck through everywhere.
    private var titleIsMuted: Bool {
        if todo.title.isEmpty || todo.state == .canceled { return true }
        return todo.isDone && list != .logbook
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
    /// Whether it names the to-do's project or area.
    let showsContext: Bool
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
        if showsContext {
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
            let summary = RepeatRule(todo.repeatRule ?? .null)?.summary ?? "Repeats"
            // The Repeating list spells out each rule; elsewhere the icon says it repeats.
            if list == .repeating {
                out.append(Part("repeat", Label(summary, systemImage: "repeat").labelStyle(.tightIcon)))
            } else {
                out.append(Part("repeat", Image(systemName: "repeat").help(summary)))
            }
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

/// Things' checkbox: a rounded square, filled blue with a tick when done or a cross when canceled, dashed for a
/// suggestion.
struct TodoCheckbox: View {
    let state: TodoState
    let tint: Color
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The state drawn. It follows `state` inside the box's own animation: a List cell doesn't animate a change that
    /// arrives with its row's new value, even inside `withAnimation`, so the box filled in a single frame.
    @State private var shown: TodoState
    /// Counts checks, to pop the box once for each.
    @State private var pops = 0

    init(state: TodoState, tint: Color = .blue, action: @escaping () -> Void) {
        self.state = state
        self.tint = tint
        self.action = action
        _shown = State(initialValue: state)
    }

    var body: some View {
        let ring = Palette.blue.opacity(0.28)
        Button(action: action) {
            box(shown)
                .frame(width: 18, height: 18)
                // Things' tick: as the box fills it swells a little inside a pale ring of its colour, then settles.
                .keyframeAnimator(initialValue: Pop(), trigger: pops) { box, pop in
                    box
                        .background {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(ring)
                                .padding(-3)
                                .opacity(pop.ring)
                        }
                        .scaleEffect(pop.scale)
                } keyframes: { _ in
                    KeyframeTrack(\.scale) {
                        CubicKeyframe(Motion.Pop.scale, duration: Motion.Pop.swell)
                        CubicKeyframe(1, duration: Motion.Pop.settle)
                    }
                    KeyframeTrack(\.ring) {
                        LinearKeyframe(1, duration: Motion.Pop.swell * 0.6)
                        LinearKeyframe(1, duration: Motion.Pop.swell * 0.4)
                        LinearKeyframe(0, duration: Motion.Pop.settle)
                    }
                }
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(CheckboxStyle())
        .onChange(of: state) { _, new in
            // The row stays where it is until the to-do goes to the Logbook.
            guard let animation = Motion.check(reduce: reduceMotion) else { shown = new; return }
            withAnimation(animation) { shown = new }
            if new == .completed || new == .canceled { pops += 1 }
        }
        .accessibilityLabel(state == .completed ? "Completed" : state == .canceled ? "Canceled" : "Complete")
    }

    private struct Pop {
        var scale: CGFloat = 1
        var ring: Double = 0
    }

    /// One box whose colour changes, rather than an empty box and a filled one crossfading, which flashed white
    /// halfway.
    @ViewBuilder private func box(_ state: TodoState) -> some View {
        if state == .suggested {
            Circle().strokeBorder(tint, style: StrokeStyle(lineWidth: 1.5, dash: [2.6, 2]))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5)
                    .fill(state == .completed || state == .canceled ? Palette.blue : Palette.checkFill)
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Palette.checkBorder, lineWidth: 1.5)
                    .opacity(state == .completed || state == .canceled ? 0 : 1)
                if state == .completed {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                } else if state == .canceled {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
        }
    }
}

/// A checkbox darkens while it's held down, as Things' does.
private struct CheckboxStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.brightness(configuration.isPressed ? -0.12 : 0)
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
            // Trashed to-dos aren't in the snapshot, so act on the ids.
            Button("Put Back") {
                undoManager?.beginUndoGrouping()
                for id in ids { library.restore(RecordRef(.todo, id), undo: undoManager) }
                undoManager?.endUndoGrouping()
                undoManager?.setActionName("Put Back")
            }
            historyButton
            Divider()
            Button("Delete Immediately…", role: .destructive) { model.askToDeleteImmediately(ids) }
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
            historyButton
            Divider()
            Button("Duplicate To-Do") { act { model.duplicate() } }
            Button("Delete", role: .destructive) { act { model.delete() } }
        }
    }

    @ViewBuilder private var historyButton: some View {
        if ids.count == 1, let id = ids.first { Button("History…") { model.showHistory(of: RecordRef(.todo, id)) } }
    }

    /// Acts on exactly the right-clicked rows.
    private func act(_ body: () -> Void) {
        model.expanded = nil
        model.selection = Set(ids)
        body()
    }
}
