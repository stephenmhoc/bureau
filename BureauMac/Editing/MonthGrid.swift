import BureauKit
import SwiftUI

/// A month of days to click, for the When and Deadline pickers. Every click chooses, on the day already set or today
/// as much as any other: the system's graphical `DatePicker` only reports a change, and always has a day selected.
struct MonthGrid: View {
    let selected: Day?
    let today: Day
    let calendar: Calendar
    /// Days before this can't be chosen.
    var from: Day?
    let choose: (Day) -> Void
    /// Months from the one first shown.
    @State private var offset = 0

    private var month: Day {
        let d = selected ?? today
        return Day(year: d.year, month: d.month, day: 1).adding(.month, offset, calendar: calendar)
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                Text(month.date(calendar: calendar).formatted(.dateTime.month(.wide).year()))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                step("chevron.left", "Previous Month", -1)
                    .disabled(from.map { month <= $0 } ?? false)
                step("chevron.right", "Next Month", 1)
            }
            .buttonStyle(.borderless)
            .padding(.leading, 8)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 1) {
                ForEach(0..<7, id: \.self) { i in
                    Text(calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + i) % 7])
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                ForEach(Array(Self.cells(of: month, calendar: calendar).enumerated()), id: \.offset) { _, day in
                    if let day { cell(day) } else { Color.clear.frame(height: 24) }
                }
            }
        }
    }

    /// The month's days, after a nil for each weekday before the first.
    static func cells(of month: Day, calendar: Calendar) -> [Day?] {
        let first = Day(year: month.year, month: month.month, day: 1)
        let blanks = (first.weekday(calendar: calendar) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: first.date(calendar: calendar))!.count
        return Array(repeating: nil, count: blanks) + (1...count).map { Day(year: first.year, month: first.month, day: $0) }
    }

    private func cell(_ day: Day) -> some View {
        Button { choose(day) } label: {
            Text("\(day.day)")
                .font(.system(size: 12, weight: day == today ? .bold : .regular))
                .monospacedDigit()
                .foregroundStyle(day == selected ? Color.white : day == today ? Color.accentColor : .primary)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background { if day == selected { Circle().fill(Color.accentColor) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(from.map { day < $0 } ?? false)
        .accessibilityLabel(day.date(calendar: calendar).formatted(date: .complete, time: .omitted))
        .accessibilityAddTraits(day == selected ? .isSelected : [])
    }

    private func step(_ symbol: String, _ label: String, _ by: Int) -> some View {
        Button { offset += by } label: { Image(systemName: symbol).frame(width: 20, height: 20).contentShape(Rectangle()) }
            .help(label)
            .accessibilityLabel(label)
    }
}
