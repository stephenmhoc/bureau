import BureauKit
import SwiftUI

/// Things' When picker: Today, This Evening, a calendar, Someday and a reminder, or type ("fri", "tomorrow 6pm").
struct WhenPicker: View {
    let request: EditorRequest
    let model: ScreenModel
    let inPopover: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var month: Day
    /// Where the arrow keys are: among the choices, or among what the text could mean.
    @State private var stop: Stop?
    @State private var option = 0
    @State private var settingTime = false

    private nonisolated enum Stop: Hashable { case today, evening, day(Day), someday, reminder, clear }

    init(request: EditorRequest, model: ScreenModel, inPopover: Bool) {
        (self.request, self.model, self.inPopover) = (request, model, inPopover)
        let today = model.library.today
        _month = State(initialValue: max(model.values(of: request).first?.when?.when.day ?? today, today))
    }

    var body: some View {
        let values = model.values(of: request)
        if settingTime {
            ReminderTimePicker(when: values.first?.when, model: model, inPopover: inPopover) { settingTime = false } set: { time in
                model.choose(reminder: time, for: request)
                dismiss()
            }
            .transition(.opacity)
        } else {
            choices(values)
        }
    }

    private func choices(_ values: [EditorValues]) -> some View {
        let library = model.library, today = library.today, cal = library.calendar
        let options = options
        // Shown as chosen only when every to-do agrees.
        let current = Set(values.map(\.when)).count == 1 ? values.first?.when : nil
        let reminder = values.compactMap(\.when?.reminder).first
        let canClear = values.contains { $0.when != nil }
        return PickerFrame(title: "When?", prompt: "Type a date or time", symbol: "calendar", query: $query, inPopover: inPopover,
                           highlighted: query.isBlank ? stop.map(AnyHashable.init) : nil, usesSideKeys: true,
                           onKey: { key($0, options, canClear: canClear) }) {
            if query.isBlank {
                PickerRow(title: "Today", symbol: "star.fill", tint: Palette.star, isOn: current?.when.day == today && current?.evening == false,
                          isHighlighted: stop == .today) { act(.today) }.id(Stop.today)
                PickerRow(title: "This Evening", symbol: "moon.fill", tint: Palette.evening, isOn: current?.when.day == today && current?.evening == true,
                          isHighlighted: stop == .evening) { act(.evening) }.id(Stop.evening)
                MonthGrid(month: $month, selected: current?.when.day, cursor: day(stop), today: today, calendar: cal, from: today) { act(.day($0)) }
                PickerRow(title: "Someday", symbol: "archivebox", tint: Palette.someday, isOn: current == .someday,
                          isHighlighted: stop == .someday) { act(.someday) }.id(Stop.someday)
                HStack(spacing: 0) {
                    PickerRow(title: reminder == nil ? "Add Reminder" : "Reminder", symbol: "bell",
                              detail: reminder.map { DayText.time($0) }, isHighlighted: stop == .reminder) { act(.reminder) }
                    if reminder != nil {
                        Button { model.choose(reminder: nil, for: request); if request.todos.count > 1 { dismiss() } } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.metaIcon).frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove Reminder")
                    }
                }
                .id(Stop.reminder)
                if canClear {
                    PickerRow(title: "Clear", symbol: "xmark", isHighlighted: stop == .clear) { act(.clear) }.id(Stop.clear)
                }
            } else if options.isEmpty {
                PickerNote(text: "No date matches “\(query)”")
            } else {
                ForEach(Array(options.enumerated()), id: \.offset) { i, p in
                    let look = WhenLook(p, today: today)
                    PickerRow(title: DayText.when(p, today: today, calendar: cal), symbol: look.symbol, tint: look.tint,
                              detail: p.when.day.map { $0.date(calendar: cal).formatted(.dateTime.day().month(.abbreviated)) },
                              isHighlighted: i == option) { choose(p) }
                }
            }
        }
        .onChange(of: query) { option = 0 }
    }

    private var options: [ParsedWhen] {
        guard !query.isBlank else { return [] }
        let today = model.library.today, cal = model.library.calendar
        let parsed = WhenParser.parse(query, today: today, calendar: cal)
        return [parsed].compactMap { $0 } + WhenParser.suggestions(query, today: today, calendar: cal).filter { $0 != parsed }
    }

    private func day(_ s: Stop?) -> Day? { if case .day(let d) = s { d } else { nil } }

    private func act(_ s: Stop) {
        let today = model.library.today
        switch s {
        case .today: choose(ParsedWhen(today))
        case .evening: choose(ParsedWhen(today, evening: true))
        case .day(let d): choose(ParsedWhen(d))
        case .someday: choose(.someday)
        case .reminder: withAnimation(EditMotion.rows) { settingTime = true }
        case .clear: choose(nil)
        }
    }

    private func choose(_ p: ParsedWhen?) {
        model.choose(when: p, for: request)
        dismiss()
    }

    private func key(_ key: EditKey, _ options: [ParsedWhen], canClear: Bool) {
        if !query.isBlank {
            if key == .enter { if options.indices.contains(option) { choose(options[option]) } }
            else { option = Int?(option).moved(key, of: options.count) ?? 0 }
            return
        }
        if key == .enter { if let stop { act(stop) }; return }
        stop = next(key, canClear: canClear)
    }

    /// Down goes from the rows into the calendar and on through its weeks; past the month's last week it leaves for the
    /// rows below. Left and right go day by day, into other months.
    private func next(_ key: EditKey, canClear: Bool) -> Stop {
        let today = model.library.today, cal = model.library.calendar
        let first = max(Day(year: month.year, month: month.month, day: 1), today)
        let last = Day(year: month.year, month: month.month, day: 1).adding(.month, 1, calendar: cal).adding(days: -1, calendar: cal)
        switch (stop, key) {
        case (.day(let d), .left): return .day(max(d.adding(days: -1, calendar: cal), today))
        case (.day(let d), .right): return .day(d.adding(days: 1, calendar: cal))
        case (.day(let d), .up):
            let up = d.adding(days: -7, calendar: cal)
            return up < first ? .evening : .day(up)
        case (.day(let d), .down):
            let down = d.adding(days: 7, calendar: cal)
            return down > last ? .someday : .day(down)
        case (nil, .left), (nil, .right): return .day(max(first, today))
        case (nil, .up): return canClear ? .clear : .reminder
        case (nil, _), (.today, .up): return .today
        case (.today, .down), (.evening, .left), (.evening, .right): return .evening
        case (.today, _), (.evening, .up): return .today
        case (.evening, _): return .day(first)
        case (.someday, .up): return .day(last)
        case (.someday, .down), (.reminder, .left), (.reminder, .right): return .reminder
        case (.reminder, .up), (.someday, _): return .someday
        case (.reminder, _): return canClear ? .clear : .reminder
        case (.clear, .up): return .reminder
        case (.clear, _): return .clear
        case (.day, _): return stop ?? .today
        }
    }
}

