import XCTest

/// To-dos with agents: answering a question and getting a result back, and a tour that takes pictures of it all.
@MainActor
final class AgentTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws { continueAfterFailure = false }

    private func launch(_ list: String = "today", mode: String = "work", _ more: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-BureauSampleData", "YES", "-BureauSampleRest", "YES", "-BureauSampleList", list, "-BureauSampleAgents", mode] + more
        app.launch()
    }

    private func any(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
    private func pause(_ s: TimeInterval = 0.8) { Thread.sleep(forTimeInterval: s) }

    func testAnsweringTakesOneTapAndTyping() {
        launch()
        XCTAssert(any("Book the hotel").waitForExistence(timeout: 10))
        any("Book the hotel").tap()
        pause()
        // Straight into the field.
        app.typeText("One night\n")
        XCTAssert(any("You answered Claude Code").waitForExistence(timeout: 3))
        XCTAssert(app.staticTexts["One night"].exists)
    }

    func testAResultIsInTheLogbookAndGoesBack() {
        launch("logbook")
        XCTAssert(any("Finished by Agents").waitForExistence(timeout: 10))
        let row = any("Sum up last quarter")
        // On its title: in the middle is the note it made.
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.15)).tap()
        pause()
        app.buttons["Send Back…"].firstMatch.tap()
        pause(1.2)
        app.typeText("Only ones with a garden\n")
        XCTAssert(any("You answered Claude Code").waitForExistence(timeout: 3))
    }

    func testAnAgentsPageOpensWithItsStepsAndSkills() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        // With the sidebar, which has the button.
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { XCUIDevice.shared.orientation = .portrait }
        launch(isPad ? "today" : "lists", mode: "waiting")
        XCTAssert(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 10))
        pause(2)
        app.buttons["Settings"].firstMatch.tap()
        pause()
        app.buttons["Agents"].firstMatch.tap()
        let row = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Claude Duet")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssert(app.navigationBars["Claude Duet"].waitForExistence(timeout: 5))
        for _ in 0..<8 where !app.buttons["Copy a New Key…"].isHittable { app.swipeUp(velocity: .slow) }
        XCTAssert(app.buttons["Copy a New Key…"].isHittable)
        let skill = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Plan my day")).firstMatch
        for _ in 0..<14 where !skill.isHittable { app.swipeUp(velocity: .slow) }
        skill.tap()
        XCTAssert(app.navigationBars["Plan my day"].waitForExistence(timeout: 5))
    }

    /// `TEST_RUNNER_SHOTS=<folder>` takes them; `TEST_RUNNER_LOOK` is what goes before their names, such as `dark` or `large`.
    func testTour() throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["SHOTS"] else { throw XCTSkip("only for looking at") }
        let look = env["LOOK"] ?? "light", isPad = UIDevice.current.userInterfaceIdiom == .pad
        var more: [String] = []
        if look.contains("dark") { more += ["-appearance", "dark"] } else { more += ["-appearance", "light"] }
        if look.contains("large") { more += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        func shot(_ name: String) {
            pause(1)
            let to = URL(filePath: folder).appending(path: "\(isPad ? "ipad" : "iphone")-\(look)-\(name).png")
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: to)
        }
        func rows(_ list: String, _ name: String, _ body: () -> Void = {}) {
            launch(list, mode: "work", more)
            pause(isPad ? 3 : 2)
            shot(name)
            body()
        }
        func scroll(to text: String) { for _ in 0..<30 where !any(text).isHittable { app.swipeUp(velocity: .slow) } }

        rows("today", "today")
        for (name, title, list) in [("asks", "Book the hotel", "today"), ("working", "Compare three venues", "today"), ("given", "Turn the launch notes", "project:Website Refresh"), ("answered", "Find a better photo", "project:Website Refresh")] {
            launch(list, mode: "work", more)
            _ = any(title).waitForExistence(timeout: 10)
            scroll(to: title)
            any(title).tap()
            pause(0.5)
            shot("card-\(name)")
        }
        rows("inbox", "inbox")
        rows("project:Website Refresh", "project")
        rows("logbook", "logbook") {
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Sum up last quarter")).firstMatch.tap()
            shot("card-done")
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Feedback, summed up")).firstMatch.tap()
            shot("result")
        }

        func settings(_ mode: String) {
            launch(isPad ? "today" : "lists", mode: mode, more)
            _ = app.buttons["Settings"].firstMatch.waitForExistence(timeout: 10)
            pause(isPad ? 2 : 1)
            app.buttons["Settings"].firstMatch.tap()
            pause()
            scroll(to: "Agents")
            app.buttons["Agents"].firstMatch.tap()
            pause()
        }
        func page(_ title: String, _ name: String, scrolls: Int = 0) {
            // On an iPad the list behind the sheet has agents' names too.
            let row = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            for _ in 0..<30 where !row.isHittable { app.swipeUp(velocity: .slow) }
            row.tap()
            shot(name)
            for i in 0..<scrolls { app.swipeUp(velocity: .slow); shot("\(name)-\(i + 2)") }
        }
        settings("work")
        shot("agents")
        page("Claude Code", "claude-code", scrolls: 1)
        scroll(to: "Daily Limits")
        app.buttons["Daily Limits"].firstMatch.tap()
        shot("limits")
        app.buttons["Cancel"].firstMatch.tap()
        pause()
        scroll(to: "What It Did")
        app.buttons["What It Did"].firstMatch.tap()
        shot("sessions")
        scroll(to: "You undid")
        shot("sessions-undone")
        settings("work")
        page("Muse", "muse", scrolls: 3)
        settings("work")
        page("Nightly", "nightly")
        settings("work")
        page("All Agents", "all")
        page("House Rules", "rules")
        settings("waiting")
        page("Claude Duet", "duet-waiting", scrolls: 2)
        scroll(to: "Plan my day")
        any("Plan my day").tap()
        shot("skill")
        settings("off")
        shot("agents-off")
        page("Nightly", "nightly-off")
        settings("old")
        shot("agents-old")
        settings("limited")
        shot("agents-limited")
    }
}
