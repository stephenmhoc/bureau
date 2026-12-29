import AppKit
import BureauCore
import BureauEngine
import BureauKit
import SwiftUI
import Testing
@testable import BureauMac

/// The real window, going through every list with only a few things in it, as on a first day. The first release
/// crashed on the second list chosen, which a full sample library never showed.
@MainActor
struct ListSwitchingTests {
    @Test func everyListOpensInANearlyEmptyLibrary() async throws {
        let library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        let area = try #require(library.addArea("Home")), project = try #require(library.addProject("Paint", area: area))
        for title in ["One", "Two", "Three"] { _ = library.addTodo(title, at: .today(evening: false)) }
        _ = library.addTodo("Four", at: .inbox)
        _ = library.addNote("Colours", body: "- [ ] white\n- blue", in: NotePlace(area: area))
        let folder = try #require(library.addFolder("Recipes"))
        let app = AppModel(library: library)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainWindow().environment(library).environment(app))
        window.orderBack(nil)
        defer { window.close() }
        try await quiet()
        let model = try #require(app.frontWindow ?? app.windows.allObjects.first)
        let lists: [ListID] = [.today, .anytime, .inbox, .today, .upcoming, .today, .logbook, .trash, .area(area), .today, .project(project), .anytime,
                               .notes, .today, .handwritten, .notes, .journal, .folder(folder), .notes, .area(area)]
        for list in lists {
            model.go(to: list)
            try await quiet()
            #expect(model.list == list)
        }
    }
}
