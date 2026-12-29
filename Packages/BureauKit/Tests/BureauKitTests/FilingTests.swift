import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// Where to-dos and notes are: the Inbox, an area or a project, by one rule for both.
@MainActor
struct FilingTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "test"), node: "test"))
    let undo = UndoManager()
    private var s: LibrarySnapshot { library.snapshot }
    private var inbox: [UUID] { library.list(.inbox).allTodos.map(\.id) }

    private func limit(to scope: Scope) throws {
        try library.store.apply(PullResponse(records: [], hidden: [], cursor: 1, more: false, scope: scope))
        library.reload()
    }

    // MARK: Notes

    @Test func aNoteInNoListIsInTheInbox() throws {
        let area = try #require(library.addArea("Work")), project = try #require(library.addProject("Plan", area: area))
        let note = try #require(library.addNote("Idea")), todo = try #require(library.addTodo("Buy milk", at: .inbox))
        #expect(s.notes(in: .inbox).map(\.id) == [note] && library.badge(.inbox) == 2)
        library.moveNotes([note], to: NotePlace(area: area), undo: undo)
        #expect(s.notes(in: .inbox).isEmpty && s.notes(in: .area(area)).map(\.id) == [note] && library.badge(.inbox) == 1)
        undo.undo()
        #expect(s.notes(in: .inbox).map(\.id) == [note])
        library.moveNotes([note], to: NotePlace(project: project))
        #expect(s.notes(in: .area(area)).isEmpty && s.notes(in: .areaNotes(area)).map(\.id) == [note])
        library.moveNotes([note], to: NotePlace(.inbox))
        #expect(s.notes(in: .inbox).map(\.id) == [note] && inbox == [todo])
        // The journal and the note I leave Nightly are never waiting to be filed.
        try library.store.perform(.create(["kind": "journal", "title": "Night"]), on: RecordRef(.note, .v7()))
        library.leaveNightlyNote("Look at the garden")
        library.reload()
        #expect(s.notes(in: .inbox).map(\.id) == [note])
    }

    @Test func whatAgentsWriteIsApartInTheInbox() throws {
        let store = library.store, mine = try #require(library.addNote("Mine")), theirs = UUID.v7()
        #expect(s.notesUnderTodos(in: .inbox).map(\.id) == ["notes"])
        let agent = try ReplicaStore(actor: .agent(agent: "scout", session: "s"), node: "scout"), ref = RecordRef(.note, theirs)
        try agent.perform(.create(["kind": "note", "title": "Theirs"]), on: ref)
        let made = try #require(try agent.record(ref))
        try store.apply(PullResponse(records: [made], hidden: [], cursor: 1, more: false))
        library.reload()
        let sections = s.notesUnderTodos(in: .inbox)
        #expect(sections.map(\.id) == ["notes", "agents"] && sections.map { $0.notes.map(\.id) } == [[mine], [theirs]])
    }

    // MARK: The default area

    @Test func aDateTakesATodoFromTheInboxToTheDefaultArea() throws {
        let home = try #require(library.addArea("Personal")), work = try #require(library.addArea("Work"))
        let old = try #require(library.addTodo("Old", at: .area(work)))
        #expect(library.defaultArea == home && library.chosenDefaultArea == nil)
        #expect(library.setDefaultArea(work) && library.defaultArea == work)
        let todo = try #require(library.addTodo("Buy milk", at: .inbox))
        library.setDeadline(todo, library.today)
        #expect(inbox == [todo], "a deadline isn't a day to do it")
        library.setWhen([todo], .day(library.today), undo: undo)
        #expect(inbox.isEmpty && library.list(.area(work)).allTodos.map(\.id) == [old, todo] && library.list(.today).allTodos.map(\.id) == [todo])
        undo.undo()
        #expect(inbox == [todo] && s.todo(todo)?.when == nil)
        // However it gets one.
        library.move([todo], to: .day(library.today.adding(days: 3)))
        #expect(s.todo(todo)?.area == work)
        for id in [library.addTodo("a", at: .today(evening: false)), library.addTodo("b", at: .inbox, fields: ["when": .string(library.today.description)]),
                   library.addTodo("c", at: .anytime)] { #expect(s.todo(try #require(id))?.area == work) }
        // One that has a list stays there.
        let mine = try #require(library.addTodo("d", at: .area(home)))
        library.setWhen([mine], .day(library.today))
        #expect(s.todo(mine)?.area == home)
        library.setWhen([mine], nil)
        #expect(s.todo(mine)?.area == home && inbox.isEmpty)
    }

    @Test func movingBackToTheInboxKeepsTheDate() throws {
        let home = try #require(library.addArea("Personal")), todo = try #require(library.addTodo("Call", at: .area(home)))
        library.setWhen([todo], .day(library.today), at: TimeOfDay(hour: 23, minute: 0))
        library.move([todo], to: .inbox)
        let t = try #require(s.todo(todo))
        #expect(t.inInbox && t.when == library.today && t.reminder != nil)
        // In both, so it's never in no list.
        #expect(inbox == [todo] && library.list(.today).allTodos.map(\.id) == [todo])
    }

    @Test func withNoAreaADatedTodoStaysInTheInbox() throws {
        let todo = try #require(library.addTodo("Buy milk", at: .today(evening: false)))
        #expect(inbox == [todo] && library.list(.today).allTodos.map(\.id) == [todo])
        // What an older app took out of the Inbox without a list is there too.
        let old = RecordRef(.todo, .v7())
        try library.store.perform(.create(["title": "Learn the piano", "state": "open", "when": "anytime"]), on: old)
        library.reload()
        #expect(Set(inbox) == [todo, old.id])
    }

    @Test func aChosenAreaThatsGoneGivesWayToTheFirst() throws {
        let home = try #require(library.addArea("Personal")), work = try #require(library.addArea("Work"))
        library.setDefaultArea(work)
        library.deleteList(RecordRef(.area, work))
        #expect(library.defaultArea == home && library.chosenDefaultArea == nil)
        library.putBack([work])
        #expect(library.defaultArea == work)
    }

    @Test func acceptingASuggestionWithADateFilesIt() throws {
        let home = try #require(library.addArea("Personal"))
        func suggest(_ f: Fields) throws -> UUID {
            let ref = RecordRef(.todo, .v7())
            try library.store.perform(.create(f.merging(["title": "Water the plants", "state": "suggested"]) { $1 }), on: ref)
            library.reload()
            return ref.id
        }
        let dated = try suggest(["when": .string(library.today.description)]), undated = try suggest([:])
        library.accept(dated)
        library.accept(undated)
        #expect(s.todo(dated)?.area == home && inbox == [undated])
    }

    // MARK: A device with some of the areas

    @Test func aLimitedDeviceHasNoInbox() throws {
        let home = try #require(library.addArea("Personal")), work = try #require(library.addArea("Work"))
        library.setDefaultArea(home)
        #expect(library.syncsInbox)
        try limit(to: Scope(everything: false, areas: [work], projects: [], journal: false, unfiled: false))
        #expect(!library.syncsInbox && library.defaultArea == work)
        let todo = try #require(library.addTodo("a", at: .today(evening: false))), note = try #require(library.addNote("n"))
        #expect(s.todo(todo)?.area == work && s.note(note)?.area == work)
        try limit(to: Scope(everything: false, areas: [work], projects: [], journal: false, unfiled: true))
        #expect(library.syncsInbox)
    }

    /// A device with no Inbox shows it all the same while something there has lost its list, or it would be nowhere.
    @Test func whatLostItsListIsStillSeenOnALimitedDevice() throws {
        let work = try #require(library.addArea("Work")), plan = try #require(library.addProject("Plan", area: work)), todo = try #require(library.addTodo("a", at: .project(plan)))
        try limit(to: Scope(everything: false, areas: [work], projects: [], journal: false, unfiled: false))
        #expect(!library.hasInbox)
        try library.store.perform(.delete, on: RecordRef(.project, plan))
        library.reload()
        #expect(library.hasInbox && !library.syncsInbox && library.list(.inbox).allTodos.map(\.id) == [todo])
        library.move([todo], to: .area(work))
        #expect(!library.hasInbox)
    }

    @Test func oneMadeBesideAnotherInAnytimeStaysThere() throws {
        let work = try #require(library.addArea("Work")), a = try #require(library.addTodo("a", at: .today(evening: false)))
        library.move([a], to: .inbox)
        let session = ListSession(library: library, list: .anytime), place = session.placement(beside: try #require(s.todo(a)))
        let b = try #require(library.addTodo("b", at: place.placement))
        #expect(s.todo(b)?.area == work && Set(session.content.allTodos.map(\.id)) == [a, b])
    }

    // MARK: An area's lists

    @Test func anAreasListsHaveWhatsInItsProjects() throws {
        let work = try #require(library.addArea("Work")), home = try #require(library.addArea("Personal")), plan = try #require(library.addProject("Plan", area: work))
        let own = try #require(library.addTodo("own", at: .area(work))), inside = try #require(library.addTodo("inside", at: .project(plan)))
        _ = library.addTodo("elsewhere", at: .area(home))
        let list = library.list(.areaTodos(work))
        #expect(list.sections.map(\.kind) == [.plain, .project(plan)] && list.allTodos.map(\.id) == [own, inside])
        #expect(library.list(.area(work)).allTodos.map(\.id) == [own])

        let note = try #require(library.addNote("note", in: NotePlace(area: work))), post = try #require(library.addNote("post", in: NotePlace(project: plan), isPost: true))
        #expect(Set(s.notes(in: .areaNotes(work)).map(\.id)) == [note, post] && s.notes(in: .areaBlog(work)).map(\.id) == [post])
        library.setPost([note], true, undo: undo)
        #expect(s.noteCount(in: .areaBlog(work)) == 2 && !s.hasNotes(in: .areaBlog(home)))
        undo.undo()
        library.setPost([post], false)
        #expect(!s.hasNotes(in: .areaBlog(work)))
        // One that's out there is a post, marked or not.
        library.set(RecordRef(.note, note), [Schema.published: .array([Publication(site: "ghost:https://blog.example.com", post: "1", status: .draft, at: Date()).value])])
        #expect(s.notes(in: .areaBlog(work)).map(\.id) == [note])
    }

    @Test func aDropAmongAnAreasOwnTakesATodoOutOfItsProject() throws {
        let work = try #require(library.addArea("Work")), plan = try #require(library.addProject("Plan", area: work))
        let own = try #require(library.addTodo("own", at: .area(work))), inside = try #require(library.addTodo("inside", at: .project(plan)))
        let session = ListSession(library: library, list: .areaTodos(work))
        #expect(session.drop([inside], into: .plain, at: 0))
        #expect(s.todo(inside)?.project == nil && library.list(.area(work)).allTodos.map(\.id) == [inside, own])
        #expect(session.drop([own], into: .project(plan), at: nil) == false, "an empty project has no section to drop in")
        #expect(session.defaultPlacement?.placement == .area(work))
    }

    /// They're shown in the order of the project's headings, so one goes under the heading it's dropped in.
    @Test func aDropAmongAProjectsGoesUnderTheirHeading() throws {
        let work = try #require(library.addArea("Work")), plan = try #require(library.addProject("Plan", area: work)), later = try #require(library.addHeading("Later", project: plan))
        let own = try #require(library.addTodo("own", at: .area(work))), top = try #require(library.addTodo("top", at: .project(plan)))
        let a = try #require(library.addTodo("a", at: .project(plan, heading: later))), b = try #require(library.addTodo("b", at: .project(plan, heading: later)))
        let session = ListSession(library: library, list: .areaTodos(work))
        #expect(session.drop([own], into: .project(plan), at: 2))
        #expect(library.list(.areaTodos(work)).allTodos.map(\.id) == [top, a, own, b] && s.todo(own)?.heading == later)
    }

    @Test func deletingAnAreaCanKeepWhatsInIt() throws {
        let work = try #require(library.addArea("Work")), plan = try #require(library.addProject("Plan", area: work))
        let own = try #require(library.addTodo("own", at: .area(work))), inside = try #require(library.addTodo("inside", at: .project(plan)))
        let note = try #require(library.addNote("note", in: NotePlace(area: work)))
        library.deleteList(RecordRef(.area, work), keepingContents: true, undo: undo)
        #expect(s.areas.isEmpty && inbox == [own] && s.notes(in: .inbox).map(\.id) == [note] && s.project(plan)?.area == nil && s.todo(inside)?.project == plan)
        #expect(library.trashCount == 1)
        undo.undo()
        #expect(s.todo(own)?.area == work && s.note(note)?.area == work && s.project(plan)?.area == work && library.trashCount == 0)
    }

    // MARK: What were folders of notes

    @Test func foldersBecomeAreasAndEmptyOnesGo() throws {
        let area = try #require(library.addArea("Work")), full = RecordRef(.area, .v7()), empty = RecordRef(.area, .v7()), new = RecordRef(.area, .v7())
        try library.store.perform(.create(["title": "Travel", "holds": "notes"]), on: new)
        try library.store.perform(.create(["title": "Recipes", "holds": "notes"]), on: full)
        try library.store.perform(.create(["title": "Work", "holds": "notes"]), on: empty)
        library.reload()
        let note = try #require(library.addNote("Bread", in: NotePlace(area: full.id)))
        #expect(library.defaultArea == area)
        library.retireFolders()
        #expect(s.areas.count == 4, "not before everything has come from the server")
        try limit(to: .all)
        library.retireFolders()
        #expect(Set(s.areas.map(\.id)) == [area, full.id, new.id], "only one that would show twice goes")
        #expect( s.notes(in: .area(full.id)).map(\.id) == [note])
        // Cleared, so that an older app shows its to-dos too.
        #expect(try library.store.record(full)?.fields["holds"] ?? .null == .null)
        library.putBack([empty.id])
        #expect(s.areas.count == 4)
        library.retireFolders()
        #expect(s.areas.count == 4, "one put back is an area like any other")
    }

    @Test func onlyADeviceWithEverythingRetiresFolders() throws {
        let folder = RecordRef(.area, .v7())
        try library.store.perform(.create(["title": "Recipes", "holds": "notes"]), on: folder)
        try limit(to: Scope(everything: false, areas: [folder.id], projects: [], journal: false, unfiled: false))
        library.retireFolders()
        #expect(s.areas.map(\.id) == [folder.id])
        let note = try #require(library.addNote("Bread"))
        #expect(s.note(note)?.area == folder.id)
    }

    @Test func aNoteWhoseAreaWentElsewhereIsInTheInbox() throws {
        let area = try #require(library.addArea("Work")), note = try #require(library.addNote("Bread", in: NotePlace(area: area)))
        library.deleteList(RecordRef(.area, area))
        #expect(s.notes.isEmpty)
        library.restore(RecordRef(.note, note))
        #expect(s.notes(in: .inbox).map(\.id) == [note])
    }
}
