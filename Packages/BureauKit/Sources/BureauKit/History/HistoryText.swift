import BureauCore
import Foundation

/// One change to a record as History shows it: who, when, and what it did in words.
public struct HistoryItem: Identifiable, Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        public enum Status: String, Sendable { case applied, unchanged, superseded }
        /// "Renamed from “A” to “B”", "Moved to Work", "Completed".
        public var text: String
        public var status: Status
        /// Why it did nothing, for a line that wasn't applied.
        public var note: String?

        public init(_ text: String, status: Status = .applied, note: String? = nil) {
            self.text = text
            self.status = status
            self.note = note
        }
    }

    /// The op's id.
    public var id: UUID
    public var actor: Actor
    /// The device, agent or job that made it.
    public var name: String
    /// Made on the device showing it.
    public var isThisDevice: Bool
    public var made: Date
    /// "Today at 10:32 AM".
    public var time: String
    /// "Synced Today at 2:05 PM", for a change made offline that reached the server a while later.
    public var synced: String?
    /// Made here and not yet answered by the server.
    public var notSynced: Bool
    public var lines: [Line]

    /// None of it took effect, because of newer changes.
    public var superseded: Bool { lines.contains { $0.status == .superseded } && !lines.contains { $0.status == .applied } }
}

/// Puts history entries into words. Shared by the Mac and the iPhone.
public struct HistoryText {
    /// The device showing it.
    public var me: Actor
    public var now: Date
    public var calendar: Calendar
    public var locale: Locale
    /// The current title of an area, project or heading, deleted or not. nil when this device doesn't have it.
    public var title: (RecordRef) -> String?

    /// How late a change has to reach the server before History says when it did.
    static let lateAfter: TimeInterval = 5 * 60

    public init(me: Actor, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current,
                title: @escaping (RecordRef) -> String?) {
        self.me = me
        self.now = now
        self.calendar = calendar
        self.locale = locale
        self.title = title
    }

    // MARK: Entries

    /// - Parameter record: whose history it is, since a to-do and a project say some things differently.
    public func item(_ e: HistoryEntry, of record: RecordRef, purged: Bool = false) -> HistoryItem {
        item(id: e.id, actor: e.actor, made: e.made, lines: lines(e, of: record, purged: purged),
             synced: e.received.timeIntervalSince(e.made) > Self.lateAfter ? "Synced \(time(e.received))" : nil)
    }

    /// A change made here that's still waiting to be sent. What it will do isn't known yet, so it says only what it
    /// asks for.
    public func item(unsent op: Op) -> HistoryItem {
        let kind: HistoryEntry.Kind, changes: [HistoryChange]
        switch op.kind {
        case .create(let f): (kind, changes) = (.create, f.sorted { $0.key < $1.key }.map { HistoryChange(field: $0.key, to: $0.value) })
        case .set(let f): (kind, changes) = (.set, f.sorted { $0.key < $1.key }.map { HistoryChange(field: $0.key, to: $0.value) })
        case .delete: (kind, changes) = (.delete, [HistoryChange(field: Schema.deleted, to: true)])
        case .restore: (kind, changes) = (.restore, [HistoryChange(field: Schema.deleted, to: false)])
        case .purge: (kind, changes) = (.purge, [HistoryChange(field: Schema.purged, to: true)])
        case .noteEdit, .review, .undoSession: (kind, changes) = (.set, [])
        }
        let e = HistoryEntry(id: op.id, seq: 0, actor: op.actor, kind: kind, made: op.clock.date, received: op.clock.date, changes: changes)
        var item = item(id: e.id, actor: e.actor, made: e.made, lines: lines(e, of: op.record, purged: false), synced: nil)
        item.notSynced = true
        return item
    }

    private func item(id: UUID, actor: Actor, made: Date, lines: [HistoryItem.Line], synced: String?) -> HistoryItem {
        HistoryItem(id: id, actor: actor, name: Self.name(actor), isThisDevice: actor == me, made: made, time: time(made),
                    synced: synced, notSynced: false, lines: lines)
    }

