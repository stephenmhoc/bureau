import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
import UIKit
import UserNotifications
@testable import Bureau

/// The app and an extension on one replica file, as they are in the app group.
@MainActor
struct SharedFileTests {
    let path = FileManager.default.temporaryDirectory.appending(path: "app-\(UUID().uuidString).sqlite").path

    private func open() throws -> ReplicaStore { try ReplicaStore(path: path, actor: .user(device: "phone"), node: "phone", shared: true) }

    @Test func theAppSeesWhatAnExtensionDidAndClocksNeverRepeat() throws {
        let app = Library(store: try open())
        let first = try #require(app.addTodo("Renew passport", at: .today(evening: false)))

        // An extension: opens, changes, closes.
        let store = try open()
        let theirs = Library(store: store, doneSince: .now)
        theirs.complete(first)
        let second = try NewTodo(title: "Shared", list: .today).add(to: theirs)
        try store.close()

        #expect(app.snapshot.todo(first)?.isOpen == true)
        app.reload()
        #expect(app.snapshot.todo(first)?.isDone == true)
        #expect(app.list(.today).allTodos.map(\.id) == [second])

        app.addTodo("After", at: .inbox)
        let clocks = try app.store.pending().map(\.clock)
        #expect(clocks.count == 4)
        #expect(clocks == clocks.sorted() && Set(clocks).count == clocks.count)
    }

    @Test func bothAddingToTodayKeepTheOrderTheyWereMade() throws {
        let app = Library(store: try open())
        try NewTodo(title: "One", list: .today).addAll(to: app)
        let store = try open()
        try NewTodo(title: "Two", list: .today).addAll(to: Library(store: store))
        try store.close()
        app.reload()
        try NewTodo(title: "Three", list: .today).addAll(to: app)
        #expect(app.list(.today).allTodos.map(\.title) == ["One", "Two", "Three"])
    }

    @Test func withoutAConnectionThereIsNothingToOpen() async {
        // Tests are unsigned, so they have no app group; the app itself still runs from its own container.
        #expect(Replica.folder.lastPathComponent == "Bureau")
        await #expect(throws: ReplicaFailure.self) { try await Replica.change { _ in } }
    }
}

private extension NewTodo {
    @MainActor func addAll(to library: Library) throws { _ = try add(to: library) }
}

/// Links from outside, which are never trusted.
struct AppLinkTests {
    private func link(_ s: String) -> AppLink? { URL(string: s).flatMap(AppLink.init) }

    @Test func showTakesListsAndIds() {
        let id = UUID()
        #expect(link("bureau://show?id=today") == .route(.list(.today)))
        #expect(link("bureau://show?id=\(id.uuidString)") == .route(.record(id)))
        #expect(AppLink(AppLink.show(.project(id))) == .route(.list(.project(id))))
        #expect(link("bureau://show?id=../../etc") == nil)
        #expect(link("bureau://show") == nil)
        #expect(link("https://show?id=today") == nil)
        #expect(link("bureau://delete?id=\(id.uuidString)") == nil)
    }

    @Test func addIsCleanedAndCutShort() {
        #expect(link("bureau://add?title=Buy%20milk") == .route(.add(title: "Buy milk", notes: "", list: nil)))
        // A new line in the title, a control character, and marks that reverse the text after them.
        #expect(link("bureau://add?title=a%0Ab%00%E2%80%AEc&notes=x%0Ay") == .route(.add(title: "a bc", notes: "x\ny", list: nil)))
        #expect(link("bureau://add?title=%F0%9F%91%A8%E2%80%8D%F0%9F%91%A9%E2%80%8D%F0%9F%91%A7") == .route(.add(title: "👨‍👩‍👧", notes: "", list: nil)))
        guard case .route(.add(let title, _, _)) = link("bureau://add?title=" + String(repeating: "a", count: 5000)) else { Issue.record("no route"); return }
        #expect(title.count == AppLink.longestTitle)
    }

    @Test @MainActor func setupLinksOnlyWait() {
        let app = AppModel(library: nil)
        let s = "bureau://connect?u=https://evil.example&k=a&t=bud_x&d=phone"
        app.open(URL(string: s)!)
        #expect(app.pendingSetupLink == s)
        #expect(app.connection == nil)
        #expect(app.registration == nil)
    }

