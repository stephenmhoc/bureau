import Foundation

/// What a field may hold.
public enum FieldKind: Sendable, Hashable {
    case string
    /// Markdown text.
    case text
    case bool
    case int
    /// A calendar day, `YYYY-MM-DD`.
    case day
    /// A calendar day, or the word `anytime`. Older apps also write `someday`, which reads as `anytime`. Null means no date: a to-do with no list and no `when` is
    /// in the Inbox, and `anytime` is how a to-do with no list says it has been sorted out of it.
    case when
    /// An ISO 8601 instant.
    case timestamp
    case ref(RecordType)
    /// A reference to any record, `type/id`.
    case anyRef
    case oneOf([String])
    case strings
    case sortKey
    /// Free-form JSON, validated elsewhere if at all.
    case json
    /// Where a note is published: see `Schema.checkPublished`.
    case publications
}

public struct FieldSpec: Sendable {
    public let name: String
    public let kind: FieldKind
    public let required: Bool
    /// Only the server sets these, for example a note's current revision.
    public let serverOnly: Bool

    public init(_ name: String, _ kind: FieldKind, required: Bool = false, serverOnly: Bool = false) {
        self.name = name
        self.kind = kind
        self.required = required
        self.serverOnly = serverOnly
    }
}

public enum TodoState: String, Sendable, CaseIterable { case suggested, open, dismissed, completed, canceled }
public enum NoteKind: String, Sendable, CaseIterable {
    case note, handwritten, journal, nightlyNote = "nightly_note"

    /// Whether a note of this kind is in the journal, for which there are permissions apart.
    public static func isJournal(_ kind: String?) -> Bool { [journal.rawValue, nightlyNote.rawValue].contains(kind) }
}

/// How much a to-do matters next to others, whenever it's to be done. Missing for none.
public enum Priority: String, Sendable, CaseIterable, Comparable {
    case low, medium, high
    private var rank: Int { switch self { case .low: 1; case .medium: 2; case .high: 3 } }
    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
}

public enum Schema {
    /// The pseudo-field that holds deletion. Deleting and restoring are writes to it, so they follow the same clock rules.
    public static let deleted = "_deleted"
    /// A note's body changes only through `noteEdit`.
    public static let body = "body"
    /// The server revision the note's body is at.
    public static let revision = "revision"
    /// Where a note is published, one entry a site. Only my devices write it: see "Publishing" in ARCHITECTURE.md.
    public static let published = "published"
    /// How many of an agent's changes to a note's text I haven't kept or undone yet, and how many conflict copies wait
    /// for me. Missing for none.
    public static let unreviewed = "unreviewed"
    public static let conflicts = "conflicts"
    /// The page behind a handwritten note: see `Scan`.
    public static let scan = "scan"
    /// Set just before deleting a record whose creation was undone, or a repeating to-do's next copy that went
    /// unused. A deleted record keeps a tombstone, so this is what keeps it out of the Trash.
    public static let discarded = "discarded"
    /// The pseudo-clock a purge leaves: once a record has it, its fields are gone and no op writes to it again.
    public static let purged = "_purged"
    /// The types that go to the Trash, and so can be purged from it. An attachment goes with what it belongs to.
    public static let purgeable: Set<RecordType> = [.area, .project, .folder, .heading, .todo, .note, .attachment]

    /// Set when an attachment is made, and never again.
    public static let fixedAttachmentFields: Set<String> = ["owner", "blob", "key", "mime", "size"]

