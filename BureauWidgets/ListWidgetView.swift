import AppIntents
import BureauKit
import SwiftUI
import WidgetKit

/// A list in a widget of any size. Also shown by the app's debug widget gallery.
struct ListWidgetView: View {
    /// nil before Bureau is connected, or before the first unlock.
    let glance: ListGlance?
    let family: WidgetFamily

    var body: some View {
        if let glance {
            switch family {
            case .accessoryCircular: CountView(glance: glance)
            case .accessoryRectangular: NextView(glance: glance)
            case .accessoryInline: InlineView(glance: glance)
            default: ListView(glance: glance, size: family)
            }
        } else {
            Label("Open Bureau to connect", systemImage: "star").font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

// MARK: Home Screen

private struct ListView: View {
    let glance: ListGlance
    let size: WidgetFamily

    var body: some View {
        VStack(alignment: .leading, spacing: isSmall ? 6 : 8) {
            header
            if glance.items.isEmpty { empty } else { rows }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A small widget is one tap target; larger ones have a link on each row as well.
        .widgetURL(AppLink.show(glance.list))
    }

    private var isSmall: Bool { size == .systemSmall }
    private var isTall: Bool { size == .systemLarge || size == .systemExtraLarge }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: glance.list.titleSymbol)
                .foregroundStyle(glance.list.tint)
                .widgetAccentable()
            Text(glance.name).foregroundStyle(Palette.ink).lineLimit(1).privacySensitive(glance.list.isMine)
            Text("\(glance.count)").foregroundStyle(Palette.muted).fontWeight(.regular)
                .contentTransition(.numericText())
                .accessibilityLabel("\(glance.count) to-dos")
            Spacer(minLength: 0)
            if !isSmall {
                Link(destination: AppLink.add(to: glance.list)) {
                    Image(systemName: "plus").fontWeight(.semibold).foregroundStyle(Palette.textButton)
                        .frame(width: 32, height: 28, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("New To-Do")
                .widgetAccentable()
            }
        }
        .font(isSmall ? .subheadline.bold() : .headline)
        .frame(height: isSmall ? 20 : 24)
    }

    private var empty: some View {
        Text(glance.list == .today ? "Nothing left for today" : "No to-dos")
            .font(.footnote).foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// As many rows as fit, whatever the text size.
    private var rows: some View {
        ViewThatFits(in: .vertical) {
            ForEach(Array((1...max(1, min(glance.items.count, most))).reversed()), id: \.self) { n in
                if size == .systemExtraLarge, glance.items.count > 9 {
                    let half = (n + 1) / 2
                    HStack(alignment: .top, spacing: 24) {
                        column(glance.items[..<half])
                        column(glance.items[half..<n])
                    }
                } else {
                    column(glance.items[..<n])
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var most: Int {
        switch size {
        case .systemSmall, .systemMedium: 6
        case .systemLarge: 14
        default: ListGlance.most
        }
    }

    private func column(_ items: ArraySlice<ListGlance.Item>) -> some View {
        VStack(alignment: .leading, spacing: isTall ? 9 : 7) {
            ForEach(items) { item in
                if isTall, let section = item.section {
                    HStack(spacing: 5) {
                        if item.startsEvening { Image(systemName: "moon.fill").foregroundStyle(Palette.evening).widgetAccentable() }
                        if item.startsFocus { Image(systemName: "target").foregroundStyle(Palette.focus).widgetAccentable() }
                        Text(section).foregroundStyle(Palette.ink).lineLimit(1).privacySensitive(!item.startsEvening && !item.startsFocus)
                    }
                    .font(.footnote.bold())
                    .padding(.top, item.id == items.first?.id ? 0 : 3)
                }
                Row(item: item, isSmall: isSmall)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Row: View {
    let item: ListGlance.Item
    let isSmall: Bool

    var body: some View {
        HStack(alignment: isSmall ? .top : .center, spacing: isSmall ? 7 : 9) {
            Toggle(isOn: item.isDone, intent: SetTodoDone(item.id, done: !item.isDone)) { EmptyView() }
                .toggleStyle(CheckboxToggleStyle(size: isSmall ? 16 : 18))
                .accessibilityLabel("Complete \(item.title)")
            if isSmall { text } else { Link(destination: AppLink.show(item.id)) { text } }
        }
    }

    private var text: some View {
        HStack(spacing: 6) {
            // A small widget is too narrow for most titles, so there fewer show, and more of each.
            Text(item.title).foregroundStyle(item.isDone ? Palette.muted : Palette.ink).lineLimit(isSmall ? 2 : 1)
                .privacySensitive()
            Spacer(minLength: 0)
            if !isSmall, let when = item.day ?? item.time {
                Text(when).foregroundStyle(Palette.muted).lineLimit(1).fixedSize()
            }
            if let deadline = item.deadline, !isSmall || item.isDue {
                HStack(spacing: 3) {
                    Image(systemName: "flag.fill").imageScale(.small)
                    if !isSmall { Text(deadline).lineLimit(1).fixedSize() }
                }
                .foregroundStyle(item.isDue ? Palette.due : Palette.muted)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Deadline \(deadline)")
            }
        }
        .font(isSmall ? .footnote : .subheadline)
        .contentShape(Rectangle())
    }
}

/// The app's checkbox, drawn so it still reads when a tinted Home Screen flattens every colour to one.
private struct CheckboxToggleStyle: ToggleStyle {
    let size: CGFloat
    @Environment(\.widgetRenderingMode) private var mode

    func makeBody(configuration: Configuration) -> some View {
        let box = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        // WidgetKit draws both states ahead and flips between them the moment it's tapped, so no control of its own here.
        ZStack {
            if mode == .fullColor {
                box.fill(configuration.isOn ? Palette.blue : Palette.checkFill)
                box.strokeBorder(Palette.checkBorder, lineWidth: 1.5).opacity(configuration.isOn ? 0 : 1)
            } else {
                box.fill(.primary.opacity(configuration.isOn ? 0.25 : 0))
                box.strokeBorder(.primary.opacity(configuration.isOn ? 1 : 0.6), lineWidth: 1.5)
            }
            Image(systemName: "checkmark").font(.system(size: size * 0.55, weight: .heavy))
                .foregroundStyle(mode == .fullColor ? .white : .primary)
                .opacity(configuration.isOn ? 1 : 0)
        }
        .frame(width: size, height: size)
        // Easier to hit than it looks, without pushing the rows apart.
        .padding(6).contentShape(Rectangle()).padding(-6)
        .widgetAccentable()
    }
}

// MARK: Lock Screen

/// How many are left: a ring's worth of space, so just the list's icon and the number.
private struct CountView: View {
    let glance: ListGlance

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: -1) {
                Image(systemName: glance.list.titleSymbol).font(.system(size: 13, weight: .semibold)).widgetAccentable()
                Text("\(glance.count)").font(.system(size: 24, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.6).lineLimit(1).contentTransition(.numericText())
            }
            .padding(6)
        }
        .widgetURL(AppLink.show(glance.list))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(glance.count) to-dos in \(glance.name)")
        .privacySensitive(glance.list.isMine)
    }
}

/// The next reminder, or the top of the list when nothing is timed.
private struct NextView: View {
    let glance: ListGlance

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let next = glance.next, let time = next.time {
                Text("Next, \(time)").font(.headline).widgetAccentable()
                Text(next.title).lineLimit(2).privacySensitive()
            } else {
                HStack(spacing: 4) {
                    Image(systemName: glance.list.titleSymbol).imageScale(.small)
                    Text(glance.name).lineLimit(1).privacySensitive(glance.list.isMine)
                    Text("\(glance.count)").fontWeight(.regular).opacity(0.7)
                }
                .font(.headline)
                .widgetAccentable()
                if open.isEmpty { Text("Nothing left").opacity(0.7) }
                ForEach(open.prefix(2)) { Text($0.title).lineLimit(1).privacySensitive() }
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(AppLink.show(glance.list))
    }

    private var open: [ListGlance.Item] { glance.items.filter { !$0.isDone } }
}

/// Beside the date: an icon and one line.
private struct InlineView: View {
    let glance: ListGlance

    var body: some View {
        Label {
            if let next = glance.next, let time = next.time { Text("\(time) \(next.title)").privacySensitive() }
            else { Text("\(glance.count) in \(glance.name)").privacySensitive(glance.list.isMine) }
        } icon: { Image(systemName: glance.list.titleSymbol) }
        .widgetURL(AppLink.show(glance.list))
    }
}

private extension ListID {
    /// A list I named, whose name is content.
    var isMine: Bool {
        switch self {
        case .project, .area: true
        default: false
        }
    }
}
