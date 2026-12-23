import BureauCore
import Foundation
import GRDB

/// Jobs the server does by the clock in my time zone.
extension ServerStore {
    /// Once the hour Nightly's entry is due has passed without one, makes an ordinary journal entry saying so, once a
    /// night, so every device shows it where the entry would have been. Returns whether it did.
    /// - Parameter since: when the agent was made. It isn't expected before its first whole night.
    public func noteMissedNightly(since made: Date, now: Date = Date()) throws -> Bool {
        try db.write { db in
            let zone = try timeZone(db), night = LocalDay.of(now, in: zone)
            guard let due = Nightly.due(night, in: zone), now >= due, made < due.addingTimeInterval(-7 * 3600) else { return false }
            let ref = RecordRef(.note, Nightly.missedID(night, due: due))
            guard try load(ref, db) == nil else { return false }
            // From noon the day before, whenever it's scheduled. One I've deleted since still counts. So does this check's own
            // from earlier today, whose id differs if I've changed the time zone since.
            let entries = try String.fetchAll(db, sql: """
                SELECT op FROM oplog WHERE at >= ? AND record_type = 'note' AND actor LIKE 'agent/%' AND actor LIKE 'agent/\(Nightly.agent)/%'
                UNION ALL
                SELECT op FROM oplog WHERE at >= ? AND record_type = 'note' AND actor = 'system/\(Self.nightlyCheck)'
                """, arguments: [Self.millis(due.addingTimeInterval(-19 * 3600)), Self.millis(due.addingTimeInterval(-7 * 3600))])
            // A purged one has no kind left.
            guard try !entries.contains(where: {
                if case .create(let f) = try JSON.decode(Op.self, $0).kind { [NoteKind.journal.rawValue, nil].contains(f["kind"]?.string) } else { false }
            }) else { return false }
            let left = try load(RecordRef(.note, Nightly.noteID(night)), db).map { !$0.deleted } ?? false
            let text = "There was no entry by \(Nightly.dueHour):00. It may not have run, or it couldn't reach Bureau."
                + (left ? "\n\nThe note you left for it may not have been read." : "")
            try perform(.create(["kind": .string(NoteKind.journal.rawValue), "title": "Nightly didn't write an entry", Schema.body: .string(text)]),
                        on: ref, job: Self.nightlyCheck, now: now, db)
            return true
        }
    }

    private static let nightlyCheck = "nightly-check"

    /// Sets the time zone in Settings, as the apps do.
    public func setTimeZone(_ zone: TimeZone, now: Date = Date()) throws {
        try db.write { db in
            let fields: Fields = ["timeZone": .string(zone.identifier)]
            try perform(load(Schema.settings, db) == nil ? .create(fields) : .set(fields), on: Schema.settings, job: "admin", now: now, db)
        }
    }

    private func perform(_ kind: Op.Kind, on ref: RecordRef, job: String, now: Date, _ db: Database) throws {
        let existing = try load(ref, db), last = existing?.clocks.values.max() ?? .zero
        let clock = max(HLC(millis: UInt64(max(0, Self.millis(now))), counter: 0, node: "server"), HLC(millis: last.millis, counter: last.counter + 1, node: "server"))
        try perform(kind, on: ref, existing, job: job, clock: clock, now: now, db)
    }

    /// Does what one of the server's own jobs asks, as an op like any other.
    @discardableResult
    func perform(_ kind: Op.Kind, on ref: RecordRef, _ existing: RecordState?, job: String, clock: HLC, now: Date, _ db: Database) throws -> RecordState {
        let op = Op(actor: .system(job: job), record: ref, kind: kind, clock: clock)
        return try commit(op, Reducer.reduce(op, existing) { _ in nil }, isNew: existing == nil, now: now, db).state
    }
}
