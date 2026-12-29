import BureauCore
import Foundation
import GRDB
import Observation

/// The order of a list of notes, as Apple Notes offers it. Pinned ones always come first.
public struct NoteOrder: Codable, Hashable, Sendable {
    public enum Key: String, Codable, CaseIterable, Sendable { case edited, created, title, notebook }
    public var by: Key
    /// Under Today, Yesterday and so on. By title there are no dates to group by, and notebooks are groups of their own.
    public var groups: Bool
    public init(by: Key = .edited, groups: Bool = true) { (self.by, self.groups) = (by, groups) }

    public var isGrouped: Bool { by == .notebook || groups && by != .title }

    /// Handwritten pages go by when they were written: they're brought in many at a time, which is their last edit.
    public static func usual(for list: ListID) -> NoteOrder { NoteOrder(by: list == .handwritten ? .created : .edited) }
}

/// A place in a text that can still be found when the text has changed elsewhere: where its line was, and a sum of the line,
/// which says nothing of what's in it.
public struct TextSpot: Codable, Hashable, Sendable {
    var line: Int
    var within: Int
    var length: Int
    var sum: UInt64
    /// Of the line above, to tell one of many like it, such as a blank one.
    var above: UInt64

    public init(at location: Int, in text: String) {
        let s = text as NSString, at = min(max(0, location), s.length), r = s.lineRange(for: NSRange(location: at, length: 0))
        (line, within, length, sum, above) = (r.location, at - r.location, r.length, Self.sum(s, r), Self.above(s, r))
    }

    /// Where it is now: the same line, the nearest like it, or else about as far into the text.
    public func location(in text: String) -> Int {
        let s = text as NSString
        func place(_ r: NSRange) -> Int { min(r.location + within, NSMaxRange(r), s.length) }
        func fits(_ r: NSRange) -> Int { r.length != length || Self.sum(s, r) != sum ? 0 : Self.above(s, r) == above ? 2 : 1 }
        if line <= s.length {
            let r = s.lineRange(for: NSRange(location: line, length: 0))
            if r.location == line, fits(r) == 2 { return place(r) }
        }
        // After the last line's end, where writing goes on.
        if length == 0 { return s.length }
        var at = 0, best: (fit: Int, range: NSRange)?
        while at < s.length {
            let r = s.lineRange(for: NSRange(location: at, length: 0)), fit = fits(r)
            if fit > 0, best.map({ (fit, -abs(r.location - line)) > ($0.fit, -abs($0.range.location - line)) }) ?? true { best = (fit, r) }
            at = NSMaxRange(r)
        }
        if let best { return place(best.range) }
        guard line < s.length else { return s.length }
        let about = place(s.lineRange(for: NSRange(location: line, length: 0)))
        // Not inside an emoji.
        return about < s.length ? s.rangeOfComposedCharacterSequence(at: about).location : about
    }

    private static func above(_ s: NSString, _ r: NSRange) -> UInt64 { r.location > 0 ? sum(s, s.lineRange(for: NSRange(location: r.location - 1, length: 0))) : 0 }

    /// FNV-1a, since Swift's own hash differs at every launch.
    private static func sum(_ s: NSString, _ r: NSRange) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for i in r.location..<NSMaxRange(r) { h = (h ^ UInt64(s.character(at: i))) &* 0x100_0000_01b3 }
        return h
    }
}

/// Where I left a note: the first line in sight and how far below the top it was, and the cursor. No top is the very top.
public struct ReadingPlace: Codable, Hashable, Sendable {
    public var top: TextSpot?
    public var offset: Double
    public var cursor: TextSpot
    public init(top: TextSpot?, offset: Double, cursor: TextSpot) { (self.top, self.offset, self.cursor) = (top, offset, cursor) }

    fileprivate var isStart: Bool { top == nil && cursor.line + cursor.within == 0 }
}

/// What this device remembers about showing notes. None of it is anyone's words.
@MainActor
@Observable
public final class NotesHere {
    @ObservationIgnored public var defaults: UserDefaults? { didSet { load() } }
    private var orders: [String: NoteOrder] = [:]
    /// Most recently left last.
    @ObservationIgnored private var places: [Kept] = []
    private struct Kept: Codable { var id: UUID, place: ReadingPlace }

