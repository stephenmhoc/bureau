import Foundation

/// Which reminders a device should have scheduled as local notifications: every open to-do whose reminder is still to
/// come, soonest first, at most `limit` (the system keeps 64 pending requests per app). Each app turns the items into
/// its own notification requests; this decides what they are, so it's tested without the notification center.
public struct ReminderPlan: Equatable, Sendable {
    /// The most pending notification requests the system keeps for one app.
    public static let systemLimit = 64

    public struct Item: Hashable, Sendable, Identifiable {
        public var id: UUID
        public var date: Date
        /// The to-do's title, or "New To-Do" for one without.
        public var title: String
        /// The project, or else the area, the to-do is in; nil for neither.
        public var list: String?
    }

    /// Soonest first; ties by id, so the plan is the same on every read.
    public var items: [Item]
    /// The first reminder left out because of `limit`, if any. Scheduling again by then brings it in.
    public var nextOmitted: Date?

    public init(_ snapshot: LibrarySnapshot, now: Date, limit: Int = ReminderPlan.systemLimit) {
        var all: [Item] = []
        for t in snapshot.todos {
            guard t.isOpen, let date = t.reminder, date > now else { continue }
            // A to-do in a completed or canceled project is finished with it.
            if let p = snapshot.project(snapshot.projectID(of: t)), !p.isOpen { continue }
            let title = t.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let list = snapshot.project(snapshot.projectID(of: t))?.title ?? snapshot.area(snapshot.areaID(of: t))?.title
            all.append(Item(id: t.id, date: date, title: title.isEmpty ? "New To-Do" : title,
                            list: list.flatMap { $0.isEmpty ? nil : $0 }))
        }
        all.sort { $0.date != $1.date ? $0.date < $1.date : $0.id.uuidString < $1.id.uuidString }
        items = Array(all.prefix(max(0, limit)))
        nextOmitted = all.count > items.count ? all[items.count].date : nil
    }

    public var isEmpty: Bool { items.isEmpty }

    /// Snoozing from a delivered reminder: 15 minutes or tomorrow on the Mac, as Things offers, an hour or tonight on iOS.
    public enum Snooze: Sendable {
        case fifteenMinutes
        case hour
        /// 7pm today, or in an hour once that's close or past. The to-do moves to This Evening.
        case tonight
        /// The same time tomorrow.
        case tomorrow
    }

    /// When a snoozed reminder fires again. Tomorrow keeps the reminder's time of day, counted from today, so a
    /// reminder that fired late (after the Mac slept) still comes back tomorrow rather than today.
    public static func snoozed(_ snooze: Snooze, reminder: Date?, now: Date, calendar: Calendar) -> Date {
        switch snooze {
        case .fifteenMinutes:
            return now.addingTimeInterval(15 * 60)
        case .hour:
            return now.addingTimeInterval(60 * 60)
        case .tonight:
            let hour = now.addingTimeInterval(60 * 60)
            guard let evening = calendar.date(bySettingHour: 19, minute: 0, second: 0, of: now) else { return hour }
            return max(evening, hour)
        case .tomorrow:
            let time = calendar.dateComponents([.hour, .minute], from: reminder ?? now)
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
            return calendar.date(bySettingHour: time.hour ?? 9, minute: time.minute ?? 0, second: 0, of: tomorrow)
                ?? tomorrow
        }
    }
}

public extension Library {
    /// The reminders this device should schedule now.
    func reminderPlan(limit: Int = ReminderPlan.systemLimit) -> ReminderPlan {
        ReminderPlan(snapshot, now: now(), limit: limit)
    }

    /// Sets a to-do's reminder to `date`, as snoozing does. A to-do dated before that day moves to it, so it shows
    /// where the reminder will be: snoozing until tomorrow takes it out of Today, as in Things.
    func remind(_ id: UUID, at date: Date, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id), t.isOpen else { return }
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Change Reminder") }
        let day = Day(date, calendar: calendar)
        if let when = t.when, when < day { setWhen([id], .day(day), undo: undo) }
        set(t.ref, ["reminder": .string(ISO.string(date))], undo: undo)
    }

    /// Snoozes a to-do's reminder from its notification.
    func snoozeReminder(_ id: UUID, _ snooze: ReminderPlan.Snooze, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id), t.isOpen else { return }
        if case .tonight = snooze, !t.evening || t.when != today { setWhen([id], .day(today, evening: true), undo: undo) }
        remind(id, at: ReminderPlan.snoozed(snooze, reminder: t.reminder, now: now(), calendar: calendar), undo: undo)
    }
}
