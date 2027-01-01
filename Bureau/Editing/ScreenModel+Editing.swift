import BureauCore
import BureauKit
import Foundation

/// What a picker shows as set, for one to-do or the one being typed.
struct EditorValues: Equatable {
    var when: ParsedWhen?
    var deadline: Day?
    var tags: [String] = []
    var place: TodoPlacement
    var rule: RepeatRule?
    var isRepeating = false
}

/// What the pickers do, to one to-do or several, or to the one being typed. Each choice is one undo step.
extension ScreenModel {
    func values(of request: EditorRequest) -> [EditorValues] {
        if request.isDraft {
            guard let d = draft else { return [] }
            let r = d.reading(in: library)
            return [EditorValues(when: r.when, deadline: r.deadline, tags: r.tags, place: r.destination ?? d.placement,
                                 rule: d.rule, isRepeating: d.rule != nil)]
        }
        let s = library.snapshot
        // A note has only tags of what's picked here.
        if let first = request.todos.first, s.note(first) != nil { return request.todos.compactMap { s.note($0) }.map { EditorValues(tags: $0.tags, place: .inbox) } }
        return request.todos.compactMap(s.todo).map { t in
            let place: TodoPlacement = if let p = s.projectID(of: t) { .project(p, heading: t.heading) }
                else if let a = t.area { .area(a) } else { .inbox }
            return EditorValues(when: when(of: t), deadline: t.deadline, tags: t.tags, place: place,
                                rule: t.repeatRule.flatMap { RepeatRule($0) }, isRepeating: t.isRepeating)
        }
    }

    func when(of t: Todo) -> ParsedWhen? {
        t.when.map { ParsedWhen($0, evening: t.evening, reminder: t.reminder.map(time)) }
    }

    private func time(_ date: Date) -> TimeOfDay {
        let c = library.calendar.dateComponents([.hour, .minute], from: date)
        return TimeOfDay(hour: c.hour ?? 0, minute: c.minute ?? 0)
    }

    // MARK: Choices

    /// Sets When. A reminder already set keeps its time on the new day, unless `p` has its own. nil clears both.
    func choose(when p: ParsedWhen?, for request: EditorRequest) {
        if let d = draftFor(request) {
            var p = p
            if p?.when.day != nil, p?.reminder == nil { p?.reminder = d.reading(in: library).when?.reminder }
            d.takeWords(.when, in: library)
            d.when = p
        } else {
            change("Change When", request.todos) { setWhenAndReminder($0, p) }
        }
    }

    /// Adds, changes or (nil) takes away the reminder. A to-do with no day gets today.
    func choose(reminder: TimeOfDay?, for request: EditorRequest) {
        func with(_ w: ParsedWhen?) -> ParsedWhen? {
            guard let w, w.when.day != nil else { return reminder.map { ParsedWhen(library.today, reminder: $0) } ?? w }
            return ParsedWhen(when: w.when, evening: w.evening, reminder: reminder)
        }
        if let d = draftFor(request) {
            let w = with(d.reading(in: library).when)
            d.takeWords(.when, in: library)
            d.when = w
        } else {
            change("Change Reminder", request.todos) { ids in
                for t in ids.compactMap(library.snapshot.todo) {
                    if t.when == nil, reminder != nil { library.setWhen([t.id], .day(library.today), undo: undo) }
                    let day = library.snapshot.todo(t.id)?.when
                    library.set(t.ref, ["reminder": value(reminder, on: day)], undo: undo)
                }
            }
        }
    }

    func choose(deadline: Day?, for request: EditorRequest) {
        if let d = draftFor(request) {
            d.takeWords(.deadline, in: library)
            d.deadline = deadline
        } else {
            change("Change Deadline", request.todos) { ids in for id in ids { library.setDeadline(id, deadline, undo: undo) } }
        }
    }

    func choose(place: TodoPlacement, for request: EditorRequest) {
        if let d = draftFor(request) {
            d.takeWords(.container, in: library)
            d.destination = place
        } else {
            change("Move", request.todos) { library.move($0, to: place, undo: undo) }
        }
    }

    func choose(tag: String, on: Bool, for request: EditorRequest) {
        func with(_ tags: [String]) -> [String] {
            let others = tags.filter { $0.caseInsensitiveCompare(tag) != .orderedSame }
            return on ? (others.count == tags.count ? tags + [tag] : tags) : others
        }
        if let d = draftFor(request) {
            let tags = with(d.reading(in: library).tags)
            d.takeWords(.tag, in: library)
            d.tags = tags
        } else {
            // The picker stays open for more, so a selection stays too.
            change("Change Tags", request.todos, finishes: false) { ids in
                for id in ids { if let tags = library.snapshot.todo(id)?.tags ?? library.snapshot.note(id)?.tags { library.setTags(id, with(tags), undo: undo) } }
            }
        }
    }

    func choose(rule: RepeatRule?, for request: EditorRequest) {
        if let d = draftFor(request) {
            d.rule = rule
        } else {
            change(rule == nil ? "Don’t Repeat" : "Repeat", request.todos) { setRepeat($0, rule) }
        }
    }

    private func draftFor(_ request: EditorRequest) -> TodoDraft? { request.isDraft ? draft : nil }

