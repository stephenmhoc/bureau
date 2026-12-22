import Foundation

/// Days as I live them, written `2026-12-22`.
public enum LocalDay {
    public static func of(_ date: Date, in zone: TimeZone) -> String {
        let c = calendar(zone).dateComponents([.year, .month, .day], from: date)
        func pad(_ n: Int?, _ width: Int) -> String { let s = String(n ?? 0); return String(repeating: "0", count: max(0, width - s.count)) + s }
        return "\(pad(c.year, 4))-\(pad(c.month, 2))-\(pad(c.day, 2))"
    }

    static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }
}

/// What the apps, the server and `bureau mcp` agree on about Nightly, the agent that writes the journal while I sleep.
public enum Nightly {
    /// The name its key must have, which is how the server knows whose entry to look for.
    public static let agent = "nightly"
    /// By when its entry should be there, in my time zone.
    public static let dueHour = 7

    /// The night a moment belongs to, named by the day it ends on. A note I leave from 7am on is for the coming night.
    public static func night(at date: Date, in zone: TimeZone) -> String {
        let c = LocalDay.calendar(zone)
        let late = c.component(.hour, from: date) >= dueHour
        return LocalDay.of(late ? c.date(byAdding: .day, value: 1, to: date) ?? date : date, in: zone)
    }

    /// When that night's entry is due.
    public static func due(_ night: String, in zone: TimeZone) -> Date? {
        let parts = night.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return LocalDay.calendar(zone).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: dueHour))
    }

    /// The id of the note I leave for a night. Every device makes the same one, so there's one a night.
    public static func noteID(_ night: String) -> UUID { id("note", night, at: due(night, in: .gmt)) }

    /// The id of the server's entry saying that no entry came.
    public static func missedID(_ night: String, due: Date) -> UUID { id("missed", night, at: due) }

    /// Dated like any other new record's id, with the rest worked out from what it's for.
    private static func id(_ what: String, _ night: String, at date: Date?) -> UUID {
        let hash = UUID.derived(from: Schema.settings.id, "nightly/\(what)/\(night)").uuid
        let ms = UInt64(max(0, (date ?? .distantPast).timeIntervalSince1970 * 1000))
        func time(_ shift: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: ms >> shift) }
        return UUID(uuid: (time(40), time(32), time(24), time(16), time(8), time(0), (hash.6 & 0x0F) | 0x70, hash.7,
                           hash.8, hash.9, hash.10, hash.11, hash.12, hash.13, hash.14, hash.15))
    }
}
