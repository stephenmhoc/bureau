import BureauCore
import BureauKit
import Foundation

/// Item commands from Things' menus that the Mac adds on top of `WindowModel`: Get Info, Remove From Project/Area,
/// Convert to Project, New Repeating To-Do and New Heading with Selection.
extension WindowModel {
    /// ⌘I: opens the first target as its card.
    func getInfo() {
        guard expanded == nil, let first = orderedSelection.first else { return }
        open(first)
    }

    /// Whether any target is in a project or area.
    var canRemoveFromList: Bool {
        guard list != .trash else { return false }
        return targets.compactMap(library.snapshot.todo).contains { $0.area != nil || $0.project != nil || $0.heading != nil }
    }

    /// Takes the targets out of their project or area. They keep their When, and stay out of the Inbox.
    func removeFromList() {
        let todos = commandTargets().compactMap(library.snapshot.todo).filter { $0.area != nil || $0.project != nil || $0.heading != nil }
        guard !todos.isEmpty else { return }
        groupUndo("Remove From Project") {
            for t in todos {
                var f: Fields = ["area": .null, "project": .null, "heading": .null]
                if t.when == nil && !t.isSomeday { f["when"] = "anytime" }
                library.set(t.ref, f, undo: undo)
            }
        }
        if expanded != nil { expanded = nil }
    }

    /// A single open to-do, not in a project already, can become one.
    var canConvertToProject: Bool {
        guard targets.count == 1, let t = targets.first.flatMap(library.snapshot.todo) else { return false }
        return t.isOpen && list != .trash
    }

    /// Convert to Project: a project with the to-do's title, notes, When, deadline and area (or its project's area);
    /// each checklist item becomes a to-do in it, done ones done. The to-do itself goes to the Trash. One undo step.
    func convertToProject() {
        guard canConvertToProject, let t = commandTargets().first.flatMap(library.snapshot.todo) else { return }
        let s = library.snapshot
        let area = t.area ?? s.project(s.projectID(of: t))?.area
        var made: UUID?
        groupUndo("Convert to Project") {
            guard let p = library.addProject(t.title, area: area, undo: undo) else { return }
            made = p
            var f: Fields = [:]
            if !t.notes.isEmpty { f["notes"] = .string(t.notes) }
            if t.isSomeday { f["when"] = "someday" } else if let w = t.when { f["when"] = .string(w.description) }
            if let d = t.deadline { f["deadline"] = .string(d.description) }
            if !f.isEmpty { library.set(RecordRef(.project, p), f, undo: undo) }
            var after: UUID?
            for item in t.checklist {
                var extra: Fields = [:]
                if !t.tags.isEmpty { extra["tags"] = .array(t.tags.map { .string($0) }) }
                guard let id = library.addTodo(item.title, at: .project(p), after: after, fields: extra, undo: undo) else { continue }
                if item.done { library.complete(id, undo: undo) }
                after = id
            }
            library.delete(t.ref, undo: undo)
        }
        if let made {
            go(to: .project(made))
            renaming = RecordRef(.project, made)
        }
    }

    /// File › New Repeating To-Do: a new to-do in this list, open, with the Repeat popover showing. Closed with nothing
    /// typed or set, it goes again.
    func newRepeatingTodo() {
        guard let d = defaultPlacement else { return }
        if draft != nil { commitDraft() }
        var id: UUID?
        let tag = activeTag
        groupUndo("New To-Do") { id = library.addTodo("", at: d.placement, fields: tag.map { ["tags": .array([.string($0)])] } ?? [:], undo: undo) }
        guard let id else { return }
        open(id)
        blankTodo = id
        popover = EditorPopover(kind: .repeatRule, anchor: id)
    }

    /// The When picker's choice. A reminder keeps its time and moves to the new day, unless another time was typed; a
    /// to-do without a day has none.
    func choose(_ p: ParsedWhen) {
        let ids = commandTargets()
        let calendar = library.calendar
        let times = Dictionary(uniqueKeysWithValues: ids.map { id in
            (id, p.reminder ?? library.snapshot.todo(id)?.reminder.map {
                let c = calendar.dateComponents([.hour, .minute], from: $0)
                return TimeOfDay(hour: c.hour!, minute: c.minute!)
            })
        })
        Self.animated { groupUndo("Change When") {
            switch p.when {
            case .someday: setWhen(.someday)
            case .day(let d): setWhen(.day(d, evening: p.evening))
            }
            for id in ids {
                var reminder: Value = nil
                if let day = p.when.day, let time = times[id] ?? nil,
                   let at = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: day.date(calendar: calendar)) {
                    reminder = .string(ISO8601DateFormatter().string(from: at))
                }
                library.set(RecordRef(.todo, id), ["reminder": reminder], undo: undo)
            }
        } }
    }

    /// The When picker's Clear: no date, and no reminder.
    func clearWhen() {
        let ids = commandTargets()
        Self.animated { groupUndo("Change When") {
            setWhen(nil)
            for id in ids { library.set(RecordRef(.todo, id), ["reminder": nil], undo: undo) }
        } }
    }

    func clearReminders() {
        let ids = commandTargets()
        groupUndo("Clear Reminder") {
            for id in ids { library.set(RecordRef(.todo, id), ["reminder": nil], undo: undo) }
        }
    }

    /// File › New Heading with Selection: a heading in this project with the selected to-dos under it.
    var canAddHeadingWithSelection: Bool { canAddHeading && !orderedSelection.isEmpty && !isEditing }

    func newHeadingWithSelection() {
        guard canAddHeadingWithSelection, case .project(let p) = list else { return }
        let ids = orderedSelection
        groupUndo("New Heading") {
            guard let h = library.addHeading("New Heading", project: p, undo: undo) else { return }
            library.move(ids, to: .project(p, heading: h), undo: undo)
            renaming = RecordRef(.heading, h)
        }
    }

    func groupUndo(_ action: String, _ body: () -> Void) {
        undo?.beginUndoGrouping()
        body()
        undo?.endUndoGrouping()
        undo?.setActionName(action)
    }
}

// MARK: Trash

/// Deleting for good, from the Trash: everything in it, or some of its to-dos. It can't be undone, so it's asked first.
enum PurgeRequest: Equatable {
    case everything
    case todos([UUID])
}

extension WindowModel {
    var canEmptyTrash: Bool { library.trashCount > 0 }

    /// Bureau › Empty Trash… and the Trash's button: asks, then deletes everything in the Trash for good.
    func askToEmptyTrash() {
        guard canEmptyTrash else { return }
        if draft != nil { commitDraft() }
        purging = .everything
    }

    /// Delete Immediately, in the Trash: asks, then deletes these to-dos for good.
    func askToDeleteImmediately(_ ids: [UUID]) {
        guard list == .trash, !ids.isEmpty else { return }
        purging = .todos(ids)
    }

    /// Bureau › Empty Trash (⌥⇧⌘⌫): Things' second item, which empties the Trash without asking.
    func emptyTrashWithoutAsking() {
        guard canEmptyTrash else { return }
        if draft != nil { commitDraft() }
        purging = .everything
        finishPurging()
    }

    func finishPurging() {
        guard let request = purging else { return }
        purging = nil
        Self.animated {
            switch request {
            case .everything: library.reportingErrors(to: { self.lastError = $0 }) { library.emptyTrash() }
            case .todos(let ids):
                library.reportingErrors(to: { self.lastError = $0 }) { library.deleteImmediately(ids.map { RecordRef(.todo, $0) }) }
            }
        }
        selection = []
        expanded = nil
    }
}