    static let ordersKey = "notes.order", placesKey = "notes.places", most = 200

    private func load() {
        func read<T: Decodable>(_ key: String, _ empty: T) -> T { defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? empty }
        orders = read(Self.ordersKey, [:])
        places = read(Self.placesKey, [])
    }

    private func save(_ value: some Encodable, _ key: String) { defaults?.set(try? JSONEncoder().encode(value), forKey: key) }

    public func order(of list: ListID) -> NoteOrder { orders[Self.key(list)] ?? .usual(for: list) }

    public func setOrder(_ order: NoteOrder, of list: ListID) {
        orders[Self.key(list)] = order == .usual(for: list) ? nil : order
        save(orders, Self.ordersKey)
    }

    private static func key(_ list: ListID) -> String { "\(list)" }

    public func place(in note: UUID) -> ReadingPlace? { places.last { $0.id == note }?.place }

    fileprivate func setPlace(_ place: ReadingPlace, in note: UUID) {
        guard self.place(in: note) != place else { return }
        places.removeAll { $0.id == note }
        if !place.isStart { places.append(Kept(id: note, place: place)) }
        places = places.suffix(Self.most)
        save(places, Self.placesKey)
    }

    fileprivate var placed: [UUID] { places.map(\.id) }

    fileprivate func forget(except kept: Set<UUID>) {
        guard places.contains(where: { !kept.contains($0.id) }) else { return }
        places.removeAll { !kept.contains($0.id) }
        save(places, Self.placesKey)
    }

    /// For erasing this device's copy.
    public func forgetPlaces() { forget(except: []) }
}

public extension Library {
    /// Keeps where I was in a note, for this device.
    func leave(_ note: UUID, at place: ReadingPlace) {
        notesHere.setPlace(place, in: note)
        forgetPurgedPlaces()
    }

    /// Notes deleted for good, here or on another device, leave nothing behind. Those in the Trash can come back.
    func forgetPurgedPlaces() {
        let ids = notesHere.placed
        guard !ids.isEmpty, let kept = try? store.db.read({ db in
            try String.fetchAll(db, sql: """
                SELECT id FROM view WHERE type = 'note' AND json_extract(state, '$.clocks._purged') IS NULL AND id IN (\(ids.map { _ in "?" }.joined(separator: ", ")))
                """, arguments: StatementArguments(ids.map(\.uuidString)))
        }) else { return }
        notesHere.forget(except: Set(kept.compactMap(UUID.init(uuidString:))))
    }

    /// A list of notes in the order chosen for it here, but for those in the folders it shows. With a `tag`, all that have it, wherever
    /// they are in it.
    func noteSections(in list: ListID, tag: String? = nil) -> [NoteSection] {
        let order = notesHere.order(of: list), today = today
        var all = tag.map { tag in snapshot.notes(in: list).filter { $0.has(tag: tag) } } ?? snapshot.looseNotes(in: list)
        if list != .journal, order.by == .title { all = titleOrder.sorted(all) }
        return snapshot.noteSections(of: all, in: list, today: today, calendar: calendar, order: order)
    }

    /// The tags on a list's notes, to filter it by. "Work" and "work" are one.
    func noteTags(in list: ListID) -> [String] {
        var seen: [String: String] = [:]
        for note in snapshot.notes where !note.tags.isEmpty && note.isIn(list, of: snapshot) { for tag in note.tags where seen[tag.lowercased()] == nil { seen[tag.lowercased()] = tag } }
        return seen.values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

public extension Note {
    func has(tag: String) -> Bool { tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }
}

/// Sorts notes by title as the Finder does, which takes a while with thousands. They start in the order they were in last, so
/// it only has to look them over.
@MainActor
final class TitleOrder {
    private var ranks: [UUID: Int] = [:]

    func sorted(_ notes: [Note]) -> [Note] {
        let out = notes.map { (rank: ranks[$0.id] ?? .max, note: $0, title: $0.displayTitle) }.sorted { $0.rank < $1.rank }
            .sorted { a, b in
                switch a.title.localizedStandardCompare(b.title) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: a.note.id.uuidString < b.note.id.uuidString
                }
            }.map(\.note)
        for (i, n) in out.enumerated() { ranks[n.id] = i }
        return out
    }
}