/// The time for a reminder, on the day the to-do already has or today.
private struct ReminderTimePicker: View {
    let when: ParsedWhen?
    let model: ScreenModel
    let inPopover: Bool
    let back: () -> Void
    let set: (TimeOfDay) -> Void
    @State private var time: Date
    @State private var height: CGFloat = 0

    init(when: ParsedWhen?, model: ScreenModel, inPopover: Bool, back: @escaping () -> Void, set: @escaping (TimeOfDay) -> Void) {
        (self.when, self.model, self.inPopover, self.back, self.set) = (when, model, inPopover, back, set)
        let cal = model.library.calendar, now = model.library.now()
        let hour = cal.component(.hour, from: now)
        let isToday = (when?.when.day ?? model.library.today) == model.library.today
        let start = when?.reminder ?? TimeOfDay(hour: isToday ? min(hour + 1, 23) : 9)
        _time = State(initialValue: cal.date(bySettingHour: start.hour, minute: start.minute, second: 0, of: now) ?? now)
    }

    var body: some View {
        let cal = model.library.calendar, today = model.library.today
        let day = when?.when.day ?? today
        VStack(spacing: 8) {
            HStack {
                Button(action: back) { Image(systemName: "chevron.left").fontWeight(.semibold).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("Back")
                Spacer()
                Text("Reminder").font(.headline).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            Text(DayText.when(day, evening: when?.evening ?? false, today: today, calendar: cal)).font(.subheadline).foregroundStyle(Palette.muted)
            DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute).datePickerStyle(.wheel).labelsHidden()
            Button(action: confirm) {
                Text(when?.reminder == nil ? "Add Reminder" : "Change Reminder").fontWeight(.semibold).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 50).background(Capsule().fill(Palette.blue))
            }
            .buttonStyle(ChipStyle())
        }
        .padding(16)
        .frame(width: inPopover ? 344 : nil)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .frame(maxHeight: inPopover ? nil : .infinity, alignment: .top)
        .background { KeyCatcher(isActive: true, onKey: key).accessibilityHidden(true) }
        .presentationDetents([.height(max(height, 340)), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.pane)
    }

    private func confirm() {
        let c = model.library.calendar.dateComponents([.hour, .minute], from: time)
        set(TimeOfDay(hour: c.hour ?? 9, minute: c.minute ?? 0))
    }

    /// Up and down change the time by five minutes, left and right by an hour.
    private func key(_ key: EditKey) {
        func shift(_ minutes: Int) { withAnimation(EditMotion.rows) { time = time.addingTimeInterval(Double(minutes) * 60) } }
        switch key {
        case .up: shift(-5)
        case .down: shift(5)
        case .left: shift(-60)
        case .right: shift(60)
        case .enter: confirm()
        case .escape: back()
        default: break
        }
    }
}

/// The deadline: a calendar, or type a date.
struct DeadlinePicker: View {
    let request: EditorRequest
    let model: ScreenModel
    let inPopover: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var month: Day
    @State private var cursor: Day?
    /// The arrow keys are on Clear.
    @State private var onClear = false
    @State private var option = 0

