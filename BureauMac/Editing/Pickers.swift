import BureauCore
import BureauKit
import SwiftUI

/// The popover for a When, Deadline, Move, Tags or Repeat command. Each acts on the window's targets.
struct EditorPopoverContent: View {
    let kind: EditorPopover.Kind
    let model: WindowModel

    var body: some View {
        switch kind {
        case .when: WhenPicker(model: model)
        case .deadline: DeadlinePicker(model: model)
        case .move: MovePicker(model: model)
        case .tags: TagPicker(model: model)
        case .repeatRule: RepeatPicker(model: model)
        case .linkNote:
            if let id = model.targets.first {
                LinkPicker(from: RecordRef(.todo, id), to: .note, library: model.library, undo: model.undo) { [model] in model.popover = nil }
            }
        }
    }
}

/// A full-width row in a picker: icon, title, and an optional detail on the right.
struct PickerRow: View {
    let title: String
    var symbol: String?
    var tint: Color = .secondary
    var detail: String?
    var highlighted = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol).foregroundStyle(tint).frame(width: 16)
                }
                Text(title)
                Spacer()
                if let detail { Text(detail).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 5).fill(highlighted ? Color.accentColor.opacity(0.15) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

/// The keyboard in a picker: ↑ and ↓ in its field move the highlight through its rows, going round at the ends, and
/// Return takes the one highlighted.
struct PickerKeys: ViewModifier {
    @Binding var highlighted: Int?
    let count: Int

    func body(content: Content) -> some View {
        content
            .onKeyPress(.downArrow) { highlighted = Self.step(from: highlighted, by: 1, count: count); return .handled }
            .onKeyPress(.upArrow) { highlighted = Self.step(from: highlighted, by: -1, count: count); return .handled }
    }

    static func step(from i: Int?, by n: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let i else { return n > 0 ? 0 : count - 1 }
        return (min(i, count - 1) + n + count) % count
    }
}

// MARK: When

/// Things' When picker: Today, This Evening, a calendar and Someday, or type ("fri", "tomorrow 6pm", "in 3 days").
struct WhenPicker: View {
    let model: WindowModel
    @State private var query = ""
    @State private var highlighted: Int?
    @FocusState private var focused: Bool

    private var library: Library { model.library }

    private enum Choice: Hashable { case when(ParsedWhen), clearReminder, clear }

    private func rows(_ options: [ParsedWhen]) -> [Choice] {
        guard query.trimmingCharacters(in: .whitespaces).isEmpty else { return options.map { .when($0) } }
        let presets = [ParsedWhen(library.today), ParsedWhen(library.today, evening: true), .someday]
        return presets.map { .when($0) } + (reminder != nil ? [.clearReminder] : []) + (hasWhen ? [.clear] : [])
    }

    /// The first target's reminder.
    private var reminder: Date? { model.targets.lazy.compactMap(library.snapshot.todo).compactMap(\.reminder).first }

    var body: some View {
        let suggestions = WhenParser.suggestions(query, today: library.today, calendar: library.calendar)
        let parsed = WhenParser.parse(query, today: library.today, calendar: library.calendar)
        let options = parsed.map { p in [p] + suggestions.filter { $0 != p } } ?? suggestions
        let choices = rows(options)
        let picked = highlighted.flatMap { choices.indices.contains($0) ? choices[$0] : nil }
        VStack(alignment: .leading, spacing: 6) {
            TextField("When", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .modifier(PickerKeys(highlighted: $highlighted, count: choices.count))
                .onSubmit { if let picked { take(picked) } }
                // The first match, once something is typed.
                .onChange(of: query) { _, q in highlighted = q.trimmingCharacters(in: .whitespaces).isEmpty ? nil : 0 }
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                PickerRow(title: "Today", symbol: "star.fill", tint: .yellow, highlighted: picked == choices[0]) { take(choices[0]) }
                PickerRow(title: "This Evening", symbol: "moon.fill", tint: .indigo, highlighted: picked == choices[1]) { take(choices[1]) }
                MonthGrid(selected: model.targets.first.flatMap(library.snapshot.todo)?.when, today: library.today,
                          calendar: library.calendar, from: library.today) { take(.when(ParsedWhen($0))) }
                PickerRow(title: "Someday", symbol: "archivebox.fill", tint: .brown, highlighted: picked == choices[2]) { take(choices[2]) }
                if hasWhen || reminder != nil { Divider() }
                if let reminder {
                    PickerRow(title: "Clear Reminder", symbol: "clock", detail: DayText.time(reminder), highlighted: picked == .clearReminder) {
                        take(.clearReminder)
                    }
                }
                if hasWhen {
                    PickerRow(title: "Clear", symbol: "xmark.circle", highlighted: picked == .clear) { take(.clear) }
                }
            } else if options.isEmpty {
                Text("No date matches “\(query)”")
                    .foregroundStyle(.secondary)
                    .padding(8)
            } else {
                ForEach(Array(options.enumerated()), id: \.offset) { i, option in
                    PickerRow(title: DayText.when(option, today: library.today, calendar: library.calendar),
                              symbol: symbol(option), tint: tint(option), detail: detail(option), highlighted: i == highlighted) {
                        take(.when(option))
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 250)
        .onAppear { focused = true }
    }

    private func take(_ choice: Choice) {
        switch choice {
        case .when(let p): model.choose(p)
        case .clearReminder: model.clearReminders()
        case .clear: model.clearWhen()
        }
        model.popover = nil
    }

    private var hasWhen: Bool {
        model.targets.compactMap(library.snapshot.todo).contains { $0.when != nil || $0.isSomeday }
    }

    private func symbol(_ p: ParsedWhen) -> String {
        switch p.when {
        case .someday: "archivebox.fill"
        case .day(let d): d == library.today ? (p.evening ? "moon.fill" : "star.fill") : "calendar"
        }
    }

    private func tint(_ p: ParsedWhen) -> Color {
        switch p.when {
        case .someday: .brown
        case .day(let d): d == library.today ? (p.evening ? .indigo : .yellow) : .red
        }
    }

    /// The date itself, for words like "next fri" whose label doesn't say which day.
    private func detail(_ p: ParsedWhen) -> String? {
        guard case .day(let d) = p.when else { return nil }
        return d.date(calendar: library.calendar).formatted(.dateTime.day().month(.abbreviated))
    }
}

// MARK: Deadline

struct DeadlinePicker: View {
    let model: WindowModel
    @State private var query = ""
    @FocusState private var focused: Bool

    private var library: Library { model.library }

    var body: some View {
        let parsed = WhenParser.parse(query, today: library.today, calendar: library.calendar)?.when.day
        VStack(alignment: .leading, spacing: 6) {
            Label("Deadline", systemImage: "flag.fill")
                .font(.headline)
                .foregroundStyle(.red)
                .padding(.horizontal, 4)
            TextField("Type a date", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { if let parsed { choose(parsed) } }
            if !query.isEmpty {
                if let parsed {
                    PickerRow(title: DayText.when(parsed, today: library.today, calendar: library.calendar), symbol: "flag.fill",
                              tint: .red, highlighted: true) { choose(parsed) }
                } else {
                    Text("No date matches “\(query)”").foregroundStyle(.secondary).padding(8)
                }
            } else {
                MonthGrid(selected: model.targets.first.flatMap(library.snapshot.todo)?.deadline, today: library.today,
                          calendar: library.calendar, choose: choose)
                if model.targets.compactMap(library.snapshot.todo).contains(where: { $0.deadline != nil }) {
                    Divider()
                    PickerRow(title: "Clear", symbol: "xmark.circle") {
                        model.setDeadline(nil)
                        model.popover = nil
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 250)
        .onAppear { focused = true }
    }

    private func choose(_ day: Day) {
        model.setDeadline(day)
        model.popover = nil
    }
}

// MARK: Move

/// Moves to-dos to the Inbox, an area, a project or one of its headings. Type to filter.
struct MovePicker: View {
    let model: WindowModel
    @State private var query = ""
    @State private var highlighted: Int?
    @FocusState private var focused: Bool

    private var library: Library { model.library }

    private struct Destination: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let indent: CGFloat
        let placement: TodoPlacement
    }

    private var destinations: [Destination] {
        let s = library.snapshot
        var out = [Destination(id: "inbox", title: "Inbox", symbol: "tray.fill", indent: 0, placement: .inbox)]
        func project(_ p: Project, indent: CGFloat) {
            out.append(Destination(id: p.id.uuidString, title: p.title, symbol: "circle", indent: indent, placement: .project(p.id)))
            for h in s.headings where h.project == p.id && !h.archived {
                out.append(Destination(id: h.id.uuidString, title: h.title, symbol: "text.line.first.and.arrowtriangle.forward",
                                       indent: indent + 16, placement: .project(p.id, heading: h.id)))
            }
        }
        for p in s.projects where p.area == nil && p.isOpen { project(p, indent: 0) }
        for a in s.areas {
            out.append(Destination(id: a.id.uuidString, title: a.title, symbol: areaSymbol(a.title), indent: 0, placement: .area(a.id)))
            for p in s.projects where p.area == a.id && p.isOpen { project(p, indent: 16) }
        }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? out : out.filter { $0.title.lowercased().contains(q) }.map {
            Destination(id: $0.id, title: $0.title, symbol: $0.symbol, indent: 0, placement: $0.placement)
        }
    }

    var body: some View {
        let list = destinations
        VStack(alignment: .leading, spacing: 6) {
            TextField("Move to…", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .modifier(PickerKeys(highlighted: $highlighted, count: list.count))
                .onSubmit { if let i = highlighted, list.indices.contains(i) { move(list[i].placement) } }
                .onChange(of: query) { _, q in highlighted = q.trimmingCharacters(in: .whitespaces).isEmpty ? nil : 0 }
            if list.isEmpty { Text("No list matches “\(query)”").foregroundStyle(.secondary).padding(8) }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, d in
                            PickerRow(title: d.title, symbol: d.symbol, tint: d.symbol == "tray.fill" ? .blue : .secondary,
                                      highlighted: i == highlighted) { move(d.placement) }
                                .padding(.leading, d.indent)
                        }
                    }
                }
                .frame(maxHeight: 320)
                .onChange(of: highlighted) { _, i in if let i, list.indices.contains(i) { proxy.scrollTo(list[i].id) } }
            }
        }
        .padding(10)
        .frame(width: 270)
        .onAppear { focused = true }
    }

    private func move(_ placement: TodoPlacement) {
        model.move(to: placement)
        model.popover = nil
    }
}

// MARK: Tags

/// Type to filter the tags or make one. ↑ and ↓ then Return add a tag, or take away one that's ticked.
struct TagPicker: View {
    let library: Library
    /// The tags of each thing it's for, now.
    let tagged: () -> [[String]]
    let apply: (_ tags: [String], _ adding: Bool) -> Void
    @State private var newTag = ""
    @State private var highlighted: Int?
    @FocusState private var focused: Bool

    /// For the to-dos a command acts on.
    init(model: WindowModel) {
        library = model.library
        tagged = { model.targets.compactMap { model.library.snapshot.todo($0)?.tags } }
        apply = model.applyTags
    }

    /// For notes.
    init(ids: [UUID], library: Library, undo: UndoManager?) {
        self.library = library
        tagged = { ids.compactMap { library.snapshot.note($0)?.tags } }
        apply = { library.changeTags(ids, $0, adding: $1, undo: undo) }
    }

    var body: some View {
        let targets = tagged()
        let all = Array(Set(library.allTags + targets.flatMap(\.self))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let rows = Self.rows(typed: newTag, all: all)
        VStack(alignment: .leading, spacing: 6) {
            TextField("New Tag", text: $newTag)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .modifier(PickerKeys(highlighted: $highlighted, count: rows.count))
                .onSubmit { if let i = highlighted, rows.indices.contains(i) { take(rows[i], targets) } }
                .onChange(of: newTag) { _, t in highlighted = t.trimmingCharacters(in: .whitespaces).isEmpty ? nil : 0 }
            if all.isEmpty {
                Text("Type a tag and press Return.").foregroundStyle(.secondary).padding(6)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element) { i, row in
                            let on = isOn(row.tag, targets)
                            PickerRow(title: row.isNew ? "New Tag “\(row.tag)”" : row.tag, symbol: row.isNew ? "plus" : on ? "checkmark" : "tag",
                                      tint: on ? .accentColor : .secondary, highlighted: i == highlighted) { take(row, targets) }
                        }
                    }
                }
                .frame(maxHeight: 260)
                .onChange(of: highlighted) { _, i in if let i, rows.indices.contains(i) { proxy.scrollTo(rows[i]) } }
            }
        }
        .padding(10)
        .frame(width: 220)
        .onAppear { focused = true }
    }

    struct Row: Hashable {
        var tag: String
        var isNew = false
    }

    /// The tag typed comes first, an existing one or a new one to make, then the others containing what's typed.
    static func rows(typed: String, all: [String]) -> [Row] {
        let t = typed.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return all.map { Row(tag: $0) } }
        let same = all.first { $0.caseInsensitiveCompare(t) == .orderedSame }
        return [same.map { Row(tag: $0) } ?? Row(tag: t, isNew: true)]
            + all.filter { $0 != same && $0.localizedCaseInsensitiveContains(t) }.map { Row(tag: $0) }
    }

    private func isOn(_ tag: String, _ targets: [[String]]) -> Bool { !targets.isEmpty && targets.allSatisfy { $0.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } } }

    private func take(_ row: Row, _ targets: [[String]]) {
        // Typing a tag's name out adds it, even if it's there already.
        let typedOut = row.tag.caseInsensitiveCompare(newTag.trimmingCharacters(in: .whitespaces)) == .orderedSame
        apply([row.tag], typedOut || !isOn(row.tag, targets))
        newTag = ""
    }
}