    /// The device's or agent's name; server jobs are Bureau's own.
    public static func name(_ actor: Actor) -> String {
        switch actor {
        case .user(let device): device
        case .agent(let agent, _): agent
        case .system: "Bureau"
        }
    }

    /// "Today at 10:32 AM", "Dec 14, 2026 at 9:02 AM".
    public func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = locale
        f.dateStyle = .medium
        f.timeStyle = .short
        let n = Day(date, calendar: calendar).days(until: Day(now, calendar: calendar), calendar: calendar)
        guard n == 0 || n == 1 else { return f.string(from: date) }
        f.dateStyle = .none
        return "\(n == 0 ? "Today" : "Yesterday") at \(f.string(from: date))"
    }

    // MARK: Lines

    /// What took effect first, then what lost to a newer change. Fields that already had their value are left out,
    /// unless that's all there was.
    private func lines(_ e: HistoryEntry, of record: RecordRef, purged: Bool) -> [HistoryItem.Line] {
        func describe(_ fields: Set<String>, among outcomes: Set<HistoryChange.Outcome>, lost: Bool = false) -> [String] {
            let changes = e.changes.filter { outcomes.contains($0.outcome) }
            return Words(text: self, entry: e, record: record, purged: purged, lost: lost,
                         changes: Dictionary(changes.map { ($0.field, $0) }) { a, _ in a }, fields: fields).all()
        }
        func fields(_ outcome: HistoryChange.Outcome) -> Set<String> { Set(e.changes.filter { $0.outcome == outcome }.map(\.field)) }

        var out = describe(fields(.applied), among: [.applied, .unchanged]).map { HistoryItem.Line($0) }
        // Fields can have lost to different changes, so each thing that lost says which one was kept.
        let lost = fields(.superseded)
        for group in Self.groups(lost) {
            let newer = e.changes.filter { group.contains($0.field) }.compactMap(\.newer).max { $0.made < $1.made }
            let note = newer.map { "Didn't take effect: a newer change from \(Self.name($0.actor)) (\(time($0.made))) was kept." }
                ?? "Didn't take effect: a newer change was kept."
            out += describe(group, among: [.superseded, .unchanged], lost: true).map { HistoryItem.Line($0, status: .superseded, note: note) }
        }
        if out.isEmpty {
            out = describe(Set(e.changes.map(\.field)), among: [.applied, .unchanged, .superseded])
                .map { HistoryItem.Line($0, status: .unchanged, note: "Nothing changed: it was like that already.") }
        }
        return out.isEmpty ? [HistoryItem.Line("Changed", status: .unchanged)] : out
    }

    /// Fields that are one thing to the person, such as a date and its evening. The order alone only counts when
    /// nothing else is there to say.
    private static func groups(_ fields: Set<String>) -> [Set<String>] {
        let together: [Set<String>] = [["title"], ["state", "completedAt", "completedBy"], ["area", "project", "folder", "heading"], ["when", "evening"]]
        let order: Set<String> = ["sortKey", "todayKey"]
        var out = together.map { $0.intersection(fields) }.filter { !$0.isEmpty }
        out += fields.subtracting(together.reduce(order) { $0.union($1) }).sorted().map { [$0] }
        return out.isEmpty && !fields.isEmpty ? [fields] : out
    }

    func day(_ day: Day, near made: Date) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate(day.year == Day(made, calendar: calendar).year ? "EEEMMMd" : "MMMdyyyy")
        return f.string(from: day.date(calendar: calendar))
    }
}

/// The words for one entry's changes: `fields` are the ones to talk about, `changes` everything known alongside them,
/// so a move that writes three fields reads as one move.
private struct Words {
    let text: HistoryText
    let entry: HistoryEntry
    let record: RecordRef
    var type: RecordType { record.type }
    let purged: Bool
    /// These changes lost, so what they would have replaced isn't known.
    let lost: Bool
    let changes: [String: HistoryChange]
    let fields: Set<String>

