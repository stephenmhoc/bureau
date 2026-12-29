import XCTest

/// Folders of notes by hand: made on an area's page, with a note and a folder in it, moved into, and deleted.
@MainActor
final class FolderTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-BureauSampleData", "YES", "-BureauSampleList", "area:Personal"]
        app.launch()
        XCTAssert(button("More").waitForExistence(timeout: 10))
    }

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private func button(_ title: String) -> XCUIElement { app.buttons[title].firstMatch }
    private func folder(_ title: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "identifier == 'folder' AND label BEGINSWITH %@", title)).firstMatch }
    private func row(_ title: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch }
    private func pause(_ s: TimeInterval = 0.8) { Thread.sleep(forTimeInterval: s) }
    private func find(_ e: XCUIElement) {
        for _ in 0..<5 where !e.exists || !e.isHittable { app.swipeUp(velocity: .slow); pause(0.4) }
    }

    func testMakingAFolderInAnAreaAndFilingInIt() {
        button("More").tap()
        button("New Folder").tap()
        XCTAssert(app.textFields["New Folder"].waitForExistence(timeout: 3) || app.keyboards.firstMatch.waitForExistence(timeout: 3))
        pause()
        app.typeText("Trips\n")
        pause()
        // One in it, from its own button.
        button("New Folder").tap()
        pause()
        app.typeText("Lisbon in May\n")
        pause()
        button("New Note").tap()
        XCTAssert(app.textViews["Title"].waitForExistence(timeout: 3))
        pause()
        app.typeText("Tickets\n")
        pause()
        button("Hide Keyboard").tap()
        pause()
        if isPhone {
            // Back through each to the area.
            button("Lisbon in May").tap()
            XCTAssert(row("Tickets").waitForExistence(timeout: 3))
            button("Trips").tap()
            XCTAssert(folder("Lisbon in May").waitForExistence(timeout: 3))
            pause()
            button("Personal").tap()
            pause()
        } else {
            if button("Lists").exists { button("Lists").tap() }
            pause()
            row("Personal").tap()
        }
        find(folder("Trips"))
        XCTAssert(folder("Trips").exists && folder("Recipes").exists, "the area doesn't show its folders")

        // A note already in the area goes in it.
        let note = row("Lisbon,")
        find(note)
        note.press(forDuration: 1.2)
        button("Move…").tap()
        pause()
        app.textViews["Search lists"].firstMatch.tap()
        app.typeText("Trips")
        pause()
        // The sheet is still growing to make room for the keyboard, so not by a tap.
        XCTAssert(row("Trips (Personal)").exists)
        app.typeText("\n")
        pause()
        folder("Trips").tap()
        XCTAssert(row("Lisbon,").waitForExistence(timeout: 3) || row("Lisbon").exists, "the note isn't in it")
        XCTAssert(folder("Lisbon in May").waitForExistence(timeout: 3))
        pause()

        button("More").tap()
        button("Delete Folder").tap()
        XCTAssert(app.alerts.firstMatch.waitForExistence(timeout: 3))
        XCTAssert(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS '1 folder and 2 notes'")).firstMatch.exists)
        app.alerts.buttons["Delete, Keep What’s in It"].tap()
        pause(1.2)
        find(folder("Lisbon in May"))
        XCTAssert(folder("Lisbon in May").exists && !folder("Trips").exists, "what was in it isn't in the area")
    }

    /// A question on its way out mustn't keep the page of what's gone.
    func testDeletingAProjectFromItsPageLeavesIt() {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Kitchen Renovation")).firstMatch.tap()
        pause()
        button("More").tap()
        button("Delete Project").tap()
        app.alerts.buttons["Delete"].tap()
        pause(1.5)
        XCTAssertFalse(app.staticTexts["Project"].exists || app.textFields["New Project"].exists, "its page is still there")
        if isPhone { XCTAssert(row("Inbox").exists && button("New To-Do").exists) }
    }

    /// Swiping from the edge goes back one at a time too, and the area is as it was.
    func testSwipingBackThroughFolders() throws {
        try XCTSkipUnless(isPhone)
        find(folder("Recipes"))
        folder("Recipes").tap()
        XCTAssert(folder("Baking").waitForExistence(timeout: 3))
        folder("Baking").tap()
        XCTAssert(row("Rye loaf").waitForExistence(timeout: 3))
        for next in ["Baking", "Recipes"] {
            pause()
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
            XCTAssert(folder(next).waitForExistence(timeout: 3), "\(next) isn't there")
        }
        XCTAssert(button("New To-Do").exists)
    }
}