    /// Files opened from notes are decrypted into a temporary folder.
    @Test @MainActor func disconnectingLeavesNoDecryptedFiles() throws {
        final class Kept: ConnectionKeeping {
            func load() throws -> Connection? { nil }
            func save(_ c: Connection) throws {}
            func delete() throws {}
        }
        let place = FileManager.default.temporaryDirectory.appending(path: "NoteFiles/one", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: place.appending(path: "a.txt"))
        AppModel(keychain: Kept()).disconnect(eraseLocalData: false)
        #expect(!FileManager.default.fileExists(atPath: place.path))
    }

    /// A library with a server that can't be reached.
    @MainActor private func offline(_ name: String) throws -> AppModel {
        final class Kept: ConnectionKeeping {
            var saved: Connection?
            func load() throws -> Connection? { saved }
            func save(_ c: Connection) throws { saved = c }
            func delete() throws { saved = nil }
        }
        let app = AppModel(keychain: Kept())
        try app.connect(setupLink: Connection(serverURL: URL(string: "http://localhost:9")!, keyConfig: Data([1, 0, 0x20] + Array(repeating: 9, count: 32) + [0, 4, 0, 1, 0, 3]),
                                              token: "bud_one", deviceName: "\(name)-\(ProcessInfo.processInfo.processIdentifier)").setupLink)
        return app
    }

    /// Leaving and coming back quickly: a pause from before never stops the sync that's running since, whichever was first.
    @Test @MainActor func comingBackQuicklyLeavesSyncRunning() async throws {
        let app = try offline("visits")
        defer { app.disconnect(eraseLocalData: true) }
        #expect(await app.isSyncing)
        await app.pauseSync()
        #expect(await !app.isSyncing)
        app.resumeSync()
        #expect(await app.isSyncing)
        for yields in 1..<12 {
            let leaving = Task { await app.pauseSync() }
            for _ in 0..<yields { await Task.yield() }
            app.resumeSync()
            await leaving.value
            #expect(await app.isSyncing, "back after \(yields)")
        }
        // Out, in and out again: the last one counts.
        let first = Task { await app.pauseSync() }
        await Task.yield()
        app.resumeSync()
        let last = Task { await app.pauseSync() }
        await first.value; await last.value
        #expect(await !app.isSyncing)
        // Time running out in the background is no reason to stop once it's back on screen.
        let short = Task { await app.sync(within: .milliseconds(30)) }
        await Task.yield()
        app.resumeSync()
        _ = await short.value
        try await Task.sleep(for: .milliseconds(80))
        #expect(await app.isSyncing)
    }

    /// What erasing loses is counted then, pictures and what's still being typed too.
    @Test @MainActor func erasingSaysWhatItLoses() async throws {
        let app = try offline("erase")
        defer { app.disconnect(eraseLocalData: true) }
        let library = try #require(app.library)
        #expect(app.disconnectWarning.hasPrefix("Everything is on the server.") && !app.canSendFirst)
        let id = try #require(library.addNote("Trip"))
        #expect(app.disconnectWarning.hasPrefix("1 change hasn't reached the server. Erasing loses it.") && app.canSendFirst)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }
        _ = try await #require(app.attachments).addImage(picture, to: id)
        #expect(app.disconnectWarning.hasPrefix("2 changes and 1 image or file haven't reached the server. Erasing loses them."))
        #expect(SyncStatus.erasingLoses(changes: 0, files: 1) == "1 image or file hasn't reached the server. Erasing loses it.")
        #expect(SyncStatus.erasingLoses(changes: 0, files: 2) == "2 images and files haven't reached the server. Erasing loses them.")
        let session = try #require(library.noteSession(id))
        session.edit(text: "typed")
        app.saveEdits()
        #expect(app.disconnectWarning.hasPrefix("3 changes and"))
    }