    private func has(_ names: String...) -> Bool { names.contains(where: fields.contains) }
    private func to(_ name: String) -> Value { changes[name]?.to ?? .null }
    private func from(_ name: String) -> Value? { changes[name]?.from }

    func all() -> [String] {
        guard !fields.isEmpty else { return entry.kind == .create && !lost && changes.isEmpty ? ["Created"] : [] }
        switch entry.kind {
        case .delete: return ["Moved to the Trash"]
        case .restore: return ["Put back from the Trash"]
        case .purge: return ["Deleted for good"]
        case .create: return purged ? ["Created"] : created()
        case .set: return purged ? redacted() : set()
        }
    }

    /// A purged record's ops still say which fields they changed.
    private func redacted() -> [String] {
        let names = fields.compactMap { ["title": "title", "notes": "notes", "state": "status", "status": "status", "when": "date",
                                         "deadline": "deadline", "reminder": "reminder", "checklist": "checklist", "tags": "tags",
                                         "repeat": "repeat rule", "priority": "priority", "focus": "Focus", "area": "list", "project": "list", "folder": "list", "heading": "list",
                                         "sortKey": "order", "todayKey": "order", Schema.blog: "blog", Schema.post: "blog"][$0] }
        let list = Set(names).sorted()
        return list.isEmpty ? ["Changed"] : ["Changed its " + list.formatted(.list(type: .and).locale(text.locale))]
    }

    private func created() -> [String] {
        let suggested = to("state").string == TodoState.suggested.rawValue
        var first = (suggested ? "Suggested " : "Created ") + quoted(to("title"))
        if let place = place() { first += " in \(place)" }
        return [first] + details(creating: true)
    }

    private func set() -> [String] {
        var out: [String] = []
        if has("title") {
            if let old = from("title")?.string, !old.isEmpty { out.append("Renamed from \(quoted(.string(old))) to \(quoted(to("title")))") }
            else { out.append("Renamed to \(quoted(to("title")))") }
        }
        if has("state") { out.append(state()) }
        if has("status") {
            switch to("status").string {
            case "completed": out.append("Completed")
            case "canceled": out.append("Canceled")
            default: out.append("Reopened")
            }
        }
        if has("completedAt"), !entry.changes.contains(where: { $0.field == "state" }) { out.append("Changed when it was completed") }
        if has("area", "project", "folder", "heading") { out.append(moved()) }
        // The same op may have moved it with the same outcome, in another line.
        let moves = entry.changes.contains { ["area", "project", "folder", "heading"].contains($0.field) && ($0.outcome == .superseded) == lost && $0.outcome != .unchanged }
        out += details(creating: false, movedList: moves)
        if has("archived") { out.append(to("archived").bool == true ? "Archived" : "Unarchived") }
        if has(Schema.post) { out.append(to(Schema.post).bool == true ? "Added to the blog" : "Removed from the blog") }
        if has(Schema.blog) { out.append(to(Schema.blog).string.map { "Posts go to \(Library.blogAddress($0))" } ?? "Posts go to no blog of its own") }
        if has("holds") { out.append("Made an ordinary area") }
        if has(Schema.discarded) { out.append(to(Schema.discarded).bool == true ? "Taken away" : "Brought back") }
        if out.isEmpty, has("sortKey", "todayKey") { out.append("Reordered") }
        let known: Set<String> = ["title", "state", "status", "completedAt", "completedBy", "area", "project", "folder", "heading", "when", "evening",
                                  "deadline", "reminder", "repeat", "checklist", "tags", "notes", "focus", "priority", "needsYou", "assignee", "archived",
                                  "progress", "question", "reply", "result",
                                  Schema.discarded, Schema.post, Schema.blog, "holds", "sortKey", "todayKey"]
        for field in fields.subtracting(known).sorted() { out.append("Changed \(field)") }
        return out
    }

