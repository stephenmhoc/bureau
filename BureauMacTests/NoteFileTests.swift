import BureauCore
import BureauEngine
import BureauKit
import PDFKit
import Testing
@testable import BureauMac

@MainActor
struct NoteFileTests {
    static let body = """
        Shortlist for the **autumn offsite**, twelve people, two nights.

        ## Venues

        | Venue | Nights | Price |
        |---|:--:|--:|
        | The Old Lifeboat House | 2 | £1,240 |
        | Harbour barn<br>with the *long table* | 2 | £980 |

        - [x] Ask about the [deposit](https://example.com/deposit)
        - [ ] Visit both
          - [ ] Take the measuring tape
        - A plain point
        1. First
        2. Second

        > The kitchen is small, but the view makes up for it.

        <script>document.body.innerHTML = 'taken'</script>

        ![theirs](https://example.com/t.gif) and `code`

        ```
        swift test
          --filter Notes
        ```

        ---

        """

    /// A page of paper with real words on it, and nothing in the note run or fetched.
    @Test func aNoteBecomesAPDF() async throws {
        let library = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac"))
        let id = try #require(library.addNote("Offsite: venues / prices", body: Self.body + String(repeating: "One more line about the tides at Dunmore.\n\n", count: 60)))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = try await NoteFileMaker.make(.pdf, of: try #require(library.snapshot.note(id)), files: nil, in: folder)
        #expect(made.url.lastPathComponent == "Offsite venues prices.pdf")
        let pdf = try #require(PDFDocument(url: made.url)), words = try #require(pdf.string)
        #expect(pdf.pageCount > 1)
        for s in ["Offsite: venues / prices", "The Old Lifeboat House", "deposit", "document.body", "--filter Notes"] { #expect(words.contains(s), "\(s)") }
        #expect(!words.contains("**") && !words.contains("|---"))
        #expect(words.components(separatedBy: "tides at Dunmore").count == 61)
        let text = try await NoteFileMaker.text(of: try #require(library.snapshot.note(id)), files: nil).text.string
        #expect(text.contains("☑︎ Ask about the deposit") && text.contains("☐ Visit both") && !text.contains("•\t☐") && !text.contains("◦"), "\(text)")
    }
}