// MARK: Repeat

/// Repeat in words ("every weekday", "every 2 weeks on mon", "monthly on the last fri", "every day after completion").
struct RepeatPicker: View {
    let model: WindowModel
    @State private var text = ""
    @FocusState private var focused: Bool

    private var library: Library { model.library }

    var body: some View {
        let rule = RepeatRule.parse(text)
        VStack(alignment: .leading, spacing: 6) {
            Label("Repeat", systemImage: "repeat").font(.headline).padding(.horizontal, 4)
            TextField("e.g. every weekday", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { if let rule { apply(rule) } }
            if text.isEmpty {
                ForEach(["every day", "every weekday", "every week", "every month", "every year"], id: \.self) { phrase in
                    if let r = RepeatRule.parse(phrase) {
                        PickerRow(title: r.summary, symbol: "repeat") { apply(r) }
                    }
                }
            } else if let rule {
                PickerRow(title: rule.summary, symbol: "repeat", tint: .accentColor, highlighted: true) { apply(rule) }
            } else {
                Text("Try “every 2 weeks” or “monthly on the 1st”.").foregroundStyle(.secondary).padding(6)
            }
            if model.targets.compactMap(library.snapshot.todo).contains(where: \.isRepeating) {
                Divider()
                PickerRow(title: "Don’t Repeat", symbol: "xmark.circle") { apply(nil) }
            }
        }
        .padding(10)
        .frame(width: 260)
        .onAppear { focused = true }
    }

    private func apply(_ rule: RepeatRule?) {
        let todos = model.targets.compactMap(library.snapshot.todo)
        model.undo?.beginUndoGrouping()
        for t in todos {
            var f: Fields = ["repeat": rule?.value ?? nil]
            // A repeating to-do needs a first date; start it today, as Things does.
            if rule != nil, t.when == nil { f["when"] = .string(library.today.description) }
            library.set(t.ref, f, undo: model.undo)
        }
        model.undo?.endUndoGrouping()
        model.undo?.setActionName(rule == nil ? "Don’t Repeat" : "Repeat")
        model.popover = nil
    }
}
