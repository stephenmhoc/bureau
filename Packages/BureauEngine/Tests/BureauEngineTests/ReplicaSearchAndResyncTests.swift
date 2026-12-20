import BureauCore
import Foundation
import GRDB
import Testing
@testable import BureauEngine

@Suite struct ReplicaSearch {
    @Test func wordsMatchAsPrefixesRankedByTitle() throws {
        let d = try Device("mac")
        let review = RecordRef(.todo, .v7()), other = RecordRef(.todo, .v7()), note = RecordRef(.note, .v7())
        try d.store.perform(.create(["title": "Roadmap review", "state": "open"]), on: review)
        try d.store.perform(.create(["title": "Groceries", "notes": "review the roadmap first", "state": "open"]), on: other)
        try d.store.perform(.create(["kind": "note", "title": "Ideas", "body": "nothing about roads"]), on: note)

        #expect(try d.store.search("ro rev") == [review, other])
        let road = try d.store.search("ROAD")
        #expect(road.first == review && Set(road) == [review, other, note], "title matches rank first")
        #expect(try d.store.search("ro rev", types: [.note]).isEmpty)
        #expect(try d.store.search("road", types: [.note]) == [note])
        #expect(try d.store.search("road", limit: 1) == [review])
        #expect(try d.store.search("   ").isEmpty)
    }

    @Test func checklistsProjectsAndHeadingsAreIndexed() throws {
        let d = try Device("mac")
        let project = RecordRef(.project, .v7()), heading = RecordRef(.heading, .v7()), todo = RecordRef(.todo, .v7())
        try d.store.perform(.create(["title": "Kitchen", "status": "open"]), on: project)
        try d.store.perform(.create(["title": "Kitchen tools", "project": .string(project.id.uuidString)]), on: heading)
        try d.store.perform(.create(["title": "Shop", "state": "open",
                                     "checklist": .array([.object(["title": "whisk", "done": false])])]), on: todo)
        #expect(try Set(d.store.search("kitch")) == [project, heading])
        #expect(try d.store.search("whisk") == [todo])
    }

    @Test func diacriticsAndCaseDontMatter() throws {
        let d = try Device("mac")
        let todo = RecordRef(.todo, .v7())
        try d.store.perform(.create(["title": "Café Zürich naïve", "state": "open"]), on: todo)
        #expect(try d.store.search("cafe zurich") == [todo])
        #expect(try d.store.search("CAFÉ NAI") == [todo])
        #expect(try d.store.search("Ζ").isEmpty)
    }

    @Test func ftsSyntaxIsJustText() throws {
        let d = try Device("mac")
        let todo = RecordRef(.todo, .v7())
        try d.store.perform(.create(["title": "Call \"Bob\" about the NEAR-term plan", "state": "open"]), on: todo)
        for query in ["\"bob", "bob\"", "title:bob", "bob OR", "NEAR(bob", "-bob", "bob*", "(bob)", "\"\"", "* ^ :", "near-term"] {
            #expect(throws: Never.self) { try d.store.search(query) }
        }
        #expect(try d.store.search("\"bob") == [todo])
        #expect(try d.store.search("near-term") == [todo])
        #expect(try d.store.search("* ^ :").isEmpty)
        #expect(try d.store.search("bob OR zebra").isEmpty, "OR is a word to match, not an operator")
    }

    @Test func editsAndDeletesKeepTheIndexCurrent() throws {
        let server = try ServerStore()
        let d = try Device("mac")
        let todo = RecordRef(.todo, .v7())
        try d.store.perform(.create(["title": "Old name", "state": "open"]), on: todo)
        try d.store.perform(.set(["title": "New name"]), on: todo)
        #expect(try d.store.search("old").isEmpty)
        #expect(try d.store.search("new") == [todo])
        try d.push(to: server); try d.pull(from: server)
        #expect(try d.store.search("new") == [todo])
        try d.store.perform(.delete, on: todo)
        #expect(try d.store.search("new").isEmpty)
        try d.push(to: server); try d.pull(from: server)
        #expect(try d.store.search("new").isEmpty)
        try d.store.perform(.restore, on: todo)
        #expect(try d.store.search("new") == [todo])
        let count = try d.store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM search") }
        #expect(count == 1)
    }

    @Test func upgradingBackfillsTheIndex() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "replica-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let todo = RecordRef(.todo, .v7()), gone = RecordRef(.todo, .v7())
        do {
            let db = try DatabaseQueue(path: path)
            try ReplicaStore.migrator.migrate(db, upTo: "v1")
            for (ref, deleted) in [(todo, false), (gone, true)] {
                let state = RecordState(ref: ref, fields: ["title": "Roadmap review", "state": "open"], clocks: [:], deleted: deleted,
                                        createdBy: .user(device: "mac"), updatedBy: .user(device: "mac"), seq: 1)
                try db.write { try $0.execute(sql: "INSERT INTO view (type, id, state, deleted) VALUES (?, ?, ?, ?)",
                                              arguments: [ref.type.rawValue, ref.id.uuidString, JSON.encode(state), deleted]) }
            }
            try db.close()
        }
        let store = try ReplicaStore(path: path, actor: .user(device: "mac"), node: "mac")
        #expect(try store.search("roadmap") == [todo])
    }
}

@Suite struct ReplicaResync {
    /// The server purged a record this device still has; the device's cursor is too old, so it pulls again from zero
    /// and must drop what the server no longer has, keep showing everything else, and still send its unsent changes.
    @Test func resyncDropsPurgedRecordsAndKeepsUnsentChanges() throws {
        let server = try ServerStore()
        let mac = try Device("mac"), phone = try Device("phone")
        let kept = RecordRef(.todo, .v7()), purged = RecordRef(.todo, .v7()), offline = RecordRef(.todo, .v7())
        try mac.store.perform(.create(["title": "Kept", "state": "open"]), on: kept)
        try mac.store.perform(.create(["title": "Purged", "state": "open"]), on: purged)
        try mac.push(to: server); try mac.pull(from: server)
        try phone.pull(from: server)
        #expect(try phone.store.search("purged") == [purged])

        try server.db.write { try $0.execute(sql: "DELETE FROM record WHERE id = ?", arguments: [purged.id.uuidString]) }
        try phone.store.perform(.create(["title": "Made offline", "state": "open"]), on: offline)
        try phone.store.perform(.set(["title": "Kept, renamed"]), on: kept)

        try phone.store.resetForResync()
        #expect(try phone.store.cursor() == 0)
        #expect(try phone.store.isResyncing())
        #expect(try phone.store.record(purged) != nil, "nothing disappears before the pull from zero finishes")

        try phone.pull(from: server, pageSize: 1)
        #expect(try !phone.store.isResyncing())
        #expect(try phone.store.record(purged) == nil)
        #expect(try phone.store.search("purged").isEmpty)
        #expect(try phone.store.record(offline)?.fields["title"] == "Made offline")
        #expect(try phone.store.record(kept)?.fields["title"] == "Kept, renamed")
        #expect(try phone.store.unconfirmedCount() == 2)

        try phone.push(to: server); try phone.pull(from: server)
        #expect(try phone.store.unconfirmedCount() == 0)
        #expect(try server.record(offline) != nil)
        #expect(try server.record(kept)?.fields["title"] == "Kept, renamed")
        #expect(try Set(phone.store.records().map(\.ref)) == Set(server.allRecords().map(\.ref)))
    }
}