    public static let fields: [RecordType: [FieldSpec]] = [
        .area: [
            FieldSpec("title", .string, required: true),
            FieldSpec("sortKey", .sortKey),
            // `notes` marked a folder of notes, up to 0.6. It's an area like any other now, and the apps clear the mark: older
            // ones show no to-dos in an area that has it.
            FieldSpec("holds", .oneOf(["notes"])),
            /// The site its posts go to unless I choose another, as `PublishSite.id` has it: never a key.
            FieldSpec(blog, .string),
            FieldSpec(discarded, .bool),
        ],
        .project: [
            FieldSpec("title", .string, required: true),
            FieldSpec("area", .ref(.area)),
            FieldSpec("notes", .text),
            FieldSpec("status", .oneOf(["open", "completed", "canceled"])),
            FieldSpec("when", .when),
            FieldSpec("deadline", .day),
            FieldSpec("sortKey", .sortKey),
            FieldSpec(discarded, .bool),
        ],
        .heading: [
            FieldSpec("title", .string, required: true),
            FieldSpec("project", .ref(.project), required: true),
            FieldSpec("archived", .bool),
            FieldSpec("sortKey", .sortKey),
            FieldSpec(discarded, .bool),
        ],
        .todo: [
            FieldSpec("title", .string, required: true),
            FieldSpec("notes", .text),
            FieldSpec("state", .oneOf(TodoState.allCases.map(\.rawValue)), required: true),
            FieldSpec("when", .when),
            FieldSpec("evening", .bool),
            // One of the few that matter today, first in Today.
            FieldSpec("focus", .bool),
            FieldSpec("priority", .oneOf(Priority.allCases.map(\.rawValue))),
            FieldSpec("deadline", .day),
            FieldSpec("reminder", .timestamp),
            FieldSpec("area", .ref(.area)),
            FieldSpec("project", .ref(.project)),
            FieldSpec("heading", .ref(.heading)),
            FieldSpec("sortKey", .sortKey),
            FieldSpec("todayKey", .sortKey),
            FieldSpec("needsYou", .bool),
            FieldSpec("assignee", .string),
            // How an agent it was given to is getting on: a line, what it asked, my latest word to it, and the note it made.
            FieldSpec("progress", .string),
            FieldSpec("question", .string),
            FieldSpec("reply", .string),
            FieldSpec("result", .ref(.note)),
            FieldSpec("repeat", .json),
            FieldSpec("checklist", .json),
            FieldSpec("tags", .strings),
            FieldSpec("completedAt", .timestamp),
            FieldSpec("completedBy", .string),
            FieldSpec("source", .string),
            FieldSpec(discarded, .bool),
        ],
        /// Holds notes, and other folders. Like a note it's in an area, a project or a folder, or in none of them, and what's in
        /// it is wherever it is.
        .folder: [
            FieldSpec("title", .string, required: true),
            FieldSpec("area", .ref(.area)),
            FieldSpec("project", .ref(.project)),
            FieldSpec(folder, .ref(.folder)),
            FieldSpec("sortKey", .sortKey),
            FieldSpec(discarded, .bool),
        ],
        .note: [
            FieldSpec("title", .string),
            FieldSpec(body, .text),
            FieldSpec(revision, .int, serverOnly: true),
            FieldSpec(unreviewed, .int, serverOnly: true),
            FieldSpec(conflicts, .int, serverOnly: true),
            FieldSpec("kind", .oneOf(NoteKind.allCases.map(\.rawValue)), required: true),
            FieldSpec("area", .ref(.area)),
            FieldSpec("project", .ref(.project)),
            FieldSpec(folder, .ref(.folder)),
            FieldSpec("pinned", .bool),
            FieldSpec("readAt", .timestamp),
            FieldSpec("tags", .strings),
            FieldSpec("source", .string),
            FieldSpec("sortKey", .sortKey),
            FieldSpec(published, .publications),
            /// It's for the area's blog, published or not.
            FieldSpec(post, .bool),
            FieldSpec(scan, .json, serverOnly: true),
            FieldSpec(discarded, .bool),
        ],
        .attachment: [
            FieldSpec("owner", .anyRef, required: true),
            FieldSpec("blob", .string, required: true),
            FieldSpec("key", .string, required: true),
            FieldSpec("mime", .string, required: true),
            FieldSpec("size", .int),
            FieldSpec("width", .int),
            FieldSpec("height", .int),
            FieldSpec("pageLines", .json),
        ],
        .link: [
            FieldSpec("from", .anyRef, required: true),
            FieldSpec("to", .anyRef, required: true),
            FieldSpec("kind", .string),
        ],
        .agent: [
            FieldSpec("name", .string, required: true),
            FieldSpec("colour", .string),
            FieldSpec("scope", .json),
            FieldSpec("permissions", .strings),
            FieldSpec("limits", .json),
            FieldSpec("paused", .bool),
            FieldSpec("revoked", .bool),
        ],
        .device: [
            FieldSpec("name", .string, required: true),
            FieldSpec("platform", .oneOf(["mac", "iphone", "cli"])),
            FieldSpec("scope", .json),
            FieldSpec("lastSeen", .timestamp, serverOnly: true),
        ],
        .session: [
            FieldSpec("agent", .string, required: true),
            FieldSpec("label", .string),
            FieldSpec("machine", .string),
            FieldSpec("startedAt", .timestamp),
            FieldSpec("endedAt", .timestamp),
            /// The id its ops carry. The server makes the record when a session's first change arrives.
            FieldSpec("session", .string, serverOnly: true),
            /// When I last undid it, how many changes that undid, and which it left: `<type>/<id> <reason>`.
            FieldSpec("undoneAt", .timestamp, serverOnly: true),
            FieldSpec("undone", .int, serverOnly: true),
            FieldSpec("skipped", .strings, serverOnly: true),
        ],
        .settings: [
            FieldSpec("timeZone", .string),
            FieldSpec("nightlyAt", .string),
            /// What I want every agent to know: given to each when it starts.
            FieldSpec(agentRules, .text),
            /// Where a to-do with no list goes once it has a date, and where handwritten pages go.
            FieldSpec(defaultArea, .ref(.area)),
            FieldSpec(handwrittenArea, .ref(.area)),
        ],
    ]

