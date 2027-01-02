import BureauCore
import BureauEngine
import BureauKit
#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
import Testing
@testable import BureauAgent
@testable import BureauCLIKit

@MainActor
struct CLITests {
    let library: Library
    let calendar: Calendar
    let today = Day(year: 2026, month: 12, day: 21)   // a Monday

    init() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        cal.locale = Locale(identifier: "en_US")
        cal.firstWeekday = 2
        calendar = cal
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        library.calendar = cal
        let noon = today.date(calendar: cal).addingTimeInterval(12 * 3600)
        library.now = { noon }
    }

    var printer: Printer { Printer(snapshot: library.snapshot, today: today, calendar: calendar) }

    func plan(_ r: AddRequest) throws -> AddPlan {
        try AddPlanner.plan(r, snapshot: library.snapshot, tags: library.allTags, today: today, calendar: calendar)
    }

    @discardableResult
    func add(_ text: String, _ r: (inout AddRequest) -> Void = { _ in }) throws -> UUID {
        var req = AddRequest(text: text)
        r(&req)
        let p = try plan(req)
        return try #require(library.addTodo(p.title, at: p.placement, fields: p.fields))
    }

    // MARK: Ids

    @Test func shortIDs() {
        let id = UUID(uuidString: "0193A1B2-C3D4-7E5F-8A9B-0C1D2E3F4A5B")!
        #expect(ShortID.of(id) == "2e3f4a5b")
        #expect(ShortID.full(id) == "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b")
        #expect(ShortID.hex("2E3F4A5B") == "2e3f4a5b")
        #expect(ShortID.hex("0c1d-2e3f4a5b") == "0c1d2e3f4a5b")
        #expect(ShortID.hex("a5b") == nil)          // too short
        #expect(ShortID.hex("milk") == nil)         // not hex
        #expect(ShortID.hex("cafe") == nil && ShortID.hex("2027") == nil)   // more likely words
        #expect(ShortID.hex("#cafe") == "cafe" && ShortID.hex("#2027") == "2027")
        #expect(ShortID.hex("4a5b") == "4a5b" && ShortID.hex("deadbeef") == "deadbeef")
        #expect(ShortID.matches(id, "0c1d2e3f4a5b"))
        #expect(ShortID.matches(id, ShortID.full(id).filter(\.isHexDigit)))
        #expect(!ShortID.matches(id, "0193a1b2"))   // the timestamp head isn't an id
        // Ids made in the same instant still get different short ids.
        let ids = (0..<200).map { _ in UUID.v7() }
        #expect(Set(ids.map(ShortID.of)).count == 200)
    }

    // MARK: Lists

    @Test func listNames() throws {
        let home = try #require(library.addArea("Home"))
        let personal = try #require(library.addArea("Personal"))
        let garden = try #require(library.addProject("Garden", area: home))
        let gardenOld = try #require(library.addProject("garden", area: nil))
        library.set(RecordRef(.project, gardenOld), ["status": "completed"])
        library.addProject("Garage", area: nil)
        let s = library.snapshot

        #expect(Resolve.list("Inbox", in: s) == .success(.builtin(.inbox)))
        #expect(Resolve.list("LOGBOOK", in: s) == .success(.builtin(.logbook)))
        #expect(Resolve.list("deadlines", in: s) == .success(.builtin(.deadlines)))
        #expect(Resolve.list("Repeating", in: s) == .success(.builtin(.repeating)))
        // Never a place to add to.
        #expect(Resolve.list("deadlines", in: s, builtins: false) == .failure(.none))
        // Case-insensitive; an open project wins over a finished one with the same name.
        #expect(Resolve.list("GARDEN", in: s).map(\.listID) == .success(.project(garden)))
        #expect(Resolve.list("pers", in: s).map(\.listID) == .success(.area(personal)))
        #expect(Resolve.list(ShortID.of(home), in: s).map(\.listID) == .success(.area(home)))
        #expect(Resolve.list("nothing", in: s) == .failure(.none))
        guard case .failure(.ambiguous(let c)) = Resolve.list("gar", in: s) else { Issue.record("not ambiguous"); return }
        #expect(c.map(\.title).sorted() == ["Garage", "Garden"])
        #expect(c.allSatisfy { $0.kind == "project" && $0.shortId.count == 8 })
    }

    // MARK: Matching to-dos

    @Test func todoMatching() throws {
        let milk = try add("Buy milk")
        try add("Buy oat milk")
        let bank = try add("Call the bank")
        let s = { library.snapshot }
        let search = { (q: String) in library.search(q) }

        #expect(Resolve.todo([ShortID.of(bank)], in: s(), search: search) == .one(library.snapshot.todo(bank)!))
        #expect(Resolve.todo([ShortID.full(bank).uppercased()], in: s(), search: search) == .one(library.snapshot.todo(bank)!))
        #expect(Resolve.todo(["call", "bank"], in: s(), search: search) == .one(library.snapshot.todo(bank)!))
        guard case .many(let both) = Resolve.todo(["milk"], in: s(), search: search) else { Issue.record("not many"); return }
        #expect(both.count == 2)
        #expect(Resolve.todo(["dentist"], in: s(), search: search) == .none)

        // Done to-dos don't match words, so the rest becomes unique.
        library.complete(milk)
        guard case .one(let oat) = Resolve.todo(["milk"], in: s(), search: search) else { Issue.record("not one"); return }
        #expect(oat.title == "Buy oat milk")
        // An id still finds a done one.
        #expect(Resolve.todo([ShortID.of(milk)], in: s(), search: search) == .one(library.snapshot.todo(milk)!))
    }

    /// `bureau done feed` completes "Feed the cat", never whatever has an id ending in feed.
    @Test func aWordIsSearchedForBeforeItsAnID() throws {
        let other = UUID(uuidString: "0193A1B2-C3D4-7E5F-8A9B-0C1D2E3FFEED")!
        _ = try library.store.perform(.create(["title": "Something else", "state": "open"]), on: RecordRef(.todo, other))
        library.reload()
        let search = { (q: String) in library.search(q) }
        #expect(Resolve.todo(["feed"], in: library.snapshot, search: search) == .none)
        let cat = try add("Feed the cat")
        #expect(Resolve.todo(["feed"], in: library.snapshot, search: search) == .one(library.snapshot.todo(cat)!))
        #expect(Resolve.todo(["#feed"], in: library.snapshot, search: search) == .one(library.snapshot.todo(other)!))
    }

    #if canImport(Security)
    // MARK: Connecting

    /// Changes that never reached the old server outlive a new connection, unless forced.
    @Test func connectingElsewhereKeepsUnsentChanges() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "bureau-cli-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let env = CLIEnvironment(keychainService: "unused", environment: ["BUREAU_CLI_DATA_DIR": dir.path, "BUREAU_CLI_SYNC_TIMEOUT": "2"])
        // Nothing listens on port 9, so every sync finds the server offline.
        let key = Envelope.KeyConfig(keyID: 1, publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey).encoded
        func connection(_ name: String, port: Int = 9) -> Connection {
            Connection(serverURL: URL(string: "http://127.0.0.1:\(port)")!, keyConfig: key, token: "bud_test", deviceName: name)
        }
        let old = connection("old")
        do { _ = try #require(Session(old, environment: env).library.addTodo("Only here", at: .inbox)) }

        var saved: [String] = []
        await #expect(throws: CLIError.self) {
            _ = try await Session.connect(connection("new"), replacing: old, environment: env, force: false) { saved.append($0.deviceName) }
        }
        await #expect(throws: CLIError.self) {
            _ = try await Session.connect(connection("old", port: 10), replacing: old, environment: env, force: true) { saved.append($0.deviceName) }
        }
        // Not when it can't be saved, either.
        struct NoKeychain: Error {}
        await #expect(throws: CLIError.self) {
            _ = try await Session.connect(connection("new"), replacing: old, environment: env, force: true) { _ in throw NoKeychain() }
        }
        #expect(saved.isEmpty)
        #expect(try Session(old, environment: env).library.snapshot.todos.map(\.title) == ["Only here"])

        // The same device again, with a new token, keeps its copy.
        let again = try await Session.connect(connection("old"), replacing: old, environment: env, force: false) { saved.append($0.nodeID) }
        #expect(saved == [old.nodeID] && again.session.unsent == 1)

        _ = try await Session.connect(connection("new"), replacing: old, environment: env, force: true) { _ in }
        #expect(!FileManager.default.fileExists(atPath: env.replicaURL(old).path))
        #expect(FileManager.default.fileExists(atPath: env.replicaURL(connection("new")).path))
    }

    /// After the server was restored, what it lost may be only here, though nothing is waiting to be sent.
    @Test func disconnectingWaitsForWhatTheServerLost() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "bureau-cli-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let env = CLIEnvironment(keychainService: "unused", environment: ["BUREAU_CLI_DATA_DIR": dir.path, "BUREAU_CLI_SYNC_TIMEOUT": "2"])
        let key = Envelope.KeyConfig(keyID: 1, publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey).encoded
        let connection = Connection(serverURL: URL(string: "http://127.0.0.1:9")!, keyConfig: key, token: "bud_test", deviceName: "old")
        do { _ = try Session(connection, environment: env) }
        try await Session.checkNothingUnsent(connection, environment: env, force: false)
        do { try Session(connection, environment: env).store.rejoin(LostHistory(restore: 10, after: 5)) }
        await #expect(throws: CLIError.self) { try await Session.checkNothingUnsent(connection, environment: env, force: false) }
        try await Session.checkNothingUnsent(connection, environment: env, force: true)
    }
    #endif

    // MARK: add → placement

    @Test func quickEntryText() throws {
        library.addArea("Personal")
        let p = try plan(AddRequest(text: "Call the bank tomorrow 9am #Personal @errand !fri"))
        #expect(p.title == "Call the bank")
        #expect(p.placement == .area(library.snapshot.areas[0].id))
        #expect(p.fields["when"] == .string("2026-12-22"))
        #expect(p.fields["deadline"] == .string("2026-12-25"))
        #expect(p.fields["tags"] == .array([.string("errand")]))
        let reminder = try #require(p.fields["reminder"]?.string.flatMap { ISO8601DateFormatter().date(from: $0) })
        #expect(calendar.component(.hour, from: reminder) == 9)
        #expect(Day(reminder, calendar: calendar) == Day(year: 2026, month: 12, day: 22))
    }

    @Test func plainTextGoesToTheInbox() throws {
        let p = try plan(AddRequest(text: "Water the plants"))
        #expect(p == AddPlan(title: "Water the plants", placement: .inbox, fields: [:]))
        let id = try add("Water the plants")
        #expect(library.list(.inbox).allTodos.map(\.id) == [id])
    }

    @Test func flagsOverrideTheText() throws {
        let work = try #require(library.addProject("Work", area: nil))
        library.addArea("Personal")
        library.addTodo("tagged", at: .inbox, fields: ["tags": .array([.string("Errand")])])
        let p = try plan(AddRequest(text: "Call the bank tomorrow #Personal !fri", notes: "acct 42", list: "work",
                                    when: "tonight", deadline: "none", tags: ["errand", "@phone"]))
        #expect(p.title == "Call the bank")
        #expect(p.placement == .project(work))
        #expect(p.fields["when"] == .string("2026-12-21"))
        #expect(p.fields["evening"] == true)
        #expect(p.fields["deadline"] == nil)
        #expect(p.fields["notes"] == .string("acct 42"))
        // An existing tag keeps its spelling.
        #expect(p.fields["tags"] == .array([.string("Errand"), .string("phone")]))

        let anytime = try plan(AddRequest(text: "Read tomorrow", when: "anytime"))
        #expect(anytime.fields["when"] == nil && anytime.placement == .anytime, "in the default area, not the Inbox")
        #expect(try plan(AddRequest(text: "Read tomorrow", when: "none")).fields["when"] == nil)
        let inbox = try plan(AddRequest(text: "Thing #Work", list: "inbox"))
        #expect(inbox.placement == .inbox)
        #expect(try plan(AddRequest(text: "Learn Welsh", when: "someday")).placement == .anytime, "there was a Someday once")
    }

    @Test func addsOneThatRepeats() throws {
        let p = try plan(AddRequest(text: "Bins", repeats: "every monday at 9am"))
        #expect(p.fields["repeat"].flatMap { RepeatRule($0) } == RepeatRule.parse("every monday at 9am") && p.fields["when"] == .string(today.description))
        #expect(p.fields["reminder"] != nil, "a time reminds me the first time too")
        #expect(try plan(AddRequest(text: "Bins", when: "2027-01-05", repeats: "weekly")).fields["when"] == "2027-01-05")
        for r in [AddRequest(text: "x", repeats: "now and then"), AddRequest(text: "x", when: "anytime", repeats: "weekly")] { #expect(throws: CLIError.self) { try plan(r) } }
    }

    @Test func badAddArguments() throws {
        library.addProject("Garden", area: nil)
        library.addProject("Garage", area: nil)
        #expect(throws: CLIError.usage("Couldn't read --when as a date, such as today, tonight, tomorrow 9am, fri, 2027-01-05 or anytime.")) {
            try plan(AddRequest(text: "x", when: "whenever"))
        }
        #expect((try? plan(AddRequest(text: "x", deadline: "someday"))) == nil)
        #expect(throws: CLIError(.notFound, "No project or area matches --list.")) { try plan(AddRequest(text: "x", list: "Kitchen")) }
        #expect(throws: AmbiguousList.self) { try plan(AddRequest(text: "x", list: "Gar")) }
        #expect(throws: CLIError.usage("The to-do needs a title.")) { try plan(AddRequest(text: "  ")) }
    }

    @Test func exitCodes() {
        #expect(CLIError.notConnected.exitCode == 3)
        #expect(CLIError.usage("x").exitCode == 2)
        #expect(CLIError(.ambiguous, "x").exitCode == 1)
        #expect(CLIError.failure("x").exitCode == 1)
    }

    // MARK: Formatting

    @Test func lines() throws {
        library.addArea("Personal")
        let id = try add("Call the bank tomorrow 9am #Personal @errand !fri")
        let t = try #require(library.snapshot.todo(id))
        #expect(printer.line(t) == "[ ] \(ShortID.of(id))  Call the bank  (Tomorrow at 9:00 AM · due Friday · Personal · @errand)")
        library.complete(id)
        let done = try #require(library.snapshot.todo(id))
        #expect(printer.line(done).hasPrefix("[x] \(ShortID.of(id))  Call the bank"))
        #expect(printer.line(done).hasSuffix("done Today)"))
    }

    @Test func todayText() throws {
        let a = try add("Stretch today")
        let b = try add("Read tonight")
        let c = try add("Pay rent", { $0.deadline = "today" })
        let s = try add("Agent idea")
        library.set(RecordRef(.todo, s), ["state": "suggested"])
        let r = printer.render(.builtin(.today), library.list(.today))
        #expect(r.text == """
            Today · Monday, December 21
              [ ] \(ShortID.of(a))  Stretch
              [ ] \(ShortID.of(c))  Pay rent  (due today)

            This Evening
              [ ] \(ShortID.of(b))  Read

            Suggested by agents (1)
              [?] \(ShortID.of(s))  Agent idea
            """)
        #expect(r.json.list == "today")
        #expect(r.json.today == "2026-12-21")
        #expect(r.json.sections.map(\.kind) == ["plain", "evening"])
        #expect(r.json.sections[1].title == "This Evening")
        #expect(r.json.suggested.map(\.shortId) == [ShortID.of(s)])
    }

    @Test func focusText() throws {
        let a = try add("Stretch today"), b = try add("Write today")
        library.setFocus([b], true)
        let r = printer.render(.builtin(.today), library.list(.today))
        #expect(r.text == """
            Today · Monday, December 21

            Focus
              [ ] \(ShortID.of(b))  Write

            Also Today
              [ ] \(ShortID.of(a))  Stretch
            """)
        #expect(r.json.sections.map(\.kind) == ["focus", "plain"] && r.json.sections[0].todos[0].focus)
        #expect(printer.line(try #require(library.snapshot.todo(b))).contains("focus"))
    }

    @Test func emptyListAndProject() throws {
        #expect(printer.render(.builtin(.inbox), library.list(.inbox)).text == "Inbox\n  Nothing here.")
        let pid = try #require(library.addProject("Garden", area: nil))
        let h = try #require(library.addHeading("Spring", project: pid))
        let loose = try add("Buy seeds #Garden")
        let under = try #require(library.addTodo("Prune roses", at: .project(pid, heading: h)))
        let project = try #require(library.snapshot.project(pid))
        let r = printer.render(.project(project), library.list(.project(pid)))
        #expect(r.text == """
            Garden
              [ ] \(ShortID.of(loose))  Buy seeds

            Spring
              [ ] \(ShortID.of(under))  Prune roses
            """)
        #expect(r.json.id == ShortID.full(pid))
        #expect(r.json.sections[1].kind == "heading")
        #expect(r.json.sections[1].id == ShortID.full(h))
    }

    @Test func logbookLimit() throws {
        for n in 1...3 { library.complete(try add("Task \(n)")) }
        let r = printer.render(.builtin(.logbook), library.list(.logbook), limit: 2)
        #expect(r.json.sections.flatMap(\.todos).count == 2)
        #expect(r.text.hasSuffix("… 1 more (use --limit)"))
        #expect(r.text.contains("\nToday\n"))
    }

    @Test func theLogbookSaysWhichAgentFinished() throws {
        let id = try add("Pick a hotel")
        library.set(RecordRef(.todo, id), ["state": "completed", "completedAt": "2026-12-20T18:00:00Z", "completedBy": "agent/scout/s1"])
        let r = printer.render(.builtin(.logbook), library.list(.logbook))
        #expect(r.text.contains("Finished by Agents\n") && r.text.contains("by scout)"))
        #expect(r.json.sections.map(\.kind) == ["agents"] && r.json.sections[0].todos[0].completedBy == "agent/scout/s1")
    }

    @Test func todoJSONIsStable() throws {
        let pid = try #require(library.addProject("Garden", area: nil))
        let id = try add("Buy seeds #Garden @shop")
        let json = JSONOutput.string(printer.json(try #require(library.snapshot.todo(id))))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        // Every key is present, with null for missing values.
        #expect(Set(object.keys) == ["id", "shortId", "title", "notes", "state", "when", "evening", "focus", "deadline", "reminder", "repeats", "project",
                                     "area", "heading", "tags", "needsYou", "createdBy", "completedAt", "completedBy"])
        #expect(object["id"] as? String == ShortID.full(id))
        #expect(object["when"] is NSNull)
        #expect((object["project"] as? [String: String])?["id"] == ShortID.full(pid))
        #expect(object["tags"] as? [String] == ["shop"])
        #expect(object["createdBy"] as? String == "user/test")
        #expect(json.contains("\"area\" : null"))
    }

    @Test func aHandwrittenPageSaysWhereItIs() throws {
        var scan = Scan(from: "reMarkable", document: "Plans", page: 2, pages: 3, written: "2026-12-07", image: UUID())
        scan.folder = ["Home"]
        let state = RecordState(ref: RecordRef(.note, .v7()), fields: ["kind": "handwritten", "title": "The garden", "body": "x", "scan": scan.value], clocks: [:], deleted: false,
                                createdBy: .system(job: "remarkable"), updatedBy: .system(job: "remarkable"), seq: 1)
        let note = try #require(Note(state)), json = printer.json(note)
        #expect(printer.line(note).contains(" · reMarkable: Plans, page 2 of 3)"))
        #expect(json.scan?.document == "Plans" && json.scan?.folder == ["Home"] && json.scan?.page == 2 && json.scan?.pages == 3)
        #expect(JSONOutput.string(json).contains("\"reader\" : null"))
    }

    #if canImport(Security)
    @Test func setupLinkComesFromTheFirstNonEmptyLine() throws {
        #expect(try SetupLinkInput.link(in: "bureau://connect?u=x&t=y\n") == "bureau://connect?u=x&t=y")
        #expect(try SetupLinkInput.link(in: "\n   \n  bureau://connect?a=1  \r\nignored\n") == "bureau://connect?a=1")
        #expect(throws: CLIError.self) { try SetupLinkInput.link(in: " \n\t\n") }
        #expect(throws: CLIError.self) { try SetupLinkInput.link(in: "") }
        #expect(!SetupLinkInput.argumentRefused.contains("bud_"))
    }
    #endif

    @Test func environment() {
        let e = CLIEnvironment(environment: ["BUREAU_CLI_DATA_DIR": "/tmp/x", "BUREAU_CLI_KEYCHAIN_SERVICE": "test.service"])
        #expect(e.keychainService == "test.service")
        #expect(e.dataDirectory.path == "/tmp/x")
        #expect(CLIEnvironment(keychainService: "flag", environment: ["BUREAU_CLI_KEYCHAIN_SERVICE": "env"]).keychainService == "flag")
        let d = CLIEnvironment(environment: [:])
        #expect(d.keychainService == "com.merimerimeri.bureau.cli.connection")
        #expect(d.dataDirectory.path.hasSuffix("/Bureau CLI"))
    }
}