    /// After the server was restored, what it lost isn't counted until it's fetched everything, nor its images until they're checked.
    @Test @MainActor func erasingCantTellWhileTheServerIsPutBack() throws {
        let app = try offline("restored")
        defer { app.disconnect(eraseLocalData: true) }
        let store = try #require(app.library).store
        #expect(app.disconnectWarning.hasPrefix("Everything is on the server.") && !app.canSendFirst)
        try store.rejoin(LostHistory(restore: 10, after: 5))
        #expect(try store.unconfirmedCount() == 0 && store.isRejoining())
        #expect(app.disconnectWarning.hasPrefix("Bureau can’t tell") && app.canSendFirst)
        try store.apply(PullResponse(records: [], cursor: 10, more: false))
        #expect(try !store.isRejoining() && store.needsFileCheck())
        #expect(app.disconnectWarning.hasPrefix("Bureau can’t tell") && app.canSendFirst)
        try store.filesChecked()
        #expect(app.disconnectWarning.hasPrefix("Everything is on the server.") && !app.canSendFirst)
    }

    @Test @MainActor func aNewTokenKeepsThePinnedKey() throws {
        final class Kept: ConnectionKeeping {
            var saved: Connection?
            func load() throws -> Connection? { saved }
            func save(_ c: Connection) throws { saved = c }
            func delete() throws { saved = nil }
        }
        func key(_ byte: UInt8) -> Data { Data([1, 0, 0x20] + Array(repeating: byte, count: 32) + [0, 4, 0, 1, 0, 3]) }
        let kept = Kept(), app = AppModel(keychain: kept)
        func link(_ k: UInt8, _ token: String) -> String {
            Connection(serverURL: URL(string: "http://localhost:9")!, keyConfig: key(k), token: token, deviceName: "test-\(ProcessInfo.processInfo.processIdentifier)").setupLink
        }
        try app.connect(setupLink: link(9, "bud_one"))
        #expect(throws: AppModel.ConnectError.otherKey) { try app.connect(setupLink: link(5, "bud_two")) }
        #expect(kept.saved?.token == "bud_one")
        try app.connect(setupLink: link(9, "bud_three"))
        #expect(kept.saved?.token == "bud_three" && kept.saved?.keyConfig == key(9))
        // Nor is what a table's cells were measured with left in memory.
        NoteGrid().layOut()
        #expect(!NoteGrid.isEmpty)
        app.disconnect(eraseLocalData: true)
        #expect(NoteGrid.isEmpty)
    }

    /// A library that won't open can still be disconnected from, erasing the copy, and an unreadable Keychain never claims it did.
    @Test @MainActor func aLibraryThatWontOpenCanBeErased() throws {
        final class Kept: ConnectionKeeping {
            var saved: Connection?
            var isLocked = false
            func load() throws -> Connection? { if isLocked { throw ConnectionKeychain.Failure.keychain(-25308) } else { saved } }
            func save(_ c: Connection) throws { saved = c }
            func delete() throws { saved = nil }
        }
        let kept = Kept(), connection = Connection(serverURL: URL(string: "http://localhost:9")!, keyConfig: Data([1, 0, 0x20] + Array(repeating: 9, count: 32) + [0, 4, 0, 1, 0, 3]),
                                                   token: "bud_one", deviceName: "broken-\(ProcessInfo.processInfo.processIdentifier)")
        kept.saved = connection
        let url = AppModel.replicaURL(connection)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 8192).write(to: url)
        let app = AppModel(keychain: kept)
        #expect(app.failure != nil && app.connection == nil)
        kept.isLocked = true
        #expect(!app.disconnect(eraseLocalData: true) && !app.disconnectProblem.isEmpty)
        #expect(app.failure != nil && FileManager.default.fileExists(atPath: url.path) && kept.saved != nil)
        kept.isLocked = false
        #expect(app.disconnect(eraseLocalData: true))
        #expect(app.failure == nil && app.library == nil && kept.saved == nil && !FileManager.default.fileExists(atPath: url.path))
    }
}

@MainActor
struct RouteTests {
    let library: Library
    let model: ScreenModel

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = ScreenModel(library: library)
    }

    @Test func aLinkFillsInANewToDoWithoutSavingIt() {
        model.follow(.add(title: "From a page", notes: "https://example.com", list: .inbox))
        #expect(model.shown == .inbox)
        #expect(model.draft?.title == "From a page")
        #expect(library.snapshot.todos.isEmpty)
        // Another doesn't save the first behind my back.
        model.follow(.add(title: "Again", notes: "", list: nil))
        #expect(library.snapshot.todos.isEmpty)
        // One I've changed is mine.
        model.updateDraft { $0.title = "Mine now" }
        model.follow(.add(title: "", notes: "", list: nil))
        #expect(library.snapshot.todos.map(\.title) == ["Mine now"])
    }

    @Test func recordsAndMissingOnes() async throws {
        let project = try #require(library.addProject("Garden", area: nil))
        let todo = try #require(library.addTodo("Dig", at: .project(project)))
        model.follow(.record(project))
        #expect(model.shown == .project(project))
        model.follow(.list(.today))
        model.follow(.record(todo))
        #expect(model.shown == .project(project))
        // Its card opens once the list is up.
        for _ in 0..<100 where model.openTodo == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.openTodo == todo)
        model.follow(.list(.project(UUID())))
        model.follow(.record(UUID()))
        #expect(model.shown == .project(project))
    }
}