    public static let agentRules = "agentRules", defaultArea = "defaultArea", handwrittenArea = "handwrittenArea"
    public static let blog = "blog", post = "post"
    /// The folder a note or another folder is in. One that names a folder is there, whatever area or project it names too.
    public static let folder = "folder"
    /// How deep folders may go, one inside another.
    public static let maxFolderDepth = 20

    /// The one settings record's id.
    public static let settings = RecordRef(.settings, UUID(uuidString: "5E771465-0000-4000-8000-000000000001")!)

    public static func spec(_ type: RecordType, _ field: String) -> FieldSpec? {
        fields[type]?.first { $0.name == field }
    }

    /// Fields that place a record in a list. Agents may not write these: they can't reorder my lists.
    public static let placementFields: Set<String> = ["sortKey", "todayKey"]

    /// Checks one value against its field's kind. Returns a reason when it doesn't fit.
    public static func check(_ value: Value, against spec: FieldSpec) -> String? {
        if value == .null { return spec.required ? "\(spec.name) is required" : nil }
        switch (spec.kind, value) {
        case (.string, .string), (.text, .string), (.bool, .bool), (.int, .int), (.json, _):
            return nil
        case (.day, .string(let s)):
            return isDay(s) ? nil : "\(spec.name) must be a day like 2026-12-21"
        case (.when, .string(let s)):
            return s == "someday" || s == "anytime" || isDay(s) ? nil : "\(spec.name) must be a day or anytime"
        case (.timestamp, .string(let s)):
            return isTimestamp(s) ? nil : "\(spec.name) must be an ISO 8601 time"
        case (.ref, .string(let s)):
            return UUID(uuidString: s) != nil ? nil : "\(spec.name) must be a record id"
        case (.anyRef, .string(let s)):
            return parseRef(s) != nil ? nil : "\(spec.name) must look like note/<id>"
        case (.oneOf(let options), .string(let s)):
            return options.contains(s) ? nil : "\(spec.name) must be one of \(options.joined(separator: ", "))"
        case (.strings, .array(let items)):
            return items.allSatisfy { $0.string != nil } ? nil : "\(spec.name) must be a list of strings"
        case (.publications, .array(let items)):
            return checkPublished(items).map { "\(spec.name) \($0)" }
        case (.sortKey, .string(let s)):
            return SortKey.isValid(s) ? nil : "\(spec.name) isn't a valid sort key"
        default:
            return "\(spec.name) has the wrong type"
        }
    }

