import Testing
@testable import BureauMac

struct BureauMacTests {
    @Test func sidebarHasTheThingsLists() {
        #expect(ListKind.allCases.map(\.title) == ["Inbox", "Today", "Upcoming", "Anytime", "Someday", "Logbook"])
    }
}
