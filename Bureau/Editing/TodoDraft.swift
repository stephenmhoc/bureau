import BureauCore
import BureauKit
import Foundation
import Observation

/// A new to-do being typed, before it exists. It becomes a record only once it has something in it.
@Observable
final class TodoDraft: CardEditing {
    let placement: TodoPlacement
    let section: ListSection.Kind
    /// Shown just below this to-do, or at the section's start or end.
    let spot: Spot
    /// The date its place in the list gives it.
    let startingWhen: ParsedWhen?

    var title = "" { didSet { if title != oldValue { backUpSoon() } } }
    var notes = "" { didSet { if notes != oldValue { backUpSoon() } } }
    var checklist: [ChecklistItem] = [] { didSet { if checklist != oldValue { backUpSoon() } } }
    var focus: CardField? = .title
    @ObservationIgnored private let backupID = UUID().uuidString
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// How long after typing stops a copy is kept.
    @ObservationIgnored var saveDelay: Duration = .seconds(1)
    @ObservationIgnored var focusAfterPicker: CardField?

    // Chosen in the pickers. What's typed in the title wins over these, as it came later: choosing takes the typed
    // words out.
    var when: ParsedWhen?
    var deadline: Day?
    var tags: [String] = []
    var rule: RepeatRule?
    var destination: TodoPlacement?
    /// Recognised words I turned back into plain text.
    private(set) var plain: Set<String> = []

    enum Spot: Equatable {
        case start, end
        case after(UUID)
    }

    init(placement: TodoPlacement, section: ListSection.Kind, spot: Spot = .end, when: ParsedWhen? = nil) {
        (self.placement, self.section, self.spot, startingWhen, self.when) = (placement, section, spot, when, when)
    }

    func settled() {}

    /// What a link filled in, to tell it from one I've changed since.
    private var filled: (title: String, notes: String)?

    func fill(title: String, notes: String) { (filled, self.title, self.notes) = ((title, notes), title, notes) }

    /// Filled in from outside and not touched since, so nothing yet says I want it.
    var isAsFilled: Bool {
        guard let filled else { return false }
        return title == filled.title && notes == filled.notes && items.isEmpty && when == startingWhen && deadline == nil
            && tags.isEmpty && rule == nil && destination == nil
    }

    var items: [ChecklistItem] { checklist.filter { !$0.isBlank } }

    var isEmpty: Bool {
        (title + notes).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && items.isEmpty
    }

