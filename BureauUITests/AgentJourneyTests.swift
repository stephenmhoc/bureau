import BureauCore
import BureauEngine
import BureauKit
import XCTest

/// An agent in the cloud from this device alone, against a real server: made in Settings, seen to connect, given a to-do,
/// answered and its result read. A stand-in plays the agent, over the same plain MCP address Duet and Muse use.
/// It takes what `ConnectTests` does in the environment, and `BUREAU_TEST_MCP`, that address.
@MainActor
final class AgentJourneyTests: XCTestCase {
    private var app: XCUIApplication!

    func testSettingUpGivingAnsweringAndReading() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["BUREAU_TEST_URL"].flatMap(URL.init(string:)), let config = env["BUREAU_TEST_KEY_CONFIG"].flatMap({ Data(base64Encoded: $0) }),
              let token = env["BUREAU_TEST_DEVICE_TOKEN"], let mcp = env["BUREAU_TEST_MCP"].flatMap(URL.init(string:)) else { throw XCTSkip("needs a test server") }
        continueAfterFailure = false
        let owner = try Connection(serverURL: url, keyConfig: config, token: token, deviceName: "testenv").client()
        let isPad = UIDevice.current.userInterfaceIdiom == .pad, name = isPad ? "journey-pad" : "journey-phone"
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        app = XCUIApplication()
        app.launch()
        XCTAssert(app.staticTexts["Welcome to Bureau"].waitForExistence(timeout: 10))
        XCUIDevice.shared.system.open(URL(string: Invitation(serverURL: url, keyConfig: config, code: try await owner.invite().code, suggestedName: name).link)!)
        XCTAssert(app.buttons["Connect"].waitForExistence(timeout: 5))
        app.buttons["Connect"].tap()
        let me = try await until { try await owner.devices().pending.first { $0.name == name } }
        try await owner.approve(ApproveRequest(registration: me.id, scope: .all, name: name))
        XCTAssert(app.buttons["Lists"].firstMatch.waitForExistence(timeout: 15) || app.buttons["Settings"].firstMatch.exists)

