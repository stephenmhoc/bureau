import XCTest

/// Ordinary moves, for `scripts/test-lag.sh` to count late frames in. Run by that alone.
@MainActor
final class LagTests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ list: String) {
        app = XCUIApplication()
        app.launchArguments = ["-BureauSampleData", "YES", "-BureauSampleList", list, "-BureauHitches", ProcessInfo.processInfo.environment["LAG_FILE"] ?? "/dev/null"]
        app.launch()
        mark("== \(name.components(separatedBy: " ").last ?? "")")
        Thread.sleep(forTimeInterval: 1.5)
    }
    /// Says in the same file what's done next.
    private func mark(_ what: String) {
        guard let path = ProcessInfo.processInfo.environment["LAG_FILE"], let f = fopen(path, "a") else { return }
        fputs("  \(what)\n", f); fclose(f)
    }
    private func swipeBack(from x: CGFloat) {
        mark("swipe back")
        let w = app.windows.firstMatch, from = w.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.35))
        from.press(forDuration: 0.01, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: min(x + 0.75, 0.98), dy: 0.36)), withVelocity: 1400, thenHoldForDuration: 0)
    }

    private func rest(_ s: TimeInterval = 1.2) { Thread.sleep(forTimeInterval: s) }
    private func row(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    func testLeavingANewNote() {
        launch("notes")
        for x in [0.005, 0.2] {
            mark("New Note"); app.buttons["New Note"].firstMatch.tap(); rest()
            swipeBack(from: x); rest()
        }
        mark("New Note"); app.buttons["New Note"].firstMatch.tap(); rest()
        mark("Notes"); app.buttons["Notes"].firstMatch.tap(); rest()
    }

    func testReadingNotes() {
        launch("notes")
        for _ in 0..<2 {
            mark("Reading list"); row("Reading list").tap(); rest()
            swipeBack(from: 0.005); rest()
        }
        mark("scroll"); app.swipeUp(); app.swipeDown(); rest(0.5)
    }

    func testListsAndBack() {
        launch("lists")
        for list in ["Today", "Upcoming", "Anytime", "Q1 Roadmap"] {
            mark(list); row(list).tap(); rest()
            swipeBack(from: 0.005); rest()
        }
        mark("All Notes"); row("All Notes").tap(); rest(0.6); mark("All Notes"); row("All Notes").tap(); rest(0.6)
        mark("Work"); row("Work").tap(); rest(0.6); mark("Work"); row("Work").tap(); rest(0.6)
    }

    func testToDos() {
        launch("today")
        mark("scroll"); app.swipeUp(); app.swipeDown(); rest(0.5)
        mark("Renew passport"); row("Renew passport").tap(); rest()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap(); rest()
        mark("New To-Do"); app.buttons["New To-Do"].firstMatch.tap(); rest()
        app.typeText("Buy bulbs\n"); rest()
    }
}
