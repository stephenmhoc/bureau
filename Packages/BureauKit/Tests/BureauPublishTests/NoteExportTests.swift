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

    /// Not as a link, typed as text or code, or in the title, and not one that holds a key.
    @Test func nothingSentOutHasBureausOwnAddresses() async throws {
        let store = try AttachmentStore(library: library, folder: folder, transport: nil), other = UUID(), url = RecordLink.url(other), id = try #require(library.addNote("Boat \(url)"))
        let mine = try await store.addImage(png, to: id, alt: "Mine").markdown
        let body = "\(mine)\n\nSee [the plan](\(url)) or \(url) now, \(url.uppercased()). <\(url)> `\(url)` [new](bureau://add?title=x) [r][1]\n\n- \(url)\n\n| a |\n|---|\n| \(url) |\n\n```\n\(url)\n```\n\nbureau://connect?u=https://a.example&k=secret&t=token\n\(AttachmentLink.url(UUID())) \(AttachmentLink.markdown(UUID(), alt: "Gone"))\n\n[1]: \(url)\n"
        try library.store.editNote(RecordRef(.note, id), body: body, seen: ""); library.reload()
        let note = try #require(library.snapshot.note(id)), markdown = await NoteExport.markdown(note, files: store)
        let copied = RichText(markdown: body).html() + MarkdownEditing.formatted(body, NSRange(location: 0, length: body.utf16.count))
        for out in [await NoteExport.page(note, files: store).html, await NoteExport.text(note, files: store).html, markdown.text, copied] {
            #expect(!["bureau://", other.uuidString, "secret", "token"].contains { out.range(of: $0, options: .caseInsensitive) != nil }, "\(out.suffix(900))")
            #expect(out.contains("See the plan or now, ."))
        }
        #expect(markdown.text.contains("![Mine](Attachments/Mine.png)") && markdown.files.count == 1)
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
                      ("a\u{202E}fdp.command", "text/plain", "afdp.command.txt"), ("../a/b", "application/pdf", "a b.pdf"), ("Trip.PDF", "application/pdf", "Trip.PDF"),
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
