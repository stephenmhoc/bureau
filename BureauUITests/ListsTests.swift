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
        XCTAssert(app.buttons["New Project in Personal"].waitForExistence(timeout: 3), "holding offered nothing")
        XCTAssert(app.buttons["New Note"].exists)
        app.buttons["New Area"].tap()
        XCTAssert(app.textFields["New Area"].waitForExistence(timeout: 3), "no new area to name")
    }

    func testTappingAnAreaHidesAndShowsWhatIsInIt() {
        XCTAssert(row("Work Notes").exists)
        row("Work").tap()
        pause()
        XCTAssertFalse(row("Q1 Roadmap").exists)
        XCTAssertFalse(row("Work Notes").exists)
        XCTAssert(row("Blog").exists, "another area's projects went too")
        row("Work").tap()
        pause()
        XCTAssert(row("Q1 Roadmap").exists)
    }

    func testAnAreasBlogIsPartOfIt() {
        row("Personal Blog").tap()
        XCTAssert(row("Why I plan on paper first").waitForExistence(timeout: 3))
        app.buttons["Lists"].firstMatch.tap()
        app.buttons["New To-Do"].firstMatch.press(forDuration: 1)
        XCTAssert(app.buttons["New Project in Work"].waitForExistence(timeout: 3), "it didn't ask which area")
        app.buttons["New Project in Work"].tap()
        XCTAssert(app.textFields["New Project"].waitForExistence(timeout: 3), "no new project to name")
    }

    func testDraggingAListMovesIt() {
        func drag(_ from: String, to: String, below: Bool) {
            let end = row(to).coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: below ? 0.9 : 0.1))
            row(from).coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).press(forDuration: 0.9, thenDragTo: end, withVelocity: 250, thenHoldForDuration: 0.5)
            pause(1)
        }
        drag("Upcoming", to: "Inbox", below: false)
        XCTAssertLessThan(row("Upcoming").frame.midY, row("Inbox").frame.midY)
        drag("Website Refresh", to: "Q1 Roadmap", below: false)
        XCTAssertLessThan(row("Website Refresh").frame.midY, row("Q1 Roadmap").frame.midY)
        // An area's own lists stay at its top.
        drag("Work Notes", to: "Today", below: false)
        XCTAssertLessThan(row("Today").frame.midY, row("Work Notes").frame.midY)
    }

    /// `TEST_RUNNER_SHOTS=<folder>` keeps pictures of it.
    func testSearchComesWhenTheListsGoUp() {
        func shot(_ name: String) {
            guard let folder = ProcessInfo.processInfo.environment["SHOTS"] else { return }
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(filePath: folder).appending(path: "search-\(name).png"))
        }
        let search = app.buttons["Search"].firstMatch
        /// Scrolled away, it's behind the top of the screen, and can't be seen.
        var isShown: Bool { search.exists && search.frame.minY > row("Inbox").frame.height }
        XCTAssertFalse(isShown, "it's out of sight until it's looked for")
        shot("rest")
        // Pulled down at the top.
        app.swipeDown(velocity: .slow)
        pause()
        XCTAssert(isShown)
        XCTAssertLessThanOrEqual(search.frame.maxY, row("Inbox").frame.minY)
        shot("pulled")
        app.swipeUp(velocity: .slow)
        pause()
        XCTAssertFalse(isShown)
        shot("down")
        // A little way back up, in the middle of the lists.
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        middle.press(forDuration: 0.02, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 60)), withVelocity: 200, thenHoldForDuration: 0.2)
        pause()
        shot("up")
        XCTAssert(isShown)
        app.swipeUp(velocity: .fast)
        pause()
        XCTAssertFalse(isShown)
        // The last row clears the buttons at the bottom: Settings at the left, and the add button.
        let settings = app.buttons["Settings"].firstMatch, add = app.buttons["New To-Do"].firstMatch
        XCTAssertLessThanOrEqual(row("Trash").frame.maxY, min(settings.frame.minY, add.frame.minY))
        XCTAssertLessThan(settings.frame.maxX, add.frame.minX)
        XCTAssertEqual(settings.frame.midY, add.frame.midY, accuracy: 1)
        shot("end")
        app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast)
        pause()
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 3) || app.textFields.firstMatch.exists)
    }

    func testFocusIsSetOnTheOpenToDo() {
        row("Work To-Dos").tap()
        let todo = row("Expense report for December")
        XCTAssert(todo.waitForExistence(timeout: 5))
        todo.tap()
        let focus = app.switches["Focus"].firstMatch
        XCTAssert(focus.waitForExistence(timeout: 3))
        XCTAssertEqual(focus.value as? String, "0")
        focus.tap()
        pause()
        XCTAssertEqual(focus.value as? String, "1")
        // A tap away closes it, and the row has it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.16)).tap()
        XCTAssert(row("Focus, Today, Expense report").waitForExistence(timeout: 3) || row("Focus, Expense report").exists)
    }

    func testTheRestOfTodayFoldsUnderFocus() {
        row("Today").tap()
        XCTAssert(row("Renew passport").waitForExistence(timeout: 5))
        let rest = app.buttons.matching(NSPredicate(format: "label CONTAINS 'more today'")).firstMatch
        XCTAssert(rest.exists)
        XCTAssert(rest.label.contains("need you") || rest.label.contains("needs you"), rest.label)
        XCTAssertFalse(row("Expense report").exists)
        rest.tap()
        XCTAssert(row("Expense report").waitForExistence(timeout: 3))
        // Leaving folds it again.
        app.buttons["Lists"].firstMatch.tap()
        pause()
        row("Today").tap()
        XCTAssert(rest.waitForExistence(timeout: 3))
        XCTAssertFalse(row("Expense report").exists)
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
