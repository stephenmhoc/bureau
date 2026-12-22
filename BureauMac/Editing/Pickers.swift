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

    /// A row's choice; nil is Clear.
    private func rows(_ options: [ParsedWhen]) -> [ParsedWhen?] {
        guard query.trimmingCharacters(in: .whitespaces).isEmpty else { return options }
        return [ParsedWhen(library.today), ParsedWhen(library.today, evening: true), .someday] + (hasWhen ? [nil] : [])
    }

    var body: some View {
        let suggestions = WhenParser.suggestions(query, today: library.today, calendar: library.calendar)
        let parsed = WhenParser.parse(query, today: library.today, calendar: library.calendar)
        let options = parsed.map { p in [p] + suggestions.filter { $0 != p } } ?? suggestions
        let choices = rows(options)
        VStack(alignment: .leading, spacing: 6) {
            TextField("When", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .modifier(PickerKeys(highlighted: $highlighted, count: choices.count))
                .onSubmit { if let i = highlighted, choices.indices.contains(i) { take(choices[i]) } }
                // The first match, once something is typed.
                .onChange(of: query) { _, q in highlighted = q.trimmingCharacters(in: .whitespaces).isEmpty ? nil : 0 }
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                PickerRow(title: "Today", symbol: "star.fill", tint: .yellow, highlighted: highlighted == 0) { take(choices[0]) }
                PickerRow(title: "This Evening", symbol: "moon.fill", tint: .indigo, highlighted: highlighted == 1) { take(choices[1]) }
                MonthGrid(selected: model.targets.first.flatMap(library.snapshot.todo)?.when, today: library.today,
                          calendar: library.calendar, from: library.today) { choose(ParsedWhen($0)) }
                PickerRow(title: "Someday", symbol: "archivebox.fill", tint: .brown, highlighted: highlighted == 2) { take(choices[2]) }
                if hasWhen {
                    Divider()
                    PickerRow(title: "Clear", symbol: "xmark.circle", highlighted: highlighted == 3) { take(nil) }
                }
            } else if options.isEmpty {
                Text("No date matches “\(query)”")
                    .foregroundStyle(.secondary)
                    .padding(8)
            } else {
                ForEach(Array(options.enumerated()), id: \.offset) { i, option in
                    PickerRow(title: DayText.when(option, today: library.today, calendar: library.calendar),
                              symbol: symbol(option), tint: tint(option), detail: detail(option), highlighted: i == highlighted) {
                        choose(option)
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 250)
        .onAppear { focused = true }
    }

    private func take(_ choice: ParsedWhen?) {
        if let choice { choose(choice) } else { clear() }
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

    private func choose(_ p: ParsedWhen) {
        let ids = model.targets
        model.undo?.beginUndoGrouping()
        switch p.when {
        case .someday: model.setWhen(.someday)
        case .day(let d): model.setWhen(.day(d, evening: p.evening))
        }
        for id in ids {
            guard let t = library.snapshot.todo(id) else { continue }
            var reminder: Value = nil
            if let time = p.reminder, case .day(let d) = p.when,
               let at = library.calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: d.date(calendar: library.calendar)) {
                reminder = .string(ISO8601DateFormatter().string(from: at))
            }
            if reminder != nil || t.reminder != nil { library.set(t.ref, ["reminder": reminder], undo: model.undo) }
        }
        model.undo?.endUndoGrouping()
        model.undo?.setActionName("Change When")
        model.popover = nil
    }

    private func clear() {
        model.undo?.beginUndoGrouping()
        model.setWhen(nil)
        for t in model.targets.compactMap(library.snapshot.todo) where t.reminder != nil {
            library.set(t.ref, ["reminder": nil], undo: model.undo)
        }
        model.undo?.endUndoGrouping()
        model.undo?.setActionName("Change When")
        model.popover = nil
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
    let model: WindowModel
    @State private var newTag = ""
    @State private var highlighted: Int?
    @FocusState private var focused: Bool

    private var library: Library { model.library }

    var body: some View {
        let targets = model.targets.compactMap(library.snapshot.todo)
        let all = Array(Set(library.allTags + targets.flatMap(\.tags))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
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

    private func isOn(_ tag: String, _ targets: [Todo]) -> Bool { !targets.isEmpty && targets.allSatisfy { $0.tags.contains(tag) } }

    private func take(_ row: Row, _ targets: [Todo]) {
        // Typing a tag's name out adds it, even if it's there already.
        let typedOut = row.tag.caseInsensitiveCompare(newTag.trimmingCharacters(in: .whitespaces)) == .orderedSame
        model.applyTags([row.tag], adding: typedOut || !isOn(row.tag, targets))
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
