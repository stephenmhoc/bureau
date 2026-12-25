import BureauCore
import BureauEngine
import BureauKit
import XCTest

/// An agent's question from the server to the lock screen and back, with Bureau not running. Run it with
/// `scripts/test-notices.sh`, which starts a server on this Mac and hands the pushes over in Apple's place. `simctl push` doesn't
/// run the notification extension, so they come here as it leaves them; what it does is tested in BureauTests.
@MainActor
final class NoticeTests: XCTestCase {
    private let app = XCUIApplication(), springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var pushes = URL(filePath: "/")
    private var owner: SealedClient!

    func testAQuestionIsAnsweredFromItsNotification() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["BUREAU_TEST_URL"].flatMap(URL.init(string:)), let key = env["BUREAU_TEST_KEY_CONFIG"].flatMap({ Data(base64Encoded: $0) }),
              let token = env["BUREAU_TEST_DEVICE_TOKEN"], let folder = env["BUREAU_TEST_PUSHES"] else { throw XCTSkip("run by scripts/test-notices.sh") }
        continueAfterFailure = false
        pushes = URL(filePath: folder)
        let mac = Connection(serverURL: url, keyConfig: key, token: token, deviceName: "testenv"), owner = try mac.client()
        self.owner = owner
        let made = try await owner.createAgentKey(.init(name: "claude-code", permissions: Array(AgentAccess.work.permissions(journal: false)), scope: .all))
        let agent = SealedClient(baseURL: url, keyConfig: owner.keyConfig, token: made.key, agentSession: "s")
        func push(_ kind: Op.Kind, _ id: UUID, asAgent: Bool = true) async throws {
            let op = Op(actor: asAgent ? .agent(agent: "claude-code", session: "s") : mac.actor, record: RecordRef(.todo, id), kind: kind,
                        clock: HLC(millis: UInt64(Date.now.timeIntervalSince1970 * 1000), counter: 0, node: asAgent ? "agent" : mac.nodeID))
            let results = try await (asAgent ? agent : owner).push(PushRequest(ops: [op])).results
            XCTAssertNotNil(results[op.id]?.seq, "\(results)")
        }
        func give(_ title: String) async throws -> UUID {
            let id = UUID.v7()
            try await push(.create(["title": .string(title), "state": "open", "assignee": "claude-code"]), id, asAgent: false)
            return id
        }

        app.launch()
        XCTAssert(app.staticTexts["Welcome to Bureau"].waitForExistence(timeout: 20))
        let name = "phone-\(UUID().uuidString.prefix(6).lowercased())"
        XCUIDevice.shared.system.open(URL(string: Invitation(serverURL: url, keyConfig: key, code: try await owner.invite().code, suggestedName: name).link)!)
        XCTAssert(app.buttons["Connect"].waitForExistence(timeout: 10))
        app.buttons["Connect"].tap()
        var asking = try await owner.devices().pending.first { $0.name == name }
        for _ in 0..<40 where asking == nil {
            try await Task.sleep(for: .milliseconds(500))
            asking = try await owner.devices().pending.first { $0.name == name }
        }
        try await owner.approve(ApproveRequest(registration: try XCTUnwrap(asking).id, scope: .all, name: name))
        XCTAssert(app.buttons["New To-Do"].firstMatch.waitForExistence(timeout: 20))

        // Asked for when I turn it on, or give something away.
        openSettings()
        let toggle = app.switches["Agents can notify you"].firstMatch
        XCTAssert(toggle.waitForExistence(timeout: 5))
        shoot("1 settings")
        for value in ["0", "1"] {
            toggle.switches.firstMatch.tap()
            for _ in 0..<50 where toggle.value as? String != value { try await Task.sleep(for: .milliseconds(200)) }
            XCTAssertEqual(toggle.value as? String, value)
        }
        XCTAssert(springboard.buttons["Allow"].waitForExistence(timeout: 10))
        springboard.buttons["Allow"].tap()
        XCTAssertEqual(toggle.value as? String, "1")
        app.terminate()

