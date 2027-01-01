import BureauCore
import BureauKit
import Foundation

/// `bureau add`'s arguments.
public struct AddRequest: Sendable, Equatable {
    public var text: String
    public var notes: String?
    public var list: String?
    public var when: String?
    public var deadline: String?
    public var tags: [String]
    public var repeats: String?
    public var priority: String?

    public init(text: String, notes: String? = nil, list: String? = nil, when: String? = nil, deadline: String? = nil, tags: [String] = [], repeats: String? = nil, priority: String? = nil) {
        self.text = text
        self.notes = notes
        self.list = list
        self.when = when
        self.deadline = deadline
        self.tags = tags
        self.repeats = repeats
        self.priority = priority
    }
}

/// The to-do `add` will make: what `Library.addTodo` takes.
public struct AddPlan: Equatable, Sendable {
    public var title: String
    public var placement: TodoPlacement
    public var fields: Fields
    /// How it repeats as it was asked for, which `fields` has as a rule.
    public var repeats: String?
}

public enum AddPlanner {
    /// Reads the text as Quick Entry does on the Mac (`#Project`, `@tag`, `!deadline`, a trailing date), then lets the
    /// flags override: `--list` the project or area (or `inbox`), `--when` the date (`anytime` or `none` clears it),
    /// `--deadline` the deadline (`none` clears it). `--tag`s are added to the parsed ones.
    /// - Throws: `CLIError` for a flag that can't be read, or a `--list` that matches nothing or several lists.
    public static func plan(_ r: AddRequest, snapshot s: LibrarySnapshot, tags: [String], today: Day, calendar: Calendar) throws -> AddPlan {
        let containers = s.projects.filter(\.isOpen).map(\.title) + s.areas.map(\.title)
        let parsed = QuickEntryParser.parse(r.text, containers: containers, tags: tags, today: today, calendar: calendar)
        let title = parsed.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CLIError.usage("The to-do needs a title.") }

        var placement: TodoPlacement = .inbox
        if let c = parsed.container {
            if let p = s.projects.first(where: { $0.isOpen && $0.title == c }) {
                placement = .project(p.id)
            } else if let a = s.areas.first(where: { $0.title == c }) {
                placement = .area(a.id)
            }
        }
        if let list = r.list {
            if list.lowercased() == "inbox" {
                placement = .inbox
            } else {
                switch Resolve.list(list, in: s, builtins: false) {
                case .success(.project(let p)): placement = .project(p.id)
                case .success(.area(let a)): placement = .area(a.id)
                case .success(.builtin), .success(.folder): placement = .inbox
                case .failure(.none): throw CLIError(.notFound, "No project or area matches --list.")
                case .failure(.ambiguous(let c)): throw AmbiguousList(candidates: c)
                }
            }
        }

        var when = parsed.when
        if let w = r.when {
            if ["anytime", "someday", "none"].contains(w.lowercased().trimmingCharacters(in: .whitespaces)) {
                when = nil
            } else if let p = WhenParser.parse(w, today: today, calendar: calendar) {
                when = p
            } else {
                throw CLIError.usage("Couldn't read --when as a date, such as today, tonight, tomorrow 9am, fri, 2027-01-05 or anytime.")
            }
        }
        var deadline = parsed.deadline
        if let d = r.deadline {
            if d.lowercased().trimmingCharacters(in: .whitespaces) == "none" {
                deadline = nil
            } else if let p = WhenParser.parse(d, today: today, calendar: calendar), case .day(let day) = p.when {
                deadline = day
            } else {
                throw CLIError.usage("Couldn't read --deadline as a day, such as fri, dec 24 or 2027-01-05.")
            }
        }
        var allTags = parsed.tags
        for t in r.tags.map({ $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }) where !t.isEmpty {
            let existing = tags.first { $0.lowercased() == t.lowercased() } ?? t
            if !allTags.contains(where: { $0.lowercased() == t.lowercased() }) { allTags.append(existing) }
        }

        var fields: Fields = [:]
        if let n = r.notes, !n.isEmpty { fields["notes"] = .string(n) }
        if !allTags.isEmpty { fields["tags"] = .array(allTags.map { .string($0) }) }
        if let deadline { fields["deadline"] = .string(deadline.description) }
        // Sorted, though it has no list or date: to the default area, as in the apps.
        if r.list == nil, placement == .inbox, ["anytime", "someday"].contains(r.when?.lowercased().trimmingCharacters(in: .whitespaces)) { placement = .anytime }
        if let w = when {
            switch w.when {
            case .day(let d):
                fields["when"] = .string(d.description)
                if w.evening { fields["evening"] = true }
                if let r = w.reminder,
                   let at = calendar.date(bySettingHour: r.hour, minute: r.minute, second: 0, of: d.date(calendar: calendar)) {
                    fields["reminder"] = .string(ISO8601DateFormatter().string(from: at))
                }
            }
        }
        if let p = r.priority?.trimmingCharacters(in: .whitespaces).lowercased(), p != "none" {
            guard let priority = Priority(rawValue: p) else { throw CLIError.usage("--priority is high, medium, low or none.") }
            fields["priority"] = .string(priority.rawValue)
        }
        let repeats = r.repeats?.trimmingCharacters(in: .whitespaces)
        if let repeats {
            guard let rule = RepeatRule.parse(repeats), Schema.checkRepeat(rule.value) == nil else {
                throw CLIError.usage("Couldn't read --repeat, such as every weekday, every 2 weeks on mon, monthly on the last day, 3 days after completion or weekly 5 times.")
            }
            // Its first time is its day, or today, as in the apps.
            let first = fields["when"]?.string.flatMap(Day.init) ?? today
            if placement == .anytime { throw CLIError.usage("A to-do that repeats needs a day for its first time, or none to start today.") }
            (fields["repeat"], fields["when"]) = (rule.value, .string(first.description))
            if let time = rule.reminder, let at = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: first.date(calendar: calendar)) {
                fields["reminder"] = .string(ISO8601DateFormatter().string(from: at))
            }
        }
        return AddPlan(title: title, placement: placement, fields: fields, repeats: repeats)
    }
}

/// A `--list` or list name that matches several projects or areas. The command prints the candidates to stdout.
public struct AmbiguousList: Error, Equatable {
    public var candidates: [Candidate]
}
