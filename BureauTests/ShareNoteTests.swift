import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Bureau

/// Notes from the share sheet, Siri and Shortcuts, as the extension makes them: beside the app, on its files.
@MainActor
struct ShareNoteTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "share-\(UUID().uuidString)")
    private var replica: URL { folder.appending(path: "server-phone.sqlite") }

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    private func open() throws -> ReplicaStore { try ReplicaStore(path: replica.path, actor: .user(device: "phone"), node: "phone", shared: true) }

    private func files(_ library: Library) throws -> AttachmentStore {
        try AttachmentStore(library: library, folder: AttachmentStore.folder(beside: replica), transport: nil)
    }

    private func picture(_ name: String = "Beach.jpg") throws -> SharedFile {
        let url = folder.appending(path: name)
        try #require(UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 30)) }.jpegData(compressionQuality: 0.8)).write(to: url)
        return SharedFile(url: url, type: .jpeg)
    }

    private func pdf(_ name: String = "Plan.pdf") throws -> SharedFile {
        let url = folder.appending(path: name)
        try Data("%PDF-1.4".utf8).write(to: url)
        return SharedFile(url: url, type: .pdf)
    }

    @Test func picturesAndFilesGoInANewNoteAndTheAppHasThem() async throws {
        let app = Library(store: try open()), appFiles = try files(app)
        let area = try #require(app.addArea("Home"))
        let store = try open(), theirs = Library(store: store, doneSince: .now)
        let id = try await NewNote(capture: NoteCapture(title: "Venues", url: URL(string: "https://example.com/v")), place: NotePlace(area: area), files: [picture(), pdf()])
            .add(to: theirs, attaching: files(theirs))
        try store.close()
        app.reload()
        appFiles.kick()
        let note = try #require(app.snapshot.note(id)), ids = AttachmentLink.ids(in: note.body)
        #expect(note.title == "Venues" && note.area == area && ids.count == 2)
        #expect(note.body.hasPrefix("[example.com/v](https://example.com/v)\n\n![](bureau://attachment/"))
        #expect(note.body.contains("[Plan.pdf](bureau://attachment/"))
        #expect(try await appFiles.data(for: #require(ids.last)) == Data("%PDF-1.4".utf8))
        #expect(try Set(files(app).isSending ? ids : []) == Set(ids), "still to be sent, by the app")
    }

    @Test func addingToANoteKeepsWhatIsThere() async throws {
        let store = try open(), id = try #require(Library(store: store).addNote("Trip", body: "Pack."))
        let theirs = Library(store: store, doneSince: .now)
        try await NewNote(capture: NoteCapture(text: "Boots"), target: id, files: [picture()]).add(to: theirs, attaching: files(theirs))
        let body = try #require(Library(store: store).snapshot.note(id)?.body)
        #expect(body.hasPrefix("Pack.\n\nBoots\n\n![](bureau://attachment/"))
    }

    @Test func aFileThatCantBeAddedLeavesNothingBehind() async throws {
        let store = try open(), library = Library(store: store), kept = try #require(library.addNote("Trip", body: "Pack."))
        let huge = folder.appending(path: "Film.mov")
        FileManager.default.createFile(atPath: huge.path, contents: nil)
        try FileHandle(forWritingTo: huge).truncate(atOffset: UInt64(Blob.maxPlainBytes) + 1)
        let both = [try picture(), SharedFile(url: huge, type: .movie)]
        for target in [nil, kept] {
            await #expect(throws: AttachmentStore.Failure.tooLarge) {
                try await NewNote(capture: NoteCapture(text: "Film"), target: target, files: both).add(to: library, attaching: files(library))
            }
        }
        #expect(library.snapshot.notes.map(\.id) == [kept] && library.snapshot.note(kept)?.body == "Pack.")
        // One that turns out unreadable, after the picture is in.
        let gone = SharedFile(url: folder.appending(path: "Gone.pdf"), type: .pdf)
        await #expect(throws: (any Error).self) {
            try await NewNote(capture: NoteCapture(text: "Film"), files: [picture(), gone]).add(to: library, attaching: files(library))
        }
        #expect(library.snapshot.notes.map(\.id) == [kept] && library.trashCount == 0, "nor in the Trash")
        #expect(try store.records(.attachment, includeDeleted: false).isEmpty && library.lastError == nil, "nor the picture's record")
    }

    @Test func aNoteOrPlaceThatIsGoneIsSaid() throws {
        let library = Library(store: try open())
        #expect(throws: ReplicaFailure.notFound) { try NewNote(capture: NoteCapture(text: "x"), target: UUID()).add(to: library) }
        #expect(throws: ReplicaFailure.notFound) { try NewNote(capture: NoteCapture(text: "x"), place: NotePlace(project: UUID())).add(to: library) }
        #expect(library.snapshot.notes.isEmpty)
    }

    // MARK: What other apps hand over

    private func input(_ providers: [NSItemProvider], text: String? = nil) async -> SharedInput {
        let item = NSExtensionItem()
        item.attachments = providers
        if let text { item.attributedContentText = NSAttributedString(string: text) }
        return await SharedInput([item], folder: folder.appending(path: "in"))
    }

    @Test func aPhotoAFileAndAScreenshot() async throws {
        let photo = try #require(NSItemProvider(contentsOf: picture().url)), plan = try #require(NSItemProvider(contentsOf: pdf().url))
        photo.suggestedName = "../IMG_1"
        let shot = NSItemProvider(item: UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }, typeIdentifier: UTType.png.identifier)
        let got = await input([photo, plan, shot])
        #expect(got.files.map(\.isImage) == [true, false, true] && got.url == nil && got.text == nil)
        #expect(got.files.map { $0.url.pathExtension } == ["jpeg", "pdf", "png"] || got.files.map { $0.url.pathExtension } == ["jpg", "pdf", "png"])
        #expect(got.files.allSatisfy { $0.url.standardizedFileURL.path.hasPrefix(got.folder.standardizedFileURL.path) && FileManager.default.fileExists(atPath: $0.url.path) }, "a name never leads out of the folder")
    }

    @Test func aLinkAndWordsAreNoFiles() async {
        let got = await input([NSItemProvider(object: URL(string: "https://example.com/a")! as NSURL)], text: "A page")
        #expect(got.files.isEmpty && got.url?.absoluteString == "https://example.com/a" && got.title == "A page")
        let words = await input([NSItemProvider(object: "Milk\neggs" as NSString)])
        #expect(words.files.isEmpty && words.text == "Milk\neggs")
    }

    @Test func noLinkMakesANote() {
        #expect(AppLink(URL(string: "bureau://new-note")!) == nil && AppLink(URL(string: "bureau://new-note?title=x&text=y")!) == nil)
    }
}
