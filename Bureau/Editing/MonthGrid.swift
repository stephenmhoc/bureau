import BureauKit
import SwiftUI

/// A month of days to tap, for the When and Deadline pickers. Every tap chooses, on the day already set or today as
/// much as any other, which the system's calendar doesn't do.
struct MonthGrid: View {
    /// Any day in the month shown.
    @Binding var month: Day
    let selected: Day?
    /// Where the arrow keys are.
    var cursor: Day?
    let today: Day
    let calendar: Calendar
    /// Days before this can't be chosen.
    var from: Day?
    let choose: (Day) -> Void
    /// Which way the last change of month went, for its slide.
    @State private var forward = true

    private static let row: CGFloat = 42

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                Text(month.date(calendar: calendar).formatted(.dateTime.month(.wide).year()))
                    .font(.headline).foregroundStyle(Palette.ink)
                    .contentTransition(.numericText())
                Spacer()
                step("chevron.left", "Previous Month", -1).disabled(!canGoBack)
                step("chevron.right", "Next Month", 1)
            }
            .padding(.leading, 12)
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    Text(calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + i) % 7])
                        .font(.caption.weight(.medium)).foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
            let cells = Self.cells(of: month, calendar: calendar)
            ZStack(alignment: .top) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                    ForEach(cells.indices, id: \.self) { i in
                        if let day = cells[i] { cell(day) } else { Color.clear.frame(height: Self.row) }
                    }
                }
                .id(month.year * 12 + month.month)
                .transition(slide)
            }
            // Always six weeks tall, so nothing below moves from month to month.
            .frame(height: Self.row * 6, alignment: .top)
            .clipped()
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { g in
            guard abs(g.translation.width) > abs(g.translation.height) * 1.5 else { return }
            if g.translation.width < 0 { go(1) } else if canGoBack { go(-1) }
        })
        .onChange(of: cursor) { _, day in
            guard let day, (day.year, day.month) != (month.year, month.month) else { return }
            forward = day > month
            withAnimation(EditMotion.rows) { month = day }
        }
        .sensoryFeedback(.selection, trigger: month.month)
    }

    private var slide: AnyTransition {
        if UIAccessibility.isReduceMotionEnabled { return .opacity }
        return .asymmetric(insertion: .move(edge: forward ? .trailing : .leading), removal: .move(edge: forward ? .leading : .trailing))
            .combined(with: .opacity)
    }

    private var canGoBack: Bool { from.map { (month.year, month.month) > ($0.year, $0.month) } ?? true }

    private func go(_ by: Int) {
        forward = by > 0
        withAnimation(EditMotion.rows) { month = Day(year: month.year, month: month.month, day: 1).adding(.month, by, calendar: calendar) }
    }

    /// The month's days, after a nil for each weekday before the first.
    static func cells(of month: Day, calendar: Calendar) -> [Day?] {
        let first = Day(year: month.year, month: month.month, day: 1)
        let blanks = (first.weekday(calendar: calendar) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: first.date(calendar: calendar))!.count
        return Array(repeating: nil, count: blanks) + (1...count).map { Day(year: first.year, month: first.month, day: $0) }
    }

    private func cell(_ day: Day) -> some View {
        let isPast = from.map { day < $0 } ?? false
        return Button { choose(day) } label: {
            Text("\(day.day)")
                .font(.body.weight(day == today || day == selected ? .bold : .regular)).monospacedDigit()
                .foregroundStyle(day == selected ? Color.white : isPast ? Palette.muted.opacity(0.45) : day == today ? Palette.textButton : Palette.ink)
                .frame(width: 38, height: 38)
                .background {
                    if day == selected { Circle().fill(Palette.blue) } else if day == cursor { Circle().fill(Palette.highlight) }
                }
                .overlay { if day == cursor { Circle().strokeBorder(Palette.blue, lineWidth: 2) } }
                .frame(maxWidth: .infinity, minHeight: Self.row)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isPast)
        .accessibilityLabel(day.date(calendar: calendar).formatted(date: .complete, time: .omitted))
        .accessibilityAddTraits(day == selected ? .isSelected : [])
    }

    private func step(_ symbol: String, _ label: String, _ by: Int) -> some View {
        Button { go(by) } label: { Image(systemName: symbol).fontWeight(.semibold).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.borderless)
            .accessibilityLabel(label)
    }
}