@MainActor
struct NewTodoTests {
    let library: Library
    let calendar: Calendar

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        calendar = library.calendar
    }

    private func add(_ line: String) throws -> Todo {
        let id = try NewTodo(line: line, in: library.snapshot, today: library.today, calendar: calendar).add(to: library)
        return try #require(library.snapshot.todo(id))
    }

    @Test func aLineIsReadAsInQuickEntry() throws {
        let project = try #require(library.addProject("Offsite", area: nil))
        let t = try add("Call Priya #Offsite @people !friday tomorrow 6pm")
        let tomorrow = library.today.adding(days: 1)
        #expect(t.title == "Call Priya")
        #expect(t.project == project && t.tags == ["people"] && t.when == tomorrow)
        #expect(t.deadline?.weekday() == 6)
        #expect(t.reminder == tomorrow.date().addingTimeInterval(18 * 3600))
    }

    @Test func listsSetWhen() throws {
        for (list, home) in [(ListID.inbox, ListID.inbox), (.today, .today), (.anytime, .anytime), (.someday, .someday)] {
            let id = try NewTodo(title: "In \(list.token)", list: list).add(to: library)
            #expect(library.list(home).allTodos.contains { $0.id == id })
        }
        // A When of its own says more than the list.
        let id = try NewTodo(title: "Later", list: .today, when: .someday).add(to: library)
        #expect(library.snapshot.todo(id)?.isSomeday == true)
    }

    @Test func aListThatIsGoneIsAnError() {
        #expect(throws: ReplicaFailure.self) { try NewTodo(title: "x", list: .project(UUID())).add(to: library) }
        #expect(library.snapshot.todos.isEmpty)
    }
}

/// What the widgets show, and when it changes by itself.
@MainActor
struct ListGlanceTests {
    let library: Library
    let calendar = Calendar.current
    let nine: Date

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        let nine = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: .now)!
        self.nine = nine
        library.now = { nine }
    }

    private func glance(_ list: ListID = .today, at date: Date, keeping: Date? = nil) -> ListGlance {
        ListGlance(list, name: "Today", in: library.snapshot, at: date, keeping: keeping, calendar: calendar)
    }

    @Test func todayRollsOverAtMidnight() throws {
        library.addTodo("today", at: .today(evening: false))
        library.addTodo("tomorrow", at: .day(library.today.adding(days: 1)))
        #expect(glance(at: nine).items.map(\.title) == ["today"])
        let midnight = library.today.adding(days: 1).date()
        #expect(ListGlance.changes(in: library.snapshot, after: nine).contains(midnight))
        // What's left from today stays, as in the app.
        #expect(Set(glance(at: midnight).items.map(\.title)) == ["today", "tomorrow"])
    }

    @Test func theNextReminderMovesOn() throws {
        for (title, hour) in [("lunch", 12.5), ("review", 10.5)] {
            library.addTodo(title, at: .today(evening: false), fields: ["reminder": .string(nine.addingTimeInterval((hour - 9) * 3600).ISO8601Format())])
        }
        #expect(glance(at: nine).next?.title == "review")
        let changes = ListGlance.changes(in: library.snapshot, after: nine)
        #expect(glance(at: changes[0]).next?.title == "lunch")
        #expect(glance(at: changes[1]).next == nil)
        #expect(changes.count == 4)
    }

    @Test func aCheckedToDoStaysForAMoment() throws {
        let id = try #require(library.addTodo("done", at: .today(evening: false)))
        library.complete(id)
        let kept = glance(at: nine, keeping: nine.addingTimeInterval(-3))
        #expect(kept.items.map(\.isDone) == [true])
        #expect(kept.count == 0)
        #expect(glance(at: nine.addingTimeInterval(3)).items.isEmpty)
    }

    @Test func theBadgeIsSetForTheNextMidnights() throws {
        library.addTodo("today", at: .today(evening: false))
        library.addTodo("inbox", at: .inbox)
        library.addTodo("in two days", at: .day(library.today.adding(days: 2)))
        func badges(_ c: BadgeCount) -> [Int?] {
            Badge.requests(library.snapshot, c, today: library.today, calendar: calendar).map { $0.content.badge?.intValue }
        }
        #expect(badges(.today) == [1, 2, 2])
        #expect(badges(.todayAndInbox) == [2, 3, 3])
        #expect(badges(.none) == [0, 0, 0])
        for r in Badge.requests(library.snapshot, .today, today: library.today, calendar: calendar) {
            #expect(r.content.title.isEmpty && r.content.body.isEmpty && r.content.sound == nil)
        }
    }

    @Test func spotlightHoldsOnlyWhatIsOpen() throws {
        let open = try #require(library.addProject("Open", area: nil)), done = try #require(library.addProject("Done", area: nil))
        let kept = try #require(library.addTodo("kept", at: .project(open)))
        let finished = try #require(library.addTodo("finished", at: .inbox)), gone = try #require(library.addTodo("deleted", at: .inbox))
        library.addTodo("in a done project", at: .project(done))
        library.set(RecordRef(.project, done), ["status": "completed"])
        library.complete(finished)
        library.delete(RecordRef(.todo, gone))
        let (todos, lists) = SpotlightIndex.contents(library.snapshot)
        #expect(todos.map(\.id) == [kept])
        #expect(lists.map(\.id) == [ListID.project(open).token])
    }
}