    /// Dates and the rest, which a new record can have from the start.
    private func details(creating: Bool, movedList: Bool = false) -> [String] {
        var out: [String] = []
        if has("when", "evening"), !(creating && to("when").isNull) {
            // Moving in or out of the Inbox writes `when` too; the move says it.
            let partOfMove = (movedList || creating) && ["anytime", nil].contains(to("when").string)
                && !(has("evening") && (to("evening").bool == true || from("evening")?.bool == true))
            if !partOfMove, let line = when() { out.append(line) }
        }
        if has("deadline") {
            switch (from("deadline")?.string.flatMap(Day.init), to("deadline").string.flatMap(Day.init)) {
            case (let old?, let new?): out.append("Deadline changed from \(day(old)) to \(day(new))")
            case (nil, let new?): out.append("Deadline set to \(day(new))")
            default: out.append("Deadline removed")
            }
        }
        if has("reminder") {
            if let at = to("reminder").string.flatMap(ISO.date) { out.append("Reminder set for \(text.time(at))") }
            else { out.append("Reminder removed") }
        }
        if has("repeat") {
            if let rule = RepeatRule(to("repeat")) { out.append("Set to repeat: \(rule.summary)") }
            else { out.append(to("repeat").isNull ? "No longer repeats" : "Changed how it repeats") }
        }
        if has("notes") {
            let old = from("notes")?.string ?? "", new = to("notes").string ?? ""
            out.append(new.isEmpty ? "Removed the notes" : old.isEmpty && !lost && from("notes") != nil ? "Added notes" : "Edited the notes")
        }
        if has("checklist") { out += checklist() }
        if has("tags") { out += tags() }
        if has("focus"), !(creating && to("focus").bool != true) { out.append(to("focus").bool == true ? "Added to Focus" : "Removed from Focus") }
        if has("priority") { out.append(to("priority").string.map { "Set the priority to \($0)" } ?? "Removed the priority") }
        if has("needsYou"), !(creating && to("needsYou").bool != true) {
            out.append(to("needsYou").bool == true ? "Flagged as Needs you" : "No longer Needs you")
        }
        if has("assignee") { out.append(to("assignee").string.map { "Assigned to \($0)" } ?? "No longer assigned") }
        if has("question"), let question = to("question").string { out.append("Asked: \(question)") }
        if has("reply"), let reply = to("reply").string { out.append("Answered: \(reply)") }
        if has("progress"), let progress = to("progress").string { out.append("Said: \(progress)") }
        if has("result"), !to("result").isNull { out.append("Handed over a note") }
        return out
    }

    private func state() -> String {
        switch to("state").string.flatMap(TodoState.init(rawValue:)) {
        case .completed: "Completed"
        case .canceled: "Canceled"
        case .suggested: "Suggested"
        case .dismissed: "Dismissed with Not Now"
        case .open, nil:
            switch from("state")?.string.flatMap(TodoState.init(rawValue:)) {
            case .completed, .canceled: "Reopened"
            case .suggested, .dismissed: "Added to my list"
            default: "Marked as open"
            }
        }
    }

    private func when() -> String? {
        let evening = to("evening").bool == true
        if !has("when") {
            if evening { return "Moved to This Evening" }
            // An op that lost doesn't know whether it was in This Evening. If it wrote the date too, that's what it asked for.
            guard lost || from("evening")?.bool == true else { return nil }
            if !lost || changes["when"] == nil { return "Moved out of This Evening" }
        }
        switch to("when").string {
        case "someday": return "Moved to Someday"
        case "anytime": return "Moved to Anytime"
        case let s?:
            guard let d = Day(s) else { return "Changed its date" }
            if d == Day(entry.made, calendar: text.calendar) { return evening ? "Moved to This Evening" : "Moved to Today" }
            return "Scheduled for \(day(d))"
        case nil: return "Date cleared"
        }
    }

