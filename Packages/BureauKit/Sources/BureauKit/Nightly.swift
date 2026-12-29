import BureauCore
import Foundation

/// The note I leave Nightly, one a night, and the setting the server counts days by.
public extension Library {
    /// The time zone in Settings, or this device's until there's one.
    var homeTimeZone: TimeZone { chosenTimeZone ?? calendar.timeZone }

    /// The time zone in Settings. nil until one is chosen.
    var chosenTimeZone: TimeZone? {
        // The snapshot leaves Settings out, so this is what tells a view that it may have changed.
        _ = loadedVersion
        return (try? store.record(Schema.settings))?.fields["timeZone"]?.string.flatMap(TimeZone.init(identifier:))
    }

    /// Sets the time zone agents' daily limits, their "today" and Nightly's night go by. Only a device with the whole library may.
    @discardableResult
    func setHomeTimeZone(_ zone: TimeZone) -> Bool {
        let fields: Fields = ["timeZone": .string(zone.identifier)]
        return run {
            // Another device may have made it already. Then the server drops this create, and the change after it still counts.
            if try store.record(Schema.settings) == nil { try store.perform(.create(fields), on: Schema.settings) }
            try store.perform(.set(fields), on: Schema.settings)
        }
    }

    /// Changes one of the settings all devices share. Only a device with the whole library may.
    internal func setSetting(_ key: String, _ value: Value) -> Bool {
        run {
            // As in `setHomeTimeZone`: another device may have made the record already.
            if try store.record(Schema.settings) == nil { try store.perform(.create(["timeZone": .string(homeTimeZone.identifier)]), on: Schema.settings) }
            try store.perform(.set([key: value]), on: Schema.settings)
        }
    }

    /// The note for the coming night, if I've left one. From 7am it's the next night's.
    var nightlyNote: Note? { snapshot.nightlyNote(for: Nightly.night(at: now(), in: homeTimeZone), in: homeTimeZone) }

    /// Leaves Nightly a note for the coming night, in place of what the note said before. An empty one takes it back.
    /// If Settings has no time zone yet, this device's becomes it, or the server and Nightly would go by UTC's nights.
    @discardableResult
    func leaveNightlyNote(_ text: String) -> Bool {
        let existing = nightlyNote?.ref, ref = existing ?? RecordRef(.note, Nightly.noteID(Nightly.night(at: now(), in: homeTimeZone)))
        return run {
            let state = try store.record(ref)
            if text.allSatisfy(\.isWhitespace) {
                if let state, !state.deleted { try store.perform(.delete, on: ref) }
                return
            }
            // Settings are the whole library's, so a device with only part of it can't make them.
            if try store.record(Schema.settings) == nil, try store.scope()?.everything ?? true {
                try store.perform(.create(["timeZone": .string(homeTimeZone.identifier)]), on: Schema.settings)
            }
            guard let state else {
                // Empty, then written: another device may have made tonight's already. Then the server drops this create,
                // and merges the text into that one.
                try store.perform(.create(["kind": .string(NoteKind.nightlyNote.rawValue), Schema.body: ""]), on: ref)
                try store.editNote(ref, body: text, seen: "")
                return
            }
            // Deleted for good, its id can't be used again.
            if state.purged {
                try store.perform(.create(["kind": .string(NoteKind.nightlyNote.rawValue), Schema.body: .string(text)]), on: RecordRef(.note, .v7(now: now())))
                return
            }
            if state.deleted { try store.perform(.restore, on: ref) }
            let body = state.fields[Schema.body]?.string ?? ""
            if body != text { try store.editNote(ref, body: text, seen: body) }
        }
    }
}

public extension LibrarySnapshot {
    /// The note left for one night: the one with its id, or another made for it.
    func nightlyNote(for night: String, in zone: TimeZone) -> Note? {
        let left = notes.filter { $0.kind == .nightlyNote }, id = Nightly.noteID(night)
        return left.first { $0.id == id }
            // Another night's own id is dated by that night; any other says when the note was written.
            ?? left.filter { n in n.id != Nightly.noteID(LocalDay.of(n.createdAt, in: .gmt)) && Nightly.night(at: n.createdAt, in: zone) == night }
                .max { $0.createdAt < $1.createdAt }
    }
}