    private func backUpSoon() {
        pending?.cancel()
        let delay = saveDelay
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.backUp()
        }
    }

    func backUp() {
        pending?.cancel()
        DraftBackup.entries[backupID] = isEmpty || isAsFilled ? nil : .init(title: title, notes: notes, checklist: items)
    }

    /// It's in the library now, or was left empty.
    func forgetBackup() {
        pending?.cancel()
        DraftBackup.entries[backupID] = nil
    }

    // MARK: Reading the title

    /// What the title says once the dates, lists and tags typed in it are understood, together with what was picked.
    struct Reading: Equatable {
        /// Words recognised in the title.
        struct Phrase: Equatable {
            var kind: QuickEntry.Kind
            /// In Characters, into the title as typed.
            var range: Range<Int>
            var text: String

            fileprivate var key: String { "\(kind) \(text.lowercased())" }
        }

        var title: String
        var phrases: [Phrase] = []
        var when: ParsedWhen?
        var deadline: Day?
        var tags: [String] = []
        var destination: TodoPlacement?
    }

    func reading(in library: Library) -> Reading {
        let s = library.snapshot
        let projects = s.projects.filter(\.isOpen)
        let entry = parse(containers: projects.map(\.title) + s.areas.map(\.title), library)
        let chars = Array(title)
        var phrases = entry.tokens.map { Reading.Phrase(kind: $0.kind, range: $0.range, text: String(chars[$0.range])) }
        // A date can be in two places ("tomorrow #Work 6pm"), so it's all recognised or none of it.
        let refused = Set(phrases.filter { plain.contains($0.key) && $0.kind != .tag }.map(\.kind))
        phrases.removeAll { refused.contains($0.kind) || plain.contains($0.key) }

        var r = Reading(title: Self.text(chars, without: phrases))
        // Nothing but a date or a list isn't a to-do yet; as text, it isn't lost.
        if r.title.isEmpty { phrases = []; r.title = Self.text(chars, without: []) }
        r.phrases = phrases
        func has(_ k: QuickEntry.Kind) -> Bool { phrases.contains { $0.kind == k } }

        r.when = has(.when) ? dated(entry.when, by: phrases, library) : when
        r.deadline = has(.deadline) ? entry.deadline : deadline
        r.destination = destination
        if has(.container), let name = entry.container {
            if let p = projects.first(where: { $0.title == name }) { r.destination = .project(p.id) }
            else if let a = s.areas.first(where: { $0.title == name }) { r.destination = .area(a.id) }
        }
        let typed = phrases.filter { $0.kind == .tag }.map { p in
            entry.tags.first { $0.caseInsensitiveCompare(p.text.dropFirst()) == .orderedSame } ?? String(p.text.dropFirst())
        }
        r.tags = tags + typed.filter { t in !tags.contains { $0.caseInsensitiveCompare(t) == .orderedSame } }
        return r
    }

    /// Quick Entry leaves a last lone "sat", "sun" or "wed" in the title, as they're words too. Here the highlight shows
    /// what was understood and one tap takes it back, so they count, as in the design.
    private func parse(containers: [String], _ library: Library) -> QuickEntry {
        func parse(_ text: String) -> QuickEntry {
            QuickEntryParser.parse(text, containers: containers, tags: library.allTags, today: library.today, calendar: library.calendar)
        }
        let entry = parse(title)
        guard entry.when == nil else { return entry }
        let typed = title.reversed().drop { $0.isWhitespace }.prefix { !$0.isWhitespace }.reversed()
        let short = String(typed)
        guard let day = ["sat": "saturday", "sun": "sunday", "wed": "wednesday"][short.lowercased()] else { return entry }
        let start = title.count - (title.reversed().prefix { $0.isWhitespace }.count + short.count)
        var full = parse(String(title.prefix(start)) + day)
        guard full.when != nil, let last = full.tokens.last, last.kind == .when, last.range.upperBound == start + day.count else { return entry }
        full.tokens[full.tokens.count - 1].range = last.range.lowerBound..<(start + short.count)
        return full
    }

    /// A time by itself is today's, unless the to-do already has another day or is for this evening.
    private func dated(_ typed: ParsedWhen?, by phrases: [Reading.Phrase], _ library: Library) -> ParsedWhen? {
        guard let typed, typed.reminder != nil, let when, when.when.day != nil else { return typed }
        let text = phrases.filter { $0.kind == .when }.map(\.text).joined(separator: " ")
        let onlyTime = WhenParser.parse(text + " tomorrow", today: library.today, calendar: library.calendar) != nil
        return onlyTime ? ParsedWhen(when: when.when, evening: when.evening, reminder: typed.reminder) : typed
    }

    private static func text(_ chars: [Character], without phrases: [Reading.Phrase]) -> String {
        guard !phrases.isEmpty else { return String(chars).trimmingCharacters(in: .whitespacesAndNewlines) }
        var kept = chars.map(String.init)
        for p in phrases { for i in p.range { kept[i] = i == p.range.lowerBound ? " " : "" } }
        var s = kept.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let last = s.last, ",;:-–—".contains(last) || last.isWhitespace { s.removeLast() }
        return s
    }

    /// Turns recognised words back into plain text.
    func keepAsText(_ phrase: Reading.Phrase) { plain.insert(phrase.key) }

    /// A picker's choice replaces whatever the title said about the same thing, words and all.
    func takeWords(_ kind: QuickEntry.Kind, in library: Library) {
        let phrases = reading(in: library).phrases.filter { $0.kind == kind }
        guard !phrases.isEmpty else { return }
        title = Self.text(Array(title), without: phrases)
    }
}
