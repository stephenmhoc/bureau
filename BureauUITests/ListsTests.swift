import XCTest

/// The iPhone's first screen: adding from it, showing and hiding an area's projects, and swiping one away and back.
@MainActor
final class ListsTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "the iPad's lists are a sidebar")
        app = XCUIApplication()
        app.launchArguments = ["-BureauSampleData", "YES", "-BureauSampleList", "lists"]
        app.launch()
        XCTAssert(row("Q1 Roadmap").waitForExistence(timeout: 10))
    }

    private func row(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }
    private func pause(_ s: TimeInterval = 0.8) { Thread.sleep(forTimeInterval: s) }

    func testAddingAToDoFromTheLists() {
        app.buttons["New To-Do"].firstMatch.tap()
        let field = app.textViews["Title"].firstMatch, keyboard = app.keyboards.firstMatch
        XCTAssert(field.waitForExistence(timeout: 3), "no new to-do opened")
        pause(1)
        if keyboard.exists { XCTAssertLessThan(field.frame.maxY, keyboard.frame.minY, "the keyboard covers the new to-do") }
        app.typeText("Buy bulbs\n")
        XCTAssert(row("Buy bulbs").waitForExistence(timeout: 3))
        XCTAssert(app.staticTexts["Inbox"].firstMatch.exists)
    }

    func testHoldingTheAddButtonMakesAnArea() {
        app.buttons["New To-Do"].firstMatch.press(forDuration: 1)
        XCTAssert(app.buttons["New Project"].waitForExistence(timeout: 3), "holding offered nothing")
        XCTAssert(app.buttons["New Note"].exists)
        app.buttons["New Area"].tap()
        XCTAssert(app.textFields["New Area"].waitForExistence(timeout: 3), "no new area to name")
    }

    func testTappingAnAreaHidesAndShowsItsProjects() {
        row("Work").tap()
        pause()
        XCTAssertFalse(row("Q1 Roadmap").exists)
        XCTAssert(row("Blog").exists, "another area's projects went too")
        row("Work").tap()
        pause()
        XCTAssert(row("Q1 Roadmap").exists)
    }

    func testSwipingAProjectAwayAndPuttingItBack() {
        let r = row("Q1 Roadmap"), from = r.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: -110, dy: 0)), withVelocity: 350, thenHoldForDuration: 0.1)
        pause()
        app.buttons["Delete Project"].firstMatch.tap()
        // It has to-dos, so it asks.
        XCTAssert(app.alerts.buttons["Delete"].waitForExistence(timeout: 3))
        app.alerts.buttons["Delete"].tap()
        pause()
        XCTAssertFalse(row("Q1 Roadmap").exists)
        app.buttons["Trash"].tap()
        XCTAssert(app.buttons["Put Back"].firstMatch.waitForExistence(timeout: 3))
        // What was in it is there on its own too.
        let y = row("Q1 Roadmap").frame.midY
        app.buttons.matching(identifier: "Put Back").allElementsBoundByIndex.min { abs($0.frame.midY - y) < abs($1.frame.midY - y) }?.tap()
        pause()
        app.buttons["Lists"].firstMatch.tap()
        XCTAssert(row("Q1 Roadmap").waitForExistence(timeout: 3))
    }
}