        let id = try await give("Compare venues for the offsite")
        try await push(.set(["question": "May or June?", "needsYou": true]), id)
        try await notify(id)
        let banner = notification("May or June?")
        XCTAssert(banner.waitForExistence(timeout: 20))
        banner.press(forDuration: 1.2)
        XCTAssertNotEqual(app.state, .runningForeground)
        // On a slow Mac the banner has left by now.
        if !springboard.buttons["Send"].waitForExistence(timeout: 5), !springboard.buttons["Continue"].exists {
            openNotificationCenter()
            XCTAssert(banner.waitForExistence(timeout: 10))
            shoot("2 question")
            banner.press(forDuration: 1.2)
        }
        // With Reply its only button, iOS goes straight to the field. A new simulator first explains its keyboard.
        if springboard.buttons["Continue"].waitForExistence(timeout: 4) { springboard.buttons["Continue"].tap() }
        XCTAssert(springboard.keyboards.firstMatch.waitForExistence(timeout: 5))
        shoot("3 opened")
        springboard.typeText("June")
        shoot("4 reply")
        springboard.buttons["Send"].tap()
        let sent = Date.now
        var reply: Value?
        while reply == nil, sent.timeIntervalSinceNow > -30 {
            try await Task.sleep(for: .milliseconds(250))
            reply = try await owner.noticeTodo(id).fields["reply"].flatMap { $0.isNull ? nil : $0 }
        }
        XCTAssertEqual(reply, "June")
        print("the answer took \(-sent.timeIntervalSinceNow) s to reach the server")
        XCTAssertNotEqual(app.state, .runningForeground)

        // Answered on the Mac, it leaves the phone at Bureau's next sync. The server asks for one with a silent push, which
        // `simctl push` can't send, so here Bureau is opened.
        try await push(.set(["question": "One night or two?", "reply": .null, "needsYou": true]), id)
        try await notify(id)
        XCTAssert(notification("One night or two?").waitForExistence(timeout: 20))
        try await Task.sleep(for: .seconds(7))   // the banner goes by itself
        openNotificationCenter()
        XCTAssert(notification("One night or two?").waitForExistence(timeout: 5))
        try await push(.set(["reply": "Two", "needsYou": false]), id, asAgent: false)
        app.activate()
        XCTAssert(app.staticTexts["You answered"].firstMatch.waitForExistence(timeout: 15) || app.buttons["New To-Do"].firstMatch.exists)
        try await Task.sleep(for: .seconds(3))
        XCUIDevice.shared.press(.home)
        openNotificationCenter()
        XCTAssertFalse(notification("One night or two?").waitForExistence(timeout: 3))
        shoot("5 cleared")

        // Tapped, it opens the to-do, though the app hadn't synced it yet.
        XCUIDevice.shared.press(.home)
        let other = try await give("Book the hotel")
        try await push(.set(["question": "Is breakfast worth it?", "needsYou": true]), other)
        try await notify(other)
        XCTAssert(notification("Is breakfast worth it?").waitForExistence(timeout: 20))
        notification("Is breakfast worth it?").tap()
        XCTAssert(app.wait(for: .runningForeground, timeout: 10))
        XCTAssert(app.staticTexts["Is breakfast worth it?"].firstMatch.waitForExistence(timeout: 15))
        shoot("6 to-do")

        XCUIDevice.shared.press(.home)
        try await push(.set(["state": "completed"]), id)
        try await notify(id)
        openNotificationCenter()
        XCTAssert(notification("Claude Code finished").waitForExistence(timeout: 20))
        shoot("7 finished")
    }

    /// As the extension leaves it, from what the server says about the to-do now.
    private func notify(_ id: UUID) async throws {
        let record = try await owner.noticeTodo(id), news = try XCTUnwrap(Todo(record).flatMap(AgentNews.init)), words = news.words
        var aps: [String: Any] = ["thread-id": "agents", "interruption-level": news.isQuiet ? "passive" : "active", "category": news.isQuiet ? "" : "agent-asks",
                                  "alert": ["title": words.title, "subtitle": words.subtitle ?? "", "body": words.body]]
        if !news.isQuiet { aps["sound"] = "default" }
        try hand(["aps": aps, NoticeKey.todo: id.uuidString, "ask": news.key])
    }

    /// The script gives it to `simctl push`.
    private func hand(_ payload: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: payload).write(to: pushes.appending(path: "\(UUID().uuidString).json"), options: .atomic)
    }

    private func notification(_ text: String) -> XCUIElement {
        springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND identifier != ''", text)).firstMatch
    }

    private func openNotificationCenter() {
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.005))
        top.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)))
    }

    private func openSettings() {
        let settings = app.buttons["Settings"].firstMatch
        if !settings.waitForExistence(timeout: 2) {
            for title in ["Lists", "Back", "Show Lists"] where app.buttons[title].firstMatch.exists { app.buttons[title].firstMatch.tap(); break }
        }
        XCTAssert(settings.waitForExistence(timeout: 5))
        if !settings.isHittable { app.swipeUp() }
        settings.tap()
    }

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        (shot.name, shot.lifetime) = (name, .keepAlways)
        add(shot)
    }
}
