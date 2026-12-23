import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// How long a save while typing holds the main thread, with 5,000 notes and one of 100 KB. Run by hand, since a busy machine
/// is slower: `BUREAU_SPEED=1 swift test -c release -Xswiftc -enable-testing --filter NoteSpeed`. The iPhone's tests have it too.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["BUREAU_SPEED"] != nil))
struct NoteSpeedTests {
    static let words = "the note says what we tried on the page and why it was slow to load in the morning before anyone had looked at the numbers again".split(separator: " ")

    /// Ordinary writing with some Markdown in it, about as long as asked.
    static func body(_ seed: Int, bytes: Int) -> String {
        var out = "## Part \(seed)\n\n", i = seed
        while out.utf8.count < bytes {
            let line = (0..<12).map { _ in i += 7; return String(words[i % words.count]) }.joined(separator: " ")
            out += [line + ".\n", "- [ ] " + line + "\n", "- **" + line + "**\n", "See [" + line + "](https://example.com/\(i))\n\n"][i % 4]
        }
        return out
    }

    static func library(notes: Int) throws -> (library: Library, large: UUID, small: UUID) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "NoteSpeed-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        let store = try ReplicaStore(path: folder.appending(path: "replica.sqlite").path, actor: .user(device: "speed"), node: "speed", shared: true)
        #else
        let store = try ReplicaStore(path: folder.appending(path: "replica.sqlite").path, actor: .user(device: "speed"), node: "speed")
        #endif
        let actor = Actor.user(device: "other"), now = HybridClock.systemMillis()
        var ids: [UUID] = [], states: [RecordState] = []
        for i in 0..<notes {
            let id = UUID.v7(), clock = HLC(millis: now - UInt64(i) * 3_600_000, counter: 0, node: "other")
            let fields: Fields = ["title": .string(i % 5 == 0 ? "" : "Note \(i)"), "body": .string(body(i, bytes: i == 1 ? 100_000 : 600 + i % 7 * 400)), "kind": "note"]
            let op = Op(actor: actor, record: RecordRef(.note, id), kind: .create(fields), clock: clock)
            var s = try Reducer.reduce(op, nil, bodyAt: { _ in nil }).state
            s.seq = Int64(i + 1)
            states.append(s)
            ids.append(id)
        }
        for start in stride(from: 0, to: states.count, by: 500) {
            let page = Array(states[start..<min(start + 500, states.count)])
            try store.apply(PullResponse(records: page, cursor: page.last!.seq, more: start + 500 < states.count))
        }
        return (Library(store: store), ids[1], ids[2])
    }

    static func ms(_ body: () throws -> Void) rethrows -> Double {
        let d = try ContinuousClock().measure(body).components
        return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
    }

    @Test func searching() async throws {
        let library = try Self.library(notes: 5000).library
        for q in ["t", "the", "morning", "page slow", "part 44"] {
            var index: [Double] = [], all: [Double] = []
            for _ in 0..<7 {
                index.append(Self.ms { _ = library.searchNotes(q, limit: 30) })
                let start = ContinuousClock.now
                _ = await library.findNotes(q)
                all.append(Double((ContinuousClock.now - start).components.attoseconds) / 1e15)
            }
            Self.say("searching for \(q), the index", index)
            Self.say("searching for \(q), with excerpts", all)
        }
        library.notesHere.setOrder(NoteOrder(by: .title), of: .notes)
        Self.say("first list by title", [Self.ms { _ = library.noteSections(in: .notes) }])
        Self.say("next lists by title", (0..<7).map { _ in Self.ms { _ = library.noteSections(in: .notes) } })
    }

    static func say(_ what: String, _ times: [Double]) {
        let t = times.sorted()
        print("SPEED \(what): median \(String(format: "%.2f", t[t.count / 2])) ms, worst \(String(format: "%.2f", t.last!)) ms")
    }

    @Test func savingWhileTyping() async throws {
        var made: (library: Library, large: UUID, small: UUID)!
        Self.say("making and opening", [try Self.ms { made = try Self.library(notes: 5000) }])
        let library = made.library
        for (name, id) in [("ordinary note", made.small), ("100 KB note", made.large)] {
            let session = try #require(library.noteSession(id))
            var saves: [Double] = [], stores: [Double] = [], reads: [Double] = [], after: [Double] = []
            for i in 0..<30 {
                session.edit(text: session.text + (i % 10 == 9 ? "\n" : "word "))
                saves.append(Self.ms { session.save() })
                let start = ContinuousClock.now
                await Task.yield()
                after.append(Double((ContinuousClock.now - start).components.attoseconds) / 1e15)
                let text = session.text + "x"
                stores.append(try Self.ms { try library.store.editNote(RecordRef(.note, id), body: text, seen: session.text) })
                reads.append(Self.ms { library.reload() })
                try await Task.sleep(for: .milliseconds(20))
            }
            Self.say("\(name), whole save", saves)
            Self.say("\(name), of which the store", stores)
            Self.say("\(name), of which the library", reads)
        }
        var lists: [Double] = [], rows: [Double] = []
        for _ in 0..<10 {
            lists.append(Self.ms { _ = library.snapshot.noteSections(in: .notes, today: library.today, calendar: library.calendar) })
            rows.append(Self.ms { for n in library.snapshot.notes.prefix(12) { _ = (n.displayTitle, n.preview) } })
        }
        Self.say("a list's sections", lists)
        Self.say("twelve rows' titles and previews", rows)
    }
}