/// Siri answers whoever is near a locked phone: they may add, and hear nothing of what's here.
@MainActor
@Suite(.serialized)
struct LockedTests {
    final class Host: ReplicaHost {
        let library = Library(store: try! ReplicaStore(path: ":memory:", actor: .user(device: "test"), node: "test"))
        func currentLibrary() -> Library? { library }
        func change<T: Sendable>(_ body: @escaping @MainActor (Library) throws -> T) async throws -> T { try body(library) }
    }

    /// With the app's own put back after.
    private func with(locked: Bool, _ body: (Library) async throws -> Void) async throws {
        let (host, isLocked) = (Replica.host, Replica.isLocked), mine = Host()
        (Replica.host, Replica.isLocked) = (mine, { locked })
        defer { (Replica.host, Replica.isLocked) = (host, isLocked) }
        try await body(mine.library)
    }

    @Test(arguments: [true, false]) func namesAreOnlyForMe(locked: Bool) async throws {
        try await with(locked: locked) { library in
            let area = try #require(library.addArea("Divorce")), secret = try #require(library.addProject("Surprise party", area: area)), day = try #require(library.addProject("Day", area: nil)), id = try #require(library.addTodo("Order cake", at: .today(evening: false)))
            let note = try #require(library.addNote("Guests", body: "x")), own = ListEntity(.project(secret), name: "").id
            func names(_ e: [ListEntity]) -> Bool { e.contains { $0.name == "Surprise party" } }
            #expect(try await names(ListQuery().suggestedEntities()) == !locked)
            #expect(try await names(ListQuery().entities(matching: "party")) == !locked)
            #expect(try await names(CreateNoteIntent.PlaceOptions().results()) == !locked)
            // Said in full, or chosen before, it can still be added to.
            #expect(try await ListQuery().entities(matching: "surprise party").map(\.id) == [own])
            #expect(try await ListQuery().entities(for: [own]).map(\.area) == [locked ? nil : "Divorce"])
            if locked { #expect(try await ListQuery().entities(matching: "day").map(\.id) == [ListEntity(.project(day), name: "").id], "not Today") }
            for find in [{ try await TodoQuery().suggestedEntities().map(\.id) }, { try await TodoQuery().entities(matching: "cake").map(\.id) },
                         { try await TodoQuery().entities(for: [id]).map(\.id) }, { try await NoteQuery().entities(for: [note]).map(\.id) },
                         { try await TodoQuery().entities(matching: [], mode: .and, sortedBy: [], limit: nil).map(\.id) },
                         { try await NoteQuery().suggestedEntities().map(\.id) }, { try await NoteQuery().entities(matching: "guests").map(\.id) }] as [() async throws -> [UUID]] {
                if locked { await #expect(throws: ReplicaFailure.locked) { try await find() } } else { let found = try await find(); #expect([[id], [note]].contains(found)) }
            }
            let intent = AddTodoIntent()
            (intent.text, intent.notes) = ("Buy candles\u{200B} #Surprise party", "a\u{202E}b")
            let made = try #require(try await intent.perform().value)
            #expect(made.list == (locked ? nil : "Surprise party") && library.snapshot.todo(made.id)?.project == secret, "it's added either way")
            #expect(made.title == "Buy candles" && made.notes == "ab")
        }
    }

    @Test func whatAsksWhichOneWaitsForMe() {
        #expect(ShowListIntent.authenticationPolicy == .requiresAuthentication && ShowTodoIntent.authenticationPolicy == .requiresAuthentication && ShowNoteIntent.authenticationPolicy == .requiresAuthentication)
    }
}

struct SharedItemTests {
    @Test func aPage() {
        let item = SharedItem(title: "Offsite venues", url: URL(string: "https://example.com/venues"), text: nil)
        #expect(item == .init(title: "Offsite venues", url: URL(string: "https://example.com/venues"), text: "https://example.com/venues"))
        #expect(item.title == "Offsite venues" && item.notes == "https://example.com/venues")
        #expect(SharedItem(title: "T", url: URL(string: "https://a.b"), text: "picked").notes == "https://a.b\n\npicked")
    }

    @Test func aLinkAlone() {
        let item = SharedItem(title: nil, url: URL(string: "https://example.com/x"), text: nil)
        #expect(item.title == "example.com" && item.notes == "https://example.com/x")
    }

    @Test func textAlone() {
        let short = SharedItem(title: nil, url: nil, text: "Buy milk\nand eggs")
        #expect(short.title == "Buy milk" && short.notes == "and eggs")
        let long = String(repeating: "word ", count: 60)
        let item = SharedItem(title: nil, url: nil, text: long)
        #expect(item.title.hasSuffix("word…") && item.title.count <= 81)
        #expect(item.notes == long.trimmingCharacters(in: .whitespaces))
    }

    @Test func linksThatRunOrReadFilesAreLeftOut() {
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,x"] {
            #expect(SharedItem(title: "T", url: URL(string: bad), text: nil).notes.isEmpty)
        }
        #expect(SharedItem(title: nil, url: URL(string: "obsidian://open?vault=a"), text: nil).title == "obsidian://open?vault=a", "another app's is words")
    }
}

@MainActor
struct LinkDraftTests {
    let library = Library(store: try! ReplicaStore(path: ":memory:", actor: .user(device: "test"), node: "test"))

