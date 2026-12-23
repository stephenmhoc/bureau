import BureauCore
import BureauEngine
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import BureauKit
@testable import BureauPublish

@MainActor
struct NoteExportTests {
    private let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    @Test func aPageHasItsOwnImagesAndNoOneElses() async throws {
        let store = try AttachmentStore(library: library, folder: folder, transport: nil), id = try #require(library.addNote("Boat <b>&</b>"))
        let mine = try await store.addImage(png, to: id, alt: "Mine").markdown
        let file = try await store.addFile(Data("x".utf8), name: "costs.pdf", mime: "application/pdf", to: id).markdown
        let gone = AttachmentLink.markdown(UUID(), alt: "Gone")
        try library.store.editNote(RecordRef(.note, id), body: "\(mine)\n\n\(file)\n\n\(gone)\n\n![theirs](https://example.com/t.gif)\n\n![](file:///etc/passwd) <img src=https://example.com/t.gif> <script>x</script> [note](bureau://note/1)\n", seen: ""); library.reload()
        let page = await NoteExport.page(try #require(library.snapshot.note(id)), files: store)
        #expect(page.missing == 1)
        #expect(page.html.contains("<img src=\"data:image/png;base64,"))
        #expect(page.html.components(separatedBy: "<img ").count == 2)
        #expect(page.html.contains("<h1 class=\"title\">Boat &lt;b&gt;&amp;&lt;/b&gt;</h1>"))
        #expect(page.html.contains("<p>costs.pdf</p>") && page.html.contains("[Gone: not available]"))
        #expect(page.html.contains("<a href=\"https://example.com/t.gif\">theirs</a>"))
        #expect(!["bureau://", "file://", "<script", "src=\"https"].contains(where: page.html.contains))
        #expect(page.html.contains("default-src 'none'; img-src data:;"))
    }

    /// As a copy gives it, but with the images, also one in a table.
    @Test func formattedTextHasTheNotesImages() async throws {
        let store = try AttachmentStore(library: library, folder: folder, transport: nil), id = try #require(library.addNote("Boat"))
        let mine = try await store.addImage(png, to: id, alt: "Mine").markdown
        try library.store.editNote(RecordRef(.note, id), body: "| a |\n|---|\n| \(mine) |\n\n- [x] **done**\n\n![theirs](https://example.com/t.gif) <img src=https://example.com/t.gif>\n", seen: ""); library.reload()
        let html = await NoteExport.text(try #require(library.snapshot.note(id)), files: store).html
        #expect(html.contains("<td><img src=\"data:image/png;base64,") && html.contains("<h1>Boat</h1>") && html.contains("\u{2611} <b>done</b>"))
        #expect(html.components(separatedBy: "<img ").count == 2)
    }

    @Test func markdownComesWithItsFiles() async throws {
        let store = try AttachmentStore(library: library, folder: folder, transport: nil), id = try #require(library.addNote("Boat"))
        let a = try await store.addImage(png, to: id, alt: "The hall"), b = try await store.addFile(Data("x".utf8), name: "x", mime: "application/pdf", to: id)
        try library.store.editNote(RecordRef(.note, id), body: "\(a.markdown)\n[The hall](\(AttachmentLink.url(b.attachment.id).uppercased()))\n", seen: ""); library.reload()
        let out = await NoteExport.markdown(try #require(library.snapshot.note(id)), files: store)
        #expect(out.files.map(\.path) == ["Attachments/The hall.png", "Attachments/The hall.pdf"])
        #expect(out.text == "# Boat\n\n![The hall](Attachments/The%20hall.png)\n[The hall](Attachments/The%20hall.pdf)\n")
        #expect(out.missing == 0 && out.files[1].data == Data("x".utf8))
        let without = await NoteExport.markdown(try #require(library.snapshot.note(id)), files: nil)
        #expect(without.missing == 2 && without.files.isEmpty)
    }

    @Test(arguments: [("../../etc/passwd", "etc passwd"), (".hidden", "hidden"), ("a:b\nc", "a b c"), ("  ", "Note"), ("...", "Note"), ("gpj.\u{202E}exe", "gpj.exe"), ("Café 1/2", "Café 1 2")])
    func aFileNameStaysInItsFolder(title: String, name: String) { #expect(NoteExport.fileName(title) == name) }

    /// The words of a link are anyone's, and mustn't make a file one that runs.
    @Test(arguments: [("notes.command", "text/plain", "notes.command.txt"), ("a.sh", "text/plain", "a.sh.txt"), ("a.txt", "text/plain", "a.txt"), ("a.JPEG", "image/jpeg", "a.JPEG"),
                      ("a.command", "application/octet-stream", "a.command.data"), ("a.html", "application/octet-stream", "a.html.data"), ("a.webloc", "no/such", "a.webloc.data"),
                      ("plan.sketchy", "application/octet-stream", "plan.sketchy")])
    func aFilesEndingIsWhatItIs(words: String, mime: String, name: String) async throws {
        let store = try AttachmentStore(library: library, folder: folder, transport: nil), id = try #require(library.addNote("Boat"))
        let a = try await store.addFile(Data("x".utf8), name: "x", mime: mime, to: id).attachment
        #expect(NoteExport.fileName(words, for: a) == name)
    }

    @Test func aLongNameFitsOnADisk() {
        #expect(NoteExport.fileName(String(repeating: "👩‍👩‍👧", count: 200)).utf8.count <= 180)
        var taken: Set<String> = []
        #expect(["a.png", "A.png", "a.png"].map { NoteExport.unused($0, &taken) } == ["a.png", "A 2.png", "a 3.png"])
    }
}