    /// The list it's in after the change, as far as the change says.
    private func place() -> String? {
        func title(_ field: String, _ type: RecordType) -> String? {
            guard let id = to(field).string.flatMap(UUID.init(uuidString:)) else { return nil }
            guard let t = text.title(RecordRef(type, id)) else { return "another \(type.rawValue)" }
            return t.isEmpty ? "an untitled \(type.rawValue)" : t
        }
        if let folder = title(Schema.folder, .folder) { return folder }
        let heading = title("heading", .heading)
        if let project = title("project", .project) { return heading.map { "\(project) › \($0)" } ?? project }
        return heading ?? title("area", .area)
    }

    private func moved() -> String {
        if let place = place() { return "Moved to \(place)" }
        // An older app took one out of its list and not to the Inbox by writing `anytime` with it.
        if [.todo, .note].contains(type), changes["area"] != nil, changes["project"] != nil, changes["when"]?.to.string != "anytime" { return "Moved to the Inbox" }
        // Taken out of a list: say which, if the change replaced it.
        for (field, type) in [("heading", RecordType.heading), (Schema.folder, .folder), ("project", .project), ("area", .area)] {
            if let id = from(field)?.string.flatMap(UUID.init(uuidString:)), let t = text.title(RecordRef(type, id)), !t.isEmpty {
                return "Removed from \(t)"
            }
        }
        return "Removed from its list"
    }

    private func checklist() -> [String] {
        let new = ChecklistItem.list(to("checklist"), of: record.id)
        guard let before = from("checklist") else { return ["Changed the checklist"] }
        let old = ChecklistItem.list(before, of: record.id)
        if old.isEmpty { return ["Added a checklist: " + new.map { quoted(.string($0.title)) }.formatted(.list(type: .and).locale(text.locale))] }
        if new.isEmpty { return ["Removed the checklist"] }
        let was = Dictionary(old.map { ($0.id, $0) }) { a, _ in a }, isNow = Set(new.map(\.id))
        var out: [String] = []
        for item in new {
            guard let o = was[item.id] else { out.append("Added \(quoted(.string(item.title))) to the checklist"); continue }
            if o.title != item.title { out.append("Renamed \(quoted(.string(o.title))) to \(quoted(.string(item.title))) in the checklist") }
            if o.done != item.done { out.append("\(item.done ? "Checked off" : "Unchecked") \(quoted(.string(item.title)))") }
        }
        for item in old where !isNow.contains(item.id) { out.append("Removed \(quoted(.string(item.title))) from the checklist") }
        if out.isEmpty { return ["Reordered the checklist"] }
        return out.count > 4 ? ["Changed \(out.count) things in the checklist"] : out
    }

    private func tags() -> [String] {
        func list(_ v: Value?) -> [String] { if case .array(let a)? = v { a.compactMap(\.string) } else { [] } }
        let new = list(to("tags"))
        func names(_ t: [String]) -> String { (t.count == 1 ? "tag " : "tags ") + t.formatted(.list(type: .and).locale(text.locale)) }
        guard let before = from("tags") else { return [new.isEmpty ? "Removed the tags" : "Set the \(names(new))"] }
        let old = list(before)
        let added = new.filter { !old.contains($0) }, removed = old.filter { !new.contains($0) }
        var out: [String] = []
        if !added.isEmpty { out.append("Added the \(names(added))") }
        if !removed.isEmpty { out.append("Removed the \(names(removed))") }
        return out.isEmpty ? ["Reordered the tags"] : out
    }

    private func day(_ d: Day) -> String { text.day(d, near: entry.made) }

    private func quoted(_ v: Value) -> String {
        let s = v.string ?? ""
        return s.isEmpty ? "no title" : "“\(s)”"
    }
}