    @Test func oneLinkCantSaveWhatAnotherFilledIn() {
        let model = ScreenModel(library: library, list: .inbox)
        model.follow(.add(title: "From a page", notes: "", list: nil))
        #expect(model.draft?.title == "From a page")
        model.follow(.list(.today))
        model.follow(.add(title: "Another", notes: "", list: nil))
        model.follow(.add(title: "And another", notes: "", list: nil))
        #expect(library.snapshot.todos.isEmpty)
    }

    @Test func finishingOrChangingItSavesIt() {
        let model = ScreenModel(library: library, list: .inbox)
        // A tap outside it, or on another row, isn't agreeing to it.
        model.follow(.add(title: "Not mine", notes: "", list: nil))
        model.close()
        #expect(model.draft == nil && library.snapshot.todos.isEmpty)
        model.follow(.add(title: "Kept", notes: "", list: nil))
        model.close(confirmed: true)
        model.follow(.add(title: "Changed", notes: "", list: nil))
        model.updateDraft { $0.title = "Changed by me" }
        model.follow(.list(.today))
        #expect(Set(library.snapshot.todos.map(\.title)) == ["Kept", "Changed by me"])
    }

    @Test func sharedLinksAreOnlyOnesToOpen() {
        let bad = SharedItem(title: nil, url: URL(string: "file://evil.example/x"), text: nil)
        #expect(bad.title.isEmpty && bad.notes.isEmpty)
        #expect(SharedItem(title: nil, url: URL(string: "https://example.com/a"), text: nil).title == "example.com")
    }
}
