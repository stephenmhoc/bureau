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
        XCTAssert(text.hasPrefix("Checked, Tent"), "the box didn't tick: \(text)")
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

        // The widest iPad has them beside the notes all along.
        if button("Lists").exists { button("Lists").tap() }
        pause()
        button("Trash").tap()
        XCTAssert(row("Camping").waitForExistence(timeout: 3), "it isn't in the Trash")
        button("Put Back").tap()
        pause()
        if button("Lists").exists { button("Lists").tap() }
        pause()
        // On an iPhone the row shows and hides its folders, and the arrow at its end opens it.
        if UIDevice.current.userInterfaceIdiom == .phone { row("All Notes").coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap() } else { row("All Notes").tap() }
        XCTAssert(row("Camping").waitForExistence(timeout: 3), "it didn't come back")
    }

    func testMakingAFolderFromAllNotes() {
        button("New Folder").tap()
        XCTAssert(app.textFields["New Folder"].waitForExistence(timeout: 5))
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5), "its name can be typed right away")
        app.typeText("Garden\n")
        XCTAssert(app.textFields.matching(NSPredicate(format: "value == 'Garden'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["New Folder"].exists, "folders don't go in folders")
    }

    /// A table made from the bar over the keyboard and filled by hand: its cells, never its Markdown.
    func testMakingAndFillingATable() {
        button("New Note").tap()
        XCTAssert(app.textViews["Title"].waitForExistence(timeout: 3))
        pause()
        app.typeText("Rents\n")
        pause()
        app.typeText("Flats:")
        // At the bar's end, which a phone has to scroll to.
        if !button("Table").isHittable {
            // Well past the button it starts on, which a short swipe would press.
            let from = button("Italic").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: -200, dy: 0)), withVelocity: 600, thenHoldForDuration: 0.1)
        }
        pause()
        button("Table").tap()
        let cell = app.textViews["noteCell"].firstMatch
        XCTAssert(cell.waitForExistence(timeout: 3), "no cell to write in")
        pause()
        app.typeText("Place")
        button("Next Cell").tap()
        app.typeText("Rent\n")
        pause()
        XCTAssertEqual(cell.label, "Rent, Row 2, Column 2")
        app.typeText("1200\n")
        pause()
        XCTAssertEqual(cell.label, "Rent, Row 3, Column 2", "Return in the last row didn't add one")
        app.typeText("1450")

        // Another cell by tapping it, and its row's menu.
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Place, Row 2, Column 1")).firstMatch
        XCTAssert(first.waitForExistence(timeout: 3))
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        pause()
        XCTAssertEqual(cell.label, "Place, Row 2, Column 1")
        app.typeText("Mill Road")
        button("Row").tap()
        XCTAssert(button("Move Row Down").waitForExistence(timeout: 3))
        shot("menu")
        button("Move Row Down").tap()
        pause()
        XCTAssertEqual(cell.label, "Place, Row 3, Column 1")
        XCTAssertEqual(cell.value as? String, "Mill Road")
        shot("editing")
        button("Hide Keyboard").tap()
        pause()
        XCTAssertFalse(cell.exists)
        XCTAssertEqual(text, "Flats:\n\nTable, 3 rows, 2 columns\n")
        let filled = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Rent, Row 3, Column 2")).firstMatch
        XCTAssertEqual(filled.value as? String, "1200", "the row didn't move whole")
    }

    /// Kept with the results, to look at.
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        (a.name, a.lifetime) = ("table-\(name)", .keepAlways)
        add(a)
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
        app.typeKey("z", modifierFlags: .command)
        pause()
        XCTAssertEqual(text, "- one\n  - two **bold**", "⌘Z didn't undo")
        app.typeKey("z", modifierFlags: [.command, .shift])
        pause()
        XCTAssertEqual(text, "- one\n- two **bold**", "⇧⌘Z didn't redo")
    }

    func testTheArrowKeysGoThroughTheList() throws {
        try XCTSkipIf(isPhone)
        // Without it the keyboard comes and goes with each key, and the list's focus with it.
        app.launchArguments += ["-BureauSampleKeyboard", "YES"]
        app.launch()
        XCTAssert(row("Reading list").waitForExistence(timeout: 10))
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
        for _ in 0..<2 { app.typeKey(.downArrow, modifierFlags: []) }
        pause()
        XCTAssert(cell(titles[3]).isSelected, "down stopped before the last note")
    }

    /// An agent's edit, looked at from the badge under the title and kept.
    func testReviewingAnAgentsEdit() {
        row("Page speed").tap()
        let badge = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "1 edit to review")).firstMatch
        XCTAssert(badge.waitForExistence(timeout: 5))
        badge.tap()
        XCTAssert(button("Keep").waitForExistence(timeout: 5))
        button("Keep").tap()
        XCTAssert(app.descendants(matching: .any)["You kept this"].firstMatch.waitForExistence(timeout: 3))
        pause()
        app.buttons.matching(NSPredicate(format: "label ==[c] %@", "close")).firstMatch.tap()
        pause()
        XCTAssertFalse(badge.exists, "the badge still asks for a review")
    }

    /// The publish sheet's warning about an agent's edit leads to it, also from a note's row in the list.
    func testReviewingBeforePublishing() throws {
        row("Page speed").press(forDuration: 1.2)
        // The menu's own: on an iPad the open note has a Publish button too.
        XCTAssert(button("Link to To-Do…").waitForExistence(timeout: 3))
        let menu = button("Link to To-Do…").frame
        let publish = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Publish")).allElementsBoundByIndex.first { menu.insetBy(dx: 0, dy: -150).contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        try XCTUnwrap(publish).tap()
        let show = button("Show History")
        XCTAssert(show.waitForExistence(timeout: 5))
        show.tap()
        XCTAssert(button("Keep").waitForExistence(timeout: 6), "History didn't open")
        XCTAssertFalse(show.exists, "the publish sheet is still there")
    }

    /// An image opens over the page, and goes back into it.
    func testOpeningAnImage() {
        app.terminate()
        app.launchArguments = ["-BureauSampleData", "YES", "-BureauSampleNote", "Offsite", "-BureauSampleImages", "YES"]
        app.launch()
        XCTAssert(page.waitForExistence(timeout: 10))
        pause(6)
        let image = page.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: isPhone ? 200 : 250, dy: 330))
        image.tap()
        XCTAssert(button("Save to Photos").waitForExistence(timeout: 5))
        XCTAssert(app.images["Hills at dusk"].exists)
        app.buttons.matching(NSPredicate(format: "label ==[c] %@", "close")).firstMatch.tap()
        pause(1.5)
        XCTAssertFalse(button("Save to Photos").exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        image.press(forDuration: 1.2)
        XCTAssert(button("Copy").waitForExistence(timeout: 3))
    }

    func testReadingAHandwrittenPage() {
        app.terminate()
        app.launchArguments = ["-BureauSampleData", "YES", "-BureauSampleNote", "Offsite_—_sync_and_agents", "-note.pageMode", "both"]
        app.launch()
        let paper = app.buttons["Handwritten page, Page 2 of Offsite"]
        XCTAssert(paper.waitForExistence(timeout: 10))
        // Quickly, one after the other: each tap has to count.
        for _ in 0..<3 {
            for choice in ["Page", "Text", "Both"] {
                button(choice).tap()
                XCTAssert(button(choice).isSelected, choice)
            }
        }
        XCTAssert(paper.waitForExistence(timeout: 3))
        paper.tap()
        XCTAssert(button("Save to Photos").waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label ==[c] %@", "close")).firstMatch.tap()
        pause(1.5)
        XCTAssertFalse(button("Save to Photos").exists)
        // With the text alone there's room for the to-dos, and the one that shows up can be touched at once.
        button("Text").tap()
        if isPhone { button("Show To-Dos").tap() }
        let add = button("Add Write the API spec for agents")
        XCTAssert(add.waitForExistence(timeout: 3))
        add.tap()
        XCTAssert(add.waitForNonExistence(timeout: 3))
        // What I write can be undone with only the page showing: the text comes back with it.
        let text = app.textViews.containing(NSPredicate(format: "value CONTAINS %@", "Personal sync")).firstMatch
        XCTAssert(text.waitForExistence(timeout: 3))
        text.tap()
        app.typeText("Mine")
        app.typeKey("2", modifierFlags: [.command, .option])
        XCTAssert(button("Page").waitForExistence(timeout: 3) && button("Page").isSelected)
        app.typeKey("z", modifierFlags: .command)
        XCTAssert(button("Both").wait(for: \.isSelected, toEqual: true, timeout: 3))
        // Turned down, with an x big enough to touch.
        app.terminate()
        app.launch()
        button("Text").tap()
        if isPhone { button("Show To-Dos").tap() }
        let not = button("Not Now, Write the API spec for agents")
        XCTAssert(not.waitForExistence(timeout: 5) && not.frame.width >= 44 && not.frame.height >= 44)
        not.tap()
        XCTAssert(add.waitForNonExistence(timeout: 3))
    }
}
