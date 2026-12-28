import XCTest

/// The gestures that make the app: opening, checking, swiping, dragging the add button and sliding over circles.
/// Unit tests can't tell whether they work together with scrolling, so these really do them.
@MainActor
final class GestureTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-BureauSampleData", "YES", "-BureauSampleList", "today"]
        app.launch()
        XCTAssert(row("Roadmap review").waitForExistence(timeout: 10))
    }

    private func row(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }
    private var add: XCUIElement { app.buttons["New To-Do"].firstMatch }
    private func pause(_ s: TimeInterval = 0.7) { Thread.sleep(forTimeInterval: s) }

    func testOpeningAndClosingInPlace() {
        row("Finish the post").tap()
        pause()
        XCTAssert(app.textFields.firstMatch.exists || app.textViews.firstMatch.exists)
        pause()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.16)).tap()
        pause()
        XCTAssert(add.isHittable)
    }

    func testSwipeRightIsWhenAndShortSwipesDoNothing() {
        let r = row("Roadmap review")
        let from = r.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 40, dy: 0)), withVelocity: 250, thenHoldForDuration: 0.1)
        pause()
        XCTAssert(add.isHittable, "a short swipe did something")
        from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 150, dy: 0)), withVelocity: 350, thenHoldForDuration: 0.2)
        pause()
        XCTAssertFalse(add.isHittable, "When didn't open")
    }

    func testSwipeLeftSelectsAndCirclesSlide() {
        let r = row("Roadmap review")
        let from = r.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: -150, dy: 0)), withVelocity: 350, thenHoldForDuration: 0.2)
        XCTAssert(app.buttons["Select All"].waitForExistence(timeout: 3))
        pause()
        let circle = row("Renew passport").coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 20, dy: 20))
        circle.press(forDuration: 0.02, thenDragTo: circle.withOffset(CGVector(dx: 0, dy: 130)), withVelocity: 200, thenHoldForDuration: 0.1)
        pause()
        XCTAssert(row("Expense report").isSelected || row("Clean up offsite").isSelected, "sliding didn't select")
        app.buttons["Done"].tap()
        pause()
        XCTAssert(add.isHittable)
    }

    func testDraggingTheAddButtonBetweenRows() {
        let target = row("Roadmap review")
        add.press(forDuration: 0.05, thenDragTo: target, withVelocity: 350, thenHoldForDuration: 0.6)
        pause()
        app.typeText("Dropped here")
        pause()
        app.buttons["Done"].firstMatch.isHittable ? app.buttons["Done"].firstMatch.tap() : app.typeText("\n")
        pause()
        let new = row("Dropped here")
        XCTAssert(new.waitForExistence(timeout: 3))
        XCTAssertLessThan(new.frame.minY, row("Expense report").frame.minY, "it didn't go where it was dropped")
    }

    func testAddingWithATap() {
        add.tap()
        let field = app.textViews["Title"].firstMatch, keyboard = app.keyboards.firstMatch
        XCTAssert(field.waitForExistence(timeout: 3))
        pause(1)
        if keyboard.exists { XCTAssertLessThan(field.frame.maxY, keyboard.frame.minY, "the keyboard covers the new to-do") }
        app.typeText("Buy bulbs\n")
        XCTAssert(row("Buy bulbs").waitForExistence(timeout: 3))
        pause()
        XCTAssert(add.isHittable)
    }

    func testHoldingTheAddButtonMakesAProject() {
        add.press(forDuration: 1)
        XCTAssert(app.buttons["New Area"].waitForExistence(timeout: 3), "holding offered nothing")
        XCTAssertFalse(app.textViews["Title"].firstMatch.exists, "it added a to-do too")
        app.buttons["New Project"].tap()
        XCTAssert(app.textFields["New Project"].waitForExistence(timeout: 3), "no new project to name")
    }

    /// As menus are used everywhere: held, slid to one and let go. The button mustn't take that as being dragged.
    func testHoldingTheAddButtonAndSlidingToOne() {
        let start = add.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        add.press(forDuration: 1)
        let area = app.buttons["New Area"]
        XCTAssert(area.waitForExistence(timeout: 3))
        let to = CGVector(dx: area.frame.midX - add.frame.midX, dy: area.frame.midY - add.frame.midY)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.2)).tap()
        pause()
        start.press(forDuration: 1, thenDragTo: start.withOffset(to), withVelocity: 250, thenHoldForDuration: 0.3)
        XCTAssert(app.textFields["New Area"].waitForExistence(timeout: 3), "no new area to name")
        XCTAssertFalse(app.textViews["Title"].firstMatch.exists, "it added a to-do too")
    }

    func testDraggingARowReordersIt() {
        let first = row("Rotate the staging"), later = row("Expense report")
        first.press(forDuration: 0.7, thenDragTo: later, withVelocity: 300, thenHoldForDuration: 0.5)
        pause(1)
        XCTAssertGreaterThan(row("Rotate the staging").frame.minY, row("Roadmap review").frame.minY)
    }

    /// Held until it lifts, and let go without going anywhere: it opens nothing and stays as it was.
    func testHoldingARowWithoutMovingIt() {
        row("Roadmap review").press(forDuration: 1.2)
        pause(1)
        row("Roadmap review").tap()
        pause()
        XCTAssert(app.textFields.firstMatch.exists || app.textViews.firstMatch.exists)
    }

    /// From a keyboard alone: go to the Inbox, add a to-do, and open When for the one selected.
    func testTheKeyboardsShortcuts() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        app.typeKey("1", modifierFlags: .command)
        pause()
        XCTAssertFalse(row("Roadmap review").exists, "it's still in Today")
        app.typeKey("n", modifierFlags: .command)
        XCTAssert(app.textViews["Title"].firstMatch.waitForExistence(timeout: 3))
        pause(1)
        app.typeText("Typed all of it\n")
        XCTAssert(row("Typed all of it").waitForExistence(timeout: 3))
        app.typeKey("2", modifierFlags: .command)
        XCTAssert(row("Roadmap review").waitForExistence(timeout: 3))
    }

    /// The iPad on its side, with the sidebar showing.
    func testDraggingOntoTheSidebar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        // Rows in the list name their project too, so it's the one on the left.
        let named = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Q1 Roadmap'"))
        XCTAssert(named.firstMatch.waitForExistence(timeout: 5))
        pause(1)
        let project = try XCTUnwrap(named.allElementsBoundByIndex.first { $0.frame.maxX < 320 })
        row("Finish the post").tap()
        pause(1.5)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.12)).tap()
        pause(1)
        row("Renew passport").press(forDuration: 0.7, thenDragTo: project, withVelocity: 400, thenHoldForDuration: 0.6)
        pause(1)
        let title = row("Renew passport").frame
        XCTAssert(named.allElementsBoundByIndex.contains { $0.frame.minX > 320 && abs($0.frame.midY - title.midY) < 40 }, "it didn't move to the project")
    }

    func testReorderingProjects() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        app.buttons["Lists"].firstMatch.tap()
        pause(1)
        let first = row("Q1 Roadmap"), last = row("Offsite Planning")
        XCTAssertLessThan(first.frame.minY, last.frame.minY)
        let below = last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.7, thenDragTo: below, withVelocity: 200, thenHoldForDuration: 0.5)
        pause(1)
        XCTAssertGreaterThan(row("Q1 Roadmap").frame.minY, row("Offsite Planning").frame.minY, "the project didn't move")
    }

    func testTickingAndScrolling() {
        let r = row("Renew passport")
        r.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 21, dy: 21)).tap()
        pause()
        app.swipeUp(velocity: .slow)
        pause()
        app.swipeDown(velocity: .slow)
        pause()
    }
}
