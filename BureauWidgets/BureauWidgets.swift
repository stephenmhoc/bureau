import AppIntents
import BureauKit
import SwiftUI
import WidgetKit

@main
struct BureauWidgets: WidgetBundle {
    var body: some Widget {
        ListWidget()
        NewTodoControl()
        NewNoteControl()
    }
}

/// Any list, in every size. The Lock Screen's are the count, the next to-do and one line by the date.
struct ListWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "List", intent: ListWidgetIntent.self, provider: ListProvider()) { entry in
            SizedListView(glance: entry.glance)
                .containerBackground(Palette.pane, for: .widget)
        }
        .configurationDisplayName("List")
        .description("Your to-dos for today, or any other list. Check them off right there.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge,
                            .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct SizedListView: View {
    let glance: ListGlance?
    @Environment(\.widgetFamily) private var family

    var body: some View { ListWidgetView(glance: glance, family: family) }
}

struct ListEntry: TimelineEntry {
    let date: Date
    let glance: ListGlance?
}

struct ListProvider: AppIntentTimelineProvider {
    /// A to-do just checked stays a moment before it leaves, as in the app. "Just" allows for iOS launching the app
    /// to check it.
    private static let just: TimeInterval = 8, lingers: TimeInterval = 2

    func placeholder(in context: Context) -> ListEntry { ListEntry(date: .now, glance: .sample) }

    func snapshot(for intent: ListWidgetIntent, in context: Context) async -> ListEntry {
        // The widget gallery shows sample to-dos rather than mine, until it's added.
        if context.isPreview { return ListEntry(date: .now, glance: .sample) }
        return await entries(intent).first ?? ListEntry(date: .now, glance: nil)
    }

    func timeline(for intent: ListWidgetIntent, in context: Context) async -> Timeline<ListEntry> {
        let entries = await entries(intent)
        guard entries.count > 1 else {
            // Not connected, or locked since a restart. The app reloads the widgets when that changes.
            return Timeline(entries: entries, policy: .after(.now.addingTimeInterval(1800)))
        }
        return Timeline(entries: entries, policy: .atEnd)
    }

    private func entries(_ intent: ListWidgetIntent) async -> [ListEntry] {
        let now = Date.now, just = now.addingTimeInterval(-Self.just)
        let list = intent.list?.list ?? .today
        return await MainActor.run {
            (try? Replica.read(doneSince: just) { s in
                // A project or area deleted since goes back to Today.
                let shown = list.isCurrent(in: s) ? list : .today
                let name = shown.title(in: s)
                var entries = [ListEntry(date: now, glance: ListGlance(shown, name: name, in: s, at: now, keeping: just))]
                if s.todos.contains(where: \.isDone) {
                    let gone = now.addingTimeInterval(Self.lingers)
                    entries.append(ListEntry(date: gone, glance: ListGlance(shown, name: name, in: s, at: gone)))
                }
                for date in ListGlance.changes(in: s, after: entries.last!.date) {
                    entries.append(ListEntry(date: date, glance: ListGlance(shown, name: name, in: s, at: date)))
                }
                return entries
            }) ?? [ListEntry(date: now, glance: nil)]
        }
    }
}

private extension ListID {
    func isCurrent(in s: LibrarySnapshot) -> Bool {
        switch self {
        case .project(let id): s.project(id)?.isOpen ?? false
        case .area(let id): s.area(id) != nil
        default: true
        }
    }
}

/// A new to-do from Control Center, the Lock Screen or the Action button.
struct NewTodoControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "NewTodo") {
            ControlWidgetButton(action: NewTodoIntent()) { Label("New To-Do", systemImage: "plus.square") }
        }
        .displayName("New To-Do")
        .description("Opens Bureau ready to type a to-do.")
    }
}

/// A new note, from the same places.
struct NewNoteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "NewNote") {
            ControlWidgetButton(action: NewNoteIntent()) { Label("New Note", systemImage: "note.text.badge.plus") }
        }
        .displayName("New Note")
        .description("Opens Bureau ready to write a note.")
    }
}
