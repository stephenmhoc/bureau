import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// Folders of notes, in areas, projects and each other.
@MainActor
struct FolderTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "test"), node: "test"))
    let undo = UndoManager()
    let work: UUID, home: UUID, project: UUID
    private var s: LibrarySnapshot { library.snapshot }

    init() throws {
        undo.groupsByEvent = false
        work = try #require(library.addArea("Work"))
        home = try #require(library.addArea("Home"))
        project = try #require(library.addProject("Launch", area: work))
    }

    private func folder(_ title: String, in place: NotePlace) throws -> UUID { try #require(library.addFolder(title, in: place)) }
    private func note(_ title: String, in place: NotePlace) throws -> UUID { try #require(library.addNote(title, in: place)) }
    private func titles(_ list: ListID) -> Set<String> { Set(s.notes(in: list).map(\.title)) }
    private func once(_ change: () -> Void) { undo.beginUndoGrouping(); change(); undo.endUndoGrouping() }

    @Test func whatsInAFolderIsWhereverTheFolderIs() throws {
        let clients = try folder("Clients", in: NotePlace(area: work)), acme = try folder("Acme", in: NotePlace(folder: clients))
        let brief = try note("Brief", in: NotePlace(folder: acme)), loose = try note("Loose", in: NotePlace(area: work))
        let inAcme = try #require(s.note(brief))
        #expect(s.areaID(of: inAcme) == work && !inAcme.inInbox)
        // The area shows its folders, and only the notes in none of them; its counts, tags and searches take in all.
        #expect(s.folders(in: .area(work)).map(\.id) == [clients] && s.folders(in: .areaNotes(work)).map(\.id) == [clients])
        #expect(s.looseNotes(in: .areaNotes(work)).map(\.id) == [loose] && s.notesUnderTodos(in: .area(work)).flatMap(\.notes).map(\.id) == [loose])
        #expect(titles(.areaNotes(work)) == ["Brief", "Loose"] && titles(.area(work)) == ["Brief", "Loose"])
        #expect(s.folders(in: .folder(clients)).map(\.id) == [acme] && s.looseNotes(in: .folder(clients)).isEmpty && titles(.folder(clients)) == ["Brief"])
        library.setTags(brief, ["x"])
        #expect(library.noteTags(in: .areaNotes(work)) == ["x"] && library.noteSections(in: .areaNotes(work), tag: "x").flatMap(\.notes).map(\.id) == [brief])
        #expect(library.noteSections(in: .areaNotes(work)).flatMap(\.notes).map(\.id) == [loose])

        // One change moves it with everything in it.
        once { library.moveFolder(clients, to: NotePlace(area: home), undo: undo) }
        #expect(titles(.areaNotes(home)) == ["Brief"] && titles(.areaNotes(work)) == ["Loose"])
        undo.undo()
        #expect(titles(.areaNotes(home)).isEmpty)
        library.moveFolder(acme, to: NotePlace(project: project))
        #expect(titles(.project(project)) == ["Brief"] && titles(.areaNotes(work)) == ["Brief", "Loose"] && s.folders(in: .project(project)).map(\.id) == [acme])
        #expect(s.folders(in: .area(work)).map(\.id) == [clients])
        // A to-do about it goes where it is, as near as to-dos go.
        let moved = try #require(s.note(brief))
        #expect(s.todoPlace(beside: moved) == .project(project))
        library.moveNotes([brief], to: NotePlace())
        #expect(s.notes(in: .inbox).map(\.id) == [brief] && s.note(brief)?.folder == nil)
    }

    @Test func aFolderNeverGoesIntoItself() throws {
        let a = try folder("A", in: NotePlace(area: work)), b = try folder("B", in: NotePlace(folder: a)), c = try folder("C", in: NotePlace(folder: b))
        for into in [a, b, c] {
            #expect(!s.canMove(folder: a, to: NotePlace(folder: into)))
            library.moveFolder(a, to: NotePlace(folder: into))
        }
        #expect(s.path(of: c).map(\.id) == [a, b, c])
        var at = c
        for n in 4...Schema.maxFolderDepth { at = try folder("\(n)", in: NotePlace(folder: at)) }
        let beside = try folder("too deep", in: NotePlace(folder: at)), other = try folder("Other", in: NotePlace(area: work))
        #expect(s.path(of: beside).count == Schema.maxFolderDepth, "it goes beside the deepest")
        #expect(!s.canMove(folder: a, to: NotePlace(folder: other)))
    }

    @Test func deletingAFolderTakesWhatsInItAndAllComesBack() throws {
        let a = try folder("Recipes", in: NotePlace(area: home)), b = try folder("Bread", in: NotePlace(folder: a))
        let rye = try note("Rye", in: NotePlace(folder: b)), soup = try note("Soup", in: NotePlace(folder: a))
        let question = try #require(library.questionBeforeDeleting(RecordRef(.folder, a)))
        #expect(question.title == "Delete “Recipes”?" && question.message.hasPrefix("1 folder and 2 notes go"))
        library.deleteList(RecordRef(.folder, a))
        #expect(s.folders.isEmpty && s.notes.isEmpty && library.trashItems().map(\.id) == [a] && Set(library.trashItems()[0].inside.map(\.id)) == [b, rye, soup] && library.trashCount == 4)
        #expect(library.trashItems()[0].insideText == "1 folder and 2 notes")
        library.putBack([a])
        #expect(s.path(of: s.note(rye)?.folder).map(\.id) == [a, b] && s.note(soup)?.folder == a && library.trashCount == 0)

        // With its area, and with a project.
        library.moveFolder(b, to: NotePlace(project: project))
        #expect(library.questionBeforeDeleting(RecordRef(.project, project))?.message.hasPrefix("1 folder and 1 note go") == true)
        for ref in [RecordRef(.area, home), RecordRef(.area, work)] {
            library.deleteList(ref)
            #expect(s.folder(ref.id == home ? a : b) == nil && s.note(ref.id == home ? soup : rye) == nil)
            library.putBack([ref.id])
            #expect(titles(.areaNotes(ref.id)) == [ref.id == home ? "Soup" : "Rye"])
        }
        #expect(s.folder(b)?.project == project && s.folder(a)?.area == home)
    }

    @Test func keepingWhatsInAFolderMovesItOneUp() throws {
        let a = try folder("A", in: NotePlace(area: work)), b = try folder("B", in: NotePlace(folder: a)), n = try note("N", in: NotePlace(folder: a)), m = try note("M", in: NotePlace(folder: b))
        once { library.deleteList(RecordRef(.folder, a), keepingContents: true, undo: undo) }
        #expect(s.folder(a) == nil && s.folder(b)?.area == work && s.note(n)?.area == work && s.note(m)?.folder == b)
        undo.undo()
        #expect(s.folder(b)?.folder == a && s.note(n)?.folder == a)
        // An area's folders stay, on their own, with their notes.
        library.deleteList(RecordRef(.area, work), keepingContents: true)
        #expect(s.folders(in: NotePlace()).map(\.id) == [a] && s.note(n)?.folder == a && s.notes(in: .inbox).isEmpty)
    }

    /// Its home went on another device, or is still in the Trash.
    @Test func nothingIsLostWhenAFoldersPlaceGoes() throws {
        let a = try folder("A", in: NotePlace(area: work)), b = try folder("B", in: NotePlace(folder: a)), n = try note("N", in: NotePlace(folder: b))
        library.delete(RecordRef(.area, work))
        #expect(s.folders(in: NotePlace()).map(\.id) == [a] && s.note(n)?.folder == b)
        library.delete(RecordRef(.folder, a))
        #expect(s.folders(in: NotePlace()).map(\.id) == [b])
        library.delete(RecordRef(.folder, b))
        #expect(s.notes(in: .inbox).map(\.id) == [n])
        for ref in [RecordRef(.area, work), RecordRef(.folder, a), RecordRef(.folder, b)] { library.putBack([ref.id]) }
        #expect(s.path(of: s.note(n)?.folder).map(\.id) == [a, b] && titles(.areaNotes(work)) == ["N"])
    }

    @Test func leavingADeletedFolderGoesToWhatItWasIn() throws {
        let a = try folder("A", in: NotePlace(area: work)), b = try folder("B", in: NotePlace(folder: a))
        let session = ListSession(library: library, list: .folder(b))
        session.deleteList(RecordRef(.folder, b))
        #expect(session.list == .folder(a))
        session.deleteList(RecordRef(.folder, a))
        #expect(session.list == .area(work))
    }

    @Test func twoDevicesMovingFoldersIntoEachOtherLeaveOneOfThem() async throws {
        let server = try ServerStore(), mac = try SyncDevice("mac", server: server), phone = try SyncDevice("phone", server: server)
        let here = Library(store: mac.store), there = Library(store: phone.store)
        let a = try #require(here.addFolder("A", in: NotePlace())), b = try #require(here.addFolder("B", in: NotePlace()))
        await mac.engine.syncNow(); await phone.engine.syncNow()
        here.reload(); there.reload()
        here.moveFolder(a, to: NotePlace(folder: b))
        there.moveFolder(b, to: NotePlace(folder: a))
        for d in [mac, phone, mac] { await d.engine.syncNow() }
        here.reload(); there.reload()
        #expect(here.snapshot == there.snapshot)
        #expect(here.snapshot.folder(a)?.folder == b && here.snapshot.folder(b)?.folder == nil)
    }

    /// Before the server has said which of two moves goes.
    @Test func aCircleOfFoldersStillShows() throws {
        let a = try folder("A", in: NotePlace(area: work)), b = try folder("B", in: NotePlace(folder: a)), n = try note("N", in: NotePlace(folder: b))
        try library.store.perform(.set(["area": .null, "folder": .ref(b)]), on: RecordRef(.folder, a))
        library.reload()
        let inside = try #require(s.note(n))
        #expect(s.folderTree(in: NotePlace()).count == 2 && inside.folder == b && s.areaID(of: inside) == nil)
    }
}
