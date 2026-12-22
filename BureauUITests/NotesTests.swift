import XCTest

/// Notes by hand: writing one, ticking it, finding it, deleting it and putting it back.
@MainActor
final class NotesTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-BureauSampleData", "YES", "-BureauSampleList", "notes"]
        app.launch()
        XCTAssert(row("Reading list").waitForExistence(timeout: 10))
    }

    private func row(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }
    /// A note's whole row, to swipe.
    private func cell(_ title: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch }
    private func button(_ title: String) -> XCUIElement { app.buttons[title].firstMatch }
    private var page: XCUIElement { app.textViews["Note"].firstMatch }
    private var text: String { page.value as? String ?? "" }
    private func pause(_ s: TimeInterval = 0.8) { Thread.sleep(forTimeInterval: s) }
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    func testWritingTickingFindingAndDeletingANote() {
        button("New Note").tap()
        XCTAssert(app.textViews["Title"].waitForExistence(timeout: 3))
        pause()
        app.typeText("Camping\n")
        pause()
        app.typeText("- [ ] Tent\nStove\n\nDone by Friday")
        pause()
        XCTAssertEqual(text, "- [ ] Tent\n- [ ] Stove\nDone by Friday")
        if app.keyboards.firstMatch.exists { XCTAssertLessThan(button("Checklist").frame.maxY, app.keyboards.firstMatch.frame.minY + 1, "the keyboard covers the format bar") }
        button("Hide Keyboard").tap()
        pause()
        XCTAssertFalse(app.keyboards.firstMatch.exists)

        // The first box, just inside the page's margin.
        let margin: CGFloat = isPhone ? 29 : page.frame.width > 700 ? (page.frame.width - 680) / 2 + 9 : 49
        page.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: margin, dy: isPhone ? 217 : 200)).tap()
        pause()
        XCTAssert(text.hasPrefix("- [x] Tent"), "the box didn't tick: \(text)")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "ticking brought the keyboard up")

        if isPhone { button("Notes").tap() }
        XCTAssert(row("Camping").waitForExistence(timeout: 3))
        app.textFields["Search"].firstMatch.tap()
        app.typeText("stove")
        pause()
        XCTAssert(row("Camping").exists, "search didn't find it")
        XCTAssertFalse(row("Reading list").exists)
        button("Cancel Search").tap()
        pause()

        let r = cell("Camping"), from = r.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: -130, dy: 0)), withVelocity: 400, thenHoldForDuration: 0.1)
        pause()
        button("Delete").tap()
        pause()
        XCTAssertFalse(row("Camping").exists)

        button("Lists").tap()
        pause()
        button("Trash").tap()
        XCTAssert(row("Camping").waitForExistence(timeout: 3), "it isn't in the Trash")
        button("Put Back").tap()
        pause()
        button("Lists").tap()
        pause()
        row("All Notes").tap()
        XCTAssert(row("Camping").waitForExistence(timeout: 3), "it didn't come back")
    }

    func testPinningWithASwipeAndGoingBackWithOne() throws {
        let r = cell("Reading list"), from = r.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 110, dy: 0)), withVelocity: 400, thenHoldForDuration: 0.1)
        pause()
        button("Pin").tap()
        pause(1)
        XCTAssertLessThan(row("Reading list").frame.minY, row("Bread").frame.minY)
        row("Bread").tap()
        XCTAssert(page.waitForExistence(timeout: 3))
        pause()
        try XCTSkipUnless(isPhone)
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.6)).withOffset(CGVector(dx: 3, dy: 0))
        edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 300, dy: 0)))
        pause()
        XCTAssert(button("New Note").isHittable, "swiping didn't go back")
    }

    /// From a keyboard: a new note, bold, and a nested item.
    func testTheKeyboardsShortcuts() throws {
        try XCTSkipIf(isPhone)
        app.typeKey("n", modifierFlags: .command)
        pause(1)
        app.typeText("Keys\n")
        pause()
        app.typeText("- one\ntwo")
        app.typeKey("\t", modifierFlags: [])
        app.typeText(" ")
        app.typeKey("b", modifierFlags: .command)
        app.typeText("bold")
        pause()
        XCTAssertEqual(text, "- one\n  - two **bold**")
        app.typeKey("\t", modifierFlags: .shift)
        pause()
        XCTAssertEqual(text, "- one\n- two **bold**")
    }

    func testTheArrowKeysGoThroughTheList() throws {
        try XCTSkipIf(isPhone)
        let titles = ["Reading list", "Bread", "Offsite", "Page speed"].map { ($0, cell($0).frame.minY) }.sorted { $0.1 < $1.1 }.map(\.0)
        cell(titles[0]).tap()
        pause()
        app.typeKey(.downArrow, modifierFlags: [])
        pause()
        XCTAssert(cell(titles[1]).isSelected, "down didn't go to the next note")
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.upArrow, modifierFlags: [])
        pause()
        XCTAssert(cell(titles[1]).isSelected, "up didn't come back")
    }
}
