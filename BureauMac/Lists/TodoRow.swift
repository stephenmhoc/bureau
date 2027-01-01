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
                TodoMeta(todo: todo, list: list, showsContext: model.showsContext(of: todo, in: list), openResult: list == .trash ? nil : { model.openResult(of: todo) })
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
        .accessibilityActions { if list != .trash, let note = todo.resultNote(in: library.snapshot) { Button("Open \(note.displayTitle)") { model.openResult(of: todo) } } }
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
    /// Opens the note an agent handed over, where that can be done.
    var openResult: (() -> Void)?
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
        let worker = todo.worker, work = todo.work
        var isAsking = false
        if case .asking = work { isAsking = true }
        if todo.focus, todo.isOpen, list != .today {
            out.append(Part("focus", Image(systemName: "target").foregroundStyle(Palette.focus).help("Focus").accessibilityLabel("Focus")))
        }
        // What it asks says as much.
        if todo.needsYou, !isAsking {
            out.append(Part("needs", Text("Needs you").fontWeight(.semibold).foregroundStyle(Palette.needsYou)))
        }
        if let agent = todo.agentName, agent != worker || work == nil {
            out.append(Part("agent", AgentBadge(name: agent).fixedSize()))
        }
        if let worker, let work {
            out.append(Part("work", AgentBadge(name: worker, label: AgentWords.label(todo, work, worker)).fixedSize()))
            // The words give way first when there isn't room.
            if let line = AgentWords.line(work) {
                out.append(Part("line", Text(verbatim: line).foregroundStyle(isAsking ? Palette.needsYou : Palette.muted).truncationMode(.tail).help(line).layoutPriority(-1)))
            }
            if case .done = work, let note = todo.resultNote(in: s) {
                let label = Label { Text(note.displayTitle).fontWeight(.medium).foregroundStyle(openResult == nil ? Palette.muted : Palette.textButton) } icon: { Image(systemName: "note.text") }.labelStyle(.tightIcon(Palette.note))
                out.append(Part("result", Group {
                    if let openResult { Button(action: openResult) { label.contentShape(Rectangle()) }.buttonStyle(.plain).help("Open Note") } else { label }
                }))
            }
        }
        // Found on a handwritten page, which is who's suggesting it.
        if todo.state == .suggested, let scan = todo.pageNote.flatMap({ s.note($0)?.scan }) {
            out.append(Part("page", Label(scan.pageName, systemImage: "pencil").labelStyle(.tightIcon(Palette.note))))
        }
        if let r = todo.reminder {
            out.append(Part("reminder", Label(DayText.time(r), systemImage: "clock").labelStyle(.tightIcon)))
        }
        if !list.usesTodayOrder, list != .logbook {
            if let w = todo.when, w > today {
                out.append(Part("when", Label(DayText.when(w, evening: todo.evening, today: today, calendar: cal), systemImage: "calendar")
                    .labelStyle(.tightIcon)))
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

/// The right-click menu on one or more to-dos.
struct TodoContextMenu: View {
    let ids: [UUID]
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let todos = ids.compactMap(library.snapshot.todo)
        if model.list == .trash {
            // What's in the Trash isn't in the snapshot, so act on the ids: to-dos, projects, areas and headings.
            Button("Put Back") {
                WindowModel.animated { library.putBack(ids, undo: undoManager) }
                model.selection = []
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
            if todos.contains(where: \.isOpen) {
                let open = todos.filter(\.isOpen), isFocus = !open.isEmpty && open.allSatisfy(\.focus)
                Button(isFocus ? "Remove from Focus" : "Focus") { act { model.setFocus(!isFocus) } }
            }
            Menu("When") {
                Button("Today") { act { model.setWhen(.day(library.today)) } }
                Button("This Evening") { act { model.setWhen(.day(library.today, evening: true)) } }
                Button("Tomorrow") { act { model.setWhen(.day(library.today.adding(days: 1, calendar: library.calendar))) } }
                Button("Anytime") { act { model.setWhen(nil) } }
                Divider()
                Button("Choose…") { act { model.show(.when) } }
            }
            Button("Deadline…") { act { model.show(.deadline) } }
            Button("Tags…") { act { model.show(.tags) } }
            Button("Move…") { act { model.show(.move) } }
            let open = todos.filter(\.isOpen)
            if !open.isEmpty {
                Menu("Give to") { GiveToItems(todos: open, library: library) { agent in act { model.give(to: agent) } } }
                if open.contains(where: { $0.assignee != nil }) { Button("Take Back") { act { model.give(to: nil) } } }
            } else if todos.count == 1, let done = todos.first, case .done = done.work {
                if done.resultNote(in: library.snapshot) != nil { Button("Open Result") { model.openResult(of: done) } }
                Button("Send Back…") { model.beginSendingBack(done.id) }
            }
            historyButton
            Divider()
            Button("Duplicate To-Do") { act { model.duplicate() } }
            if ids.count == 1, let id = ids.first { Button("Copy Link") { NoteLinks.copy(id, in: library.snapshot) } }
            Button("Delete", role: .destructive) { act { model.delete() } }
        }
    }

    @ViewBuilder private var historyButton: some View {
        if ids.count == 1, let id = ids.first {
            let ref = model.list == .trash ? library.trashedLists().first { $0.id == id }?.ref : nil
            Button("History…") { model.showHistory(of: ref ?? RecordRef(.todo, id)) }
        }
    }

    /// Acts on exactly the right-clicked rows.
    private func act(_ body: () -> Void) {
        model.expanded = nil
        model.selection = Set(ids)
        body()
    }
}
