import BureauEngine
import BureauKit
import Testing
@testable import Bureau

@MainActor
struct NotesInListsTests {
    /// A note for Nightly can be left in the journal before Nightly has ever written there.
    @Test func theJournalIsThereFromTheStart() throws {
        let library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        #expect(ListID.noteLists(in: library.snapshot) == [.notes, .journal])
    }
}