    /// Checks a note's `published` list: one object for each site, with
    /// - `site`, which site it's on, the same on every device: `ghost:https://blog.example.com`;
    /// - `post`, the post's id there;
    /// - `status`: `published`, `draft`, `scheduled`, or `gone` once it's no longer there;
    /// - `at` and `changed`, when it was first sent and when this entry last changed: the newer entry for a site wins;
    /// - optionally `images`, where the note's images are on the site: attachment ids and web addresses;
    /// - and optionally `url`, `name` and others, which are kept even when this version doesn't know them.
    /// Never a key or password.
    static func checkPublished(_ items: [Value]) -> String? {
        guard items.count <= 50 else { return "has too many sites" }
        var sites: Set<String> = []
        for item in items {
            guard case .object(let entry) = item else { return "must be a list of posts" }
            for key in ["site", "post", "status", "at", "changed"] {
                guard let s = entry[key]?.string, !s.isEmpty else { return "needs a \(key) for each post" }
            }
            for case .string(let s) in entry.values where s.utf8.count > 4000 { return "has too long a value" }
            let site = entry["site"]!.string!
            guard let colon = site.firstIndex(of: ":"), let host = site[site.index(after: colon)...].wholeMatch(of: /https?:\/\/([^\/?#]+)[^?#]*/)?.output.1,
                  !host.contains("@") else { return "has a site that isn't an address" }
            guard sites.insert(site).inserted else { return "names a site twice" }
            guard ["published", "draft", "scheduled", "gone"].contains(entry["status"]!.string!) else { return "has an unknown status" }
            guard isTimestamp(entry["at"]!.string!), isTimestamp(entry["changed"]!.string!) else { return "has a time that isn't ISO 8601" }
            // It's opened when clicked, on every device.
            if let url = entry["url"], url != .null {
                guard let s = url.string, s.hasPrefix("https://") || s.hasPrefix("http://") else { return "has a link that isn't a web address" }
            }
            if let images = entry["images"], images != .null {
                guard case .object(let list) = images, list.count <= 500, list.allSatisfy({ id, url in
                    UUID(uuidString: id) != nil && url.string.map { $0.utf8.count <= 4000 && ($0.hasPrefix("https://") || $0.hasPrefix("http://")) } == true
                }) else { return "has images that aren't web addresses" }
            }
        }
        return nil
    }

    /// What's wrong with a to-do's `repeat`, or nil. It has to be one that BureauKit's `RepeatRule` reads, with numbers that
    /// lead to a real day. Asked of what agents write, and before the server works out a next copy; what my devices write
    /// is taken as it is.
    public static func checkRepeat(_ value: Value) -> String? {
        guard case .object(let o) = value else { return "repeat must be a rule" }
        func isNumber(_ key: String, _ range: ClosedRange<Int64>, or other: Int64? = nil) -> Bool {
            guard let v = o[key], !v.isNull else { return true }
            return v.int.map { range.contains($0) || $0 == other } ?? false
        }
        let known: Set = ["mode", "interval", "unit", "weekdays", "monthDay", "ordinalWeekday", "reminder", "deadlineOffset", "ends", "occurrence"]
        guard o.keys.allSatisfy(known.contains), ["day", "week", "month", "year"].contains(o["unit"]?.string),
              o["mode"] == nil || ["schedule", "afterCompletion"].contains(o["mode"]?.string),
              isNumber("interval", 1...1000), isNumber("monthDay", 1...31, or: -1), isNumber("deadlineOffset", -3650...3650),
              isNumber("occurrence", 1...1_000_000) else { return "repeat isn't a rule Bureau knows" }
        if let days = o["weekdays"], !days.isNull {
            guard case .array(let days) = days, days.count <= 7, days.allSatisfy({ $0.int.map { (1...7).contains($0) } ?? false }) else { return "repeat has weekdays that aren't 1 to 7" }
        }
        if let day = o["ordinalWeekday"], !day.isNull {
            guard case .object(let d) = day, d.count == 2, let n = d["ordinal"]?.int, (1...5).contains(n) || n == -1,
                  let w = d["weekday"]?.int, (1...7).contains(w) else { return "repeat has a weekday that isn't one" }
        }
        if let time = o["reminder"], !time.isNull {
            guard time.string?.wholeMatch(of: /([01]\d|2[0-3]):[0-5]\d/) != nil else { return "repeat has a time that isn't one" }
        }
        if let ends = o["ends"], !ends.isNull {
            guard case .object(let e) = ends, e.count == 1, e["after"]?.int.map({ (1...1_000_000).contains($0) }) ?? e["on"]?.string.map(isDay) ?? false else { return "repeat has an end that isn't one" }
        }
        return nil
    }

    public static func parseRef(_ s: String) -> RecordRef? {
        let parts = s.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let type = RecordType(rawValue: parts[0]), let id = UUID(uuidString: parts[1]) else { return nil }
        return RecordRef(type, id)
    }

    /// Whether this is a day that exists, written `YYYY-MM-DD`.
    public static func isDay(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.utf8.count) == [4, 2, 2], parts.joined().utf8.allSatisfy({ (48...57).contains($0) }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]), y > 1900, (1...12).contains(m) else { return false }
        let leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
        return (1...[31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]).contains(d)
    }

    static func isTimestamp(_ s: String) -> Bool { date(s) != nil }

    /// The time a timestamp field holds.
    public static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let date = f.date(from: s) { return date }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }
}