    /// Saves what's being typed, then makes a change to to-dos as one undo step.
    private func change(_ name: String, _ ids: [UUID], finishes: Bool = true, _ body: ([UUID]) -> Void) {
        flushEdits()
        Self.animated { session.perform { undo.step(name) { body(ids) } } }
        if finishes { finished(with: ids) }
    }

    // MARK: Changes

    private func setWhenAndReminder(_ ids: [UUID], _ p: ParsedWhen?) {
        let times = Dictionary(ids.compactMap(library.snapshot.todo).map { ($0.id, p?.reminder ?? $0.reminder.map(time)) }) { a, _ in a }
        let choice: WhenChoice? = switch p?.when {
        case nil: nil
        case .day(let d): .day(d, evening: p?.evening ?? false)
        }
        library.setWhen(ids, choice, undo: undo)
        for id in ids {
            library.set(RecordRef(.todo, id), ["reminder": value(times[id] ?? nil, on: p?.when.day)], undo: undo)
        }
    }

    private func setRepeat(_ ids: [UUID], _ rule: RepeatRule?) {
        for t in ids.compactMap(library.snapshot.todo) {
            // A repeating to-do needs a first date; start it today, as Things does.
            if rule != nil, t.when == nil { library.setWhen([t.id], .day(library.today), undo: undo) }
            var f: Fields = ["repeat": rule?.value ?? nil]
            if let r = rule?.reminder { f["reminder"] = value(r, on: library.snapshot.todo(t.id)?.when) }
            library.set(t.ref, f, undo: undo)
        }
    }

    private func value(_ time: TimeOfDay?, on day: Day?) -> Value {
        guard let time, let day, let at = library.calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0,
                                                                of: day.date(calendar: library.calendar)) else { return .null }
        return .string(ISO8601DateFormatter().string(from: at))
    }

    /// For the commands that set a day without a picker.
    func setWhen(_ ids: [UUID], _ when: WhenChoice?) {
        let p: ParsedWhen? = switch when {
        case .day(let d, let evening): ParsedWhen(d, evening: evening)
        case .anytime, nil: nil
        }
        change("Change When", ids) {
            setWhenAndReminder($0, p)
            // Which also files it.
            if when == .anytime { library.setWhen($0, .anytime, undo: undo) }
        }
    }

    func setFocus(_ ids: [UUID], _ on: Bool) {
        flushEdits()
        // An open one stays where it is until its card closes.
        move(ids.filter { $0 != openTodo }) {
            session.perform { undo.step(on ? "Focus" : "Remove from Focus") { library.setFocus(ids, on, undo: undo) } }
        }
        finished(with: ids)
    }

    // MARK: Saving a new to-do

    /// Makes the to-do `d` describes, as one undo step. nil if it couldn't be made.
    func make(_ d: TodoDraft) -> UUID? {
        let r = d.reading(in: library)
        let after: UUID? = if case .after(let id) = d.spot { id } else { nil }
        let notes = d.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        var made: UUID?
        undo.step("New To-Do") {
            made = session.add([r.title], at: d.placement, after: after, section: d.section, notes: notes).first
            guard let id = made else { return }
            if d.spot == .start { session.drop([id], into: d.section, at: 0) }
            session.perform {
                // The list last: a date takes one out of the Inbox, unless that's where I put it.
                if r.when != d.startingWhen { setWhenAndReminder([id], r.when) }
                if let place = r.destination, place != d.placement { library.move([id], to: place, undo: undo) }
                if let day = r.deadline { library.setDeadline(id, day, undo: undo) }
                if !r.tags.isEmpty { library.setTags(id, r.tags, undo: undo) }
                if !d.items.isEmpty { library.setChecklist(id, d.items, undo: undo) }
                if let rule = d.rule { setRepeat([id], rule) }
            }
        }
        // Once it has its date: it may not be for today at all.
        session.reveal([made].compactMap(\.self))
        return made
    }

    /// "Goes to Upcoming, Saturday": where a new to-do will be, when what's typed or picked changes that.
    func destinationText(_ d: TodoDraft, _ r: TodoDraft.Reading) -> String? {
        let s = library.snapshot
        let list: String? = switch r.destination == d.placement ? nil : r.destination {
        case .project(let id, let h): s.heading(h)?.title ?? s.project(id)?.title
        case .area(let id): s.area(id)?.title
        case .inbox: "Inbox"
        default: nil
        }
        let date = r.when == d.startingWhen ? nil : r.when.map { DayText.when($0, today: library.today, calendar: library.calendar) }
        let isLater = r.when?.when.day.map { $0 > library.today } ?? false
        var parts = [list, date].compactMap { $0 }
        if list == nil, date != nil, isLater, session.list != .upcoming { parts.insert("Upcoming", at: 0) }
        if parts.isEmpty, r.when == nil, d.startingWhen != nil { parts = [s.area(library.defaultArea)?.title ?? "Inbox"] }
        return parts.isEmpty ? nil : "Goes to " + parts.joined(separator: ", ")
    }
}

extension DayText {
    static func time(_ t: TimeOfDay) -> String {
        let h = t.hour % 12 == 0 ? 12 : t.hour % 12
        return (t.minute == 0 ? "\(h)" : String(format: "%d:%02d", h, t.minute)) + (t.hour < 12 ? "am" : "pm")
    }
}

extension ScreenModel {
    func setTags(_ id: UUID, _ tags: [String]) {
        change("Change Tags", [id]) { _ in library.setTags(id, tags, undo: undo) }
    }
}
