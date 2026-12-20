import Testing
@testable import Bureau

struct BureauTests {
    @Test func listsStartWithInbox() {
        #expect(ListKind.allCases.first == .inbox)
    }
}