    init(request: EditorRequest, model: ScreenModel, inPopover: Bool) {
        (self.request, self.model, self.inPopover) = (request, model, inPopover)
        _month = State(initialValue: model.values(of: request).first?.deadline ?? model.library.today)
    }

    var body: some View {
        let library = model.library, today = library.today, cal = library.calendar
        let values = model.values(of: request)
        let current = Set(values.map(\.deadline)).count == 1 ? values.first?.deadline : nil
        let options = options, canClear = values.contains { $0.deadline != nil }
        PickerFrame(title: "Deadline", prompt: "Type a date", symbol: "flag.fill", query: $query, inPopover: inPopover,
                    highlighted: onClear ? "clear" : nil, usesSideKeys: true, onKey: { key($0, options, current, canClear) }) {
            if query.isBlank {
                MonthGrid(month: $month, selected: current, cursor: cursor, today: today, calendar: cal, choose: choose)
                if canClear { PickerRow(title: "Clear", symbol: "xmark", isHighlighted: onClear) { choose(nil) }.id("clear") }
            } else if options.isEmpty {
                PickerNote(text: "No date matches “\(query)”")
            } else {
                ForEach(Array(options.enumerated()), id: \.element) { i, day in
                    PickerRow(title: DayText.when(day, today: today, calendar: cal), symbol: "flag.fill", tint: Palette.due,
                              detail: day.date(calendar: cal).formatted(.dateTime.day().month(.abbreviated)), isHighlighted: i == option) { choose(day) }
                }
            }
        }
        .onChange(of: query) { option = 0 }
    }

    /// The days the text could mean, most likely first.
    private var options: [Day] {
        guard !query.isBlank else { return [] }
        let today = model.library.today, cal = model.library.calendar
        let all = [WhenParser.parse(query, today: today, calendar: cal)].compactMap { $0 } + WhenParser.suggestions(query, today: today, calendar: cal)
        return all.compactMap(\.when.day).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private func choose(_ day: Day?) {
        model.choose(deadline: day, for: request)
        dismiss()
    }

    /// Down from the month's last week goes on to Clear, when there's something to clear.
    private func key(_ key: EditKey, _ options: [Day], _ current: Day?, _ canClear: Bool) {
        if !query.isBlank {
            if key == .enter { if options.indices.contains(option) { choose(options[option]) } }
            else { option = Int?(option).moved(key, of: options.count) ?? 0 }
            return
        }
        if key == .enter {
            if onClear { choose(nil) } else if let cursor { choose(cursor) }
            return
        }
        if onClear { if key == .up { onClear = false }; return }
        guard let now = cursor else { cursor = current ?? model.library.today; return }
        let by = switch key { case .up: -7; case .down: 7; case .left: -1; default: 1 }
        let next = now.adding(days: by, calendar: model.library.calendar)
        if key == .down, canClear, next.month != now.month { onClear = true } else { cursor = next }
    }
}

extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespaces).isEmpty }
}