        // Its page, and its key.
        openAgents()
        button("Add Agent").tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 5))
        field.typeText("Claude Duet")
        app.alerts.buttons["Add"].tap()
        XCTAssert(app.navigationBars["Claude Duet"].waitForExistence(timeout: 5))
        // Off until it's turned on, right here, and then its steps show.
        let cloud = app.switches["Allow Cloud Agents"].firstMatch
        XCTAssert(cloud.waitForExistence(timeout: 10), "nothing to turn on")
        XCTAssertFalse(app.buttons["Copy Its Key"].exists)
        let before = try await owner.devices()
        XCTAssert(before.agentWeb == false && before.agentAddress == nil)
        shoot("0 off")
        cloud.switches.firstMatch.exists ? cloud.switches.firstMatch.tap() : cloud.tap()
        _ = try await until { try await owner.devices().agentAddress }
        // The address this server gives has nothing behind it, and the page says so. The agent below uses the real one.
        XCTAssert(text("isn’t answering").waitForExistence(timeout: 20), "the page didn't say what's wrong")
        shoot("0 what's wrong")
        // A code to sign in with, copied in one tap.
        for _ in 0..<8 where !app.buttons["Make a Sign-In Code"].isHittable { app.swipeUp(velocity: .slow) }
        app.buttons["Make a Sign-In Code"].tap()
        XCTAssert(text("Works once, until").waitForExistence(timeout: 10), "no code")
        let copy = app.buttons.matching(identifier: "Copy Code").firstMatch
        XCTAssert(copy.waitForExistence(timeout: 2), "nothing to copy it with")
        copy.tap()
        XCTAssert(copy.wait(for: \.label, toEqual: "Copied", timeout: 2), "it didn't say it was copied")
        shoot("0 code copied")
        for _ in 0..<8 where !app.buttons["Copy Its Key"].isHittable { app.swipeUp(velocity: .slow) }
        app.buttons["Copy Its Key"].tap()
        let made = try await until { try await owner.devices().agents.first { $0.name == "claude-duet" } }
        XCTAssert(made.lastUsed == nil && made.remote && Set(made.permissions) == AgentAccess.standard.permissions)
        XCTAssert(text("Copied. Paste it within five minutes").waitForExistence(timeout: 5), "the page went when the key was made")
        shoot("1 key copied")
        // Away to the agent's own app and back.
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        app.activate()
        XCTAssert(app.navigationBars["Claude Duet"].waitForExistence(timeout: 5), "the page didn't wait")
        XCTAssert(text("Copied. Paste it within five minutes").waitForExistence(timeout: 5), "it isn't in sight any more")
        // The key on the clipboard isn't this test's to read, so the stand-in gets another.
        let key = try await owner.createAgentKey(CreateAgentKeyRequest(name: made.name, permissions: made.permissions, scope: made.scope, kind: made.kind, remote: made.remote, replaces: true)).key
        let agent = StandIn(url: mcp, key: key)
        _ = try await agent.call("catch_up")
        XCTAssert(text("Connected. You won’t need the key again.").waitForExistence(timeout: 8), "the page didn't turn to connected by itself")
        // Now that it could need me, Bureau asks to send notifications.
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        shoot("2 connected")
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label IN {'Close', 'Done'}")).firstMatch.tap()

        // Given here, it's there.
        text("Inbox").tap()
        let title = "Find a hotel near the station"
        app.buttons["New To-Do"].firstMatch.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText(title + "\n")
        try await Task.sleep(for: .seconds(1))
        if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
        try await Task.sleep(for: .seconds(1))
        text(title).tap()
        try await Task.sleep(for: .seconds(1))
        app.buttons["Give to"].firstMatch.tap()
        app.buttons["Claude Duet"].firstMatch.tap()
        XCTAssert(text("Given to Claude Duet").waitForExistence(timeout: 5))
        shoot("3 given")
        let id = try await until { try await agent.id(of: title) }
        _ = try await agent.call("start_todo", ["id": .string(id), "progress": "Looking at three near the station."])
        XCTAssert(text("Looking at three near the station.").waitForExistence(timeout: 10))
        shoot("4 working")
        _ = try await agent.call("ask", ["id": .string(id), "question": "One night or two?"])
        XCTAssert(text("Claude Duet asks").waitForExistence(timeout: 10))
        shoot("5 asks")
        // The card is still open, so the question came into it: a tap on its field.
        text("Reply to Claude Duet").tap()
        app.typeText("Two nights\n")
        XCTAssert(text("You answered Claude Duet").waitForExistence(timeout: 5))
        _ = try await until { try await agent.call("catch_up").contains("Two nights") ? true : nil }
        _ = try await agent.call("finish_todo", ["id": .string(id), "note": .object(["title": "Hotels near the station", "body": "- The Mill\n- Harbour House\n"])])
        let finished = text("Hotels near the station")
        XCTAssert(finished.waitForExistence(timeout: 10))
        shoot("6 finished")
        finished.tap()
        XCTAssert(text("Harbour House").waitForExistence(timeout: 5))
        shoot("7 result")

        // What it did is all there, and can be undone from here: the server does it and says so.
        app.buttons.matching(NSPredicate(format: "label IN {'Inbox', 'Back'}")).firstMatch.tap()
        openAgents()
        button("Claude Duet").tap()
        XCTAssert(app.navigationBars["Claude Duet"].waitForExistence(timeout: 5))
        for _ in 0..<12 where !button("What It Did").isHittable { app.swipeUp(velocity: .slow) }
        button("What It Did").tap()
        XCTAssert(button("Hotels near the station").waitForExistence(timeout: 5))
        shoot("8 what it did")
        button("Undo Session…").tap()
        let undo = app.buttons["Undo Session"].firstMatch
        XCTAssert(undo.waitForExistence(timeout: 5))
        undo.tap()
        XCTAssert(text("You undid").waitForExistence(timeout: 15))
        XCTAssertFalse(button("Hotels near the station").exists)
        shoot("9 undone")
    }

    private func openAgents() {
        let settings = app.buttons["Settings"].firstMatch
        if !settings.waitForExistence(timeout: 2) { app.buttons["Lists"].firstMatch.tap() }
        XCTAssert(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssert(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        app.buttons["Agents"].firstMatch.tap()
        XCTAssert(button("Add Agent").waitForExistence(timeout: 10))
    }

    private func button(_ start: String) -> XCUIElement { app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch }
    private func text(_ text: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch }

    private func until<T>(_ body: () async throws -> T?) async throws -> T {
        for _ in 0..<100 {
            if let found = try await body() { return found }
            try await Task.sleep(for: .milliseconds(150))
        }
        return try XCTUnwrap(nil as T?, "waited too long")
    }

    private func shoot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        (shot.name, shot.lifetime) = (name, .keepAlways)
        add(shot)
    }
}

/// An MCP client as an agent's own servers are: one POST for each call, with the key.
private struct StandIn {
    let url: URL, key: String

    func call(_ tool: String, _ arguments: Fields = [:]) async throws -> String {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        for (name, value) in ["Authorization": "Bearer \(key)", "Content-Type": "application/json", "Accept": "application/json, text/event-stream", "MCP-Protocol-Version": "2025-11-25"] { r.setValue(value, forHTTPHeaderField: name) }
        r.httpBody = try JSONEncoder().encode(Value.object(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": .object(["name": .string(tool), "arguments": .object(arguments)])]))
        let (data, response) = try await URLSession.shared.data(for: r)
        let answer = String(decoding: data, as: UTF8.self)
        guard (response as? HTTPURLResponse)?.statusCode == 200, !answer.contains("\"isError\":true") else { throw Refused(answer: answer) }
        return answer
    }

    struct Refused: Error { var answer: String }

    /// What it would call the to-do, from the list of those it was given.
    func id(of title: String) async throws -> String? {
        let answer = try await call("catch_up").replacingOccurrences(of: "\\", with: "")
        guard let at = answer.range(of: title) else { return nil }
        // Its object, whichever order its keys are in.
        let start = answer[..<at.lowerBound].lastIndex(of: "{") ?? answer.startIndex, end = answer[at.upperBound...].firstIndex(of: "}") ?? answer.endIndex
        return answer[start..<end].firstMatch(of: /"id":\s*"([^"]+)"/).map { String($0.1) }
    }
}
