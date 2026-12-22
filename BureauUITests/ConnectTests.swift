import BureauCore
import BureauEngine
import BureauKit
import XCTest

/// Setting up a new iPhone or iPad against the test server, as a person does: open a setup link, agree, be approved
/// from another device, sync, approve a third device, and disconnect. Run it with `scripts/test-connect.sh`, which
/// starts the server and signs the app, without which there's no Keychain to keep the connection in.
@MainActor
final class ConnectTests: XCTestCase {
    private var app: XCUIApplication!

    func testConnectingSyncingApprovingAndDisconnecting() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["BUREAU_TEST_URL"].flatMap(URL.init(string:)), let key = env["BUREAU_TEST_KEY_CONFIG"].flatMap({ Data(base64Encoded: $0) }),
              let token = env["BUREAU_TEST_DEVICE_TOKEN"] else { throw XCTSkip("run by scripts/test-connect.sh") }
        continueAfterFailure = false
        let other = Connection(serverURL: url, keyConfig: key, token: token, deviceName: "testenv")
        let owner = try other.client()
        let store = try ReplicaStore(actor: other.actor, node: other.nodeID)
        let engine = SyncEngine(store: store, transport: owner)
        let tag = String(UUID().uuidString.prefix(6)).lowercased()
        let name = "ui-\(tag)", tablet = "tablet-\(tag)"

        // Anything can open a link, so nothing happens until the person agrees.
        app = XCUIApplication()
        app.launch()
        // Left connected by a run that failed: the Keychain outlives deleting the app.
        if app.buttons["New To-Do"].firstMatch.waitForExistence(timeout: 4) { openSettings(); openSync(); disconnect() }
        XCTAssert(app.staticTexts["Welcome to Bureau"].waitForExistence(timeout: 10))
        shoot("1 welcome")
        open(URL(string: "bureau://connect?u=http://example.com&k=x&c=y")!)
        XCTAssert(app.staticTexts["The server address must use https."].waitForExistence(timeout: 5))
        let link = Invitation(serverURL: url, keyConfig: key, code: try await owner.invite().code, suggestedName: name).link
        open(URL(string: link)!)
        XCTAssert(app.staticTexts["Connect to \(url.host()!)?"].waitForExistence(timeout: 5))
        shoot("2 confirm")
        // Another one doesn't take its place.
        open(URL(string: "bureau://connect?u=https://example.com&k=x&c=y")!)
        XCTAssert(element(containing: "Another setup link was opened").waitForExistence(timeout: 5))
        XCTAssert(app.staticTexts["Connect to \(url.host()!)?"].exists)
        var asking = try await owner.devices().pending.first { $0.name == name }
        XCTAssertNil(asking)
        app.buttons["Connect"].tap()

        // The code here is the one the approving device shows.
        for _ in 0..<20 where asking == nil {
            try await Task.sleep(for: .milliseconds(500))
            asking = try await owner.devices().pending.first { $0.name == name }
        }
        let me = try XCTUnwrap(asking)
        let code = "Code " + me.verification.map(String.init).joined(separator: " ")
        XCTAssert(app.staticTexts[code].waitForExistence(timeout: 5), "another code, or none")
        shoot("3 waiting")
        try await owner.approve(ApproveRequest(registration: me.id, scope: .all, name: name))
        XCTAssert(app.buttons["New To-Do"].firstMatch.waitForExistence(timeout: 15))

        // A to-do made here reaches the server.
        app.buttons["New To-Do"].firstMatch.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("From the simulator \(tag)\n")
        var found = false
        for _ in 0..<20 where !found {
            try await Task.sleep(for: .milliseconds(500))
            await engine.syncNow()
            found = Library(store: store).snapshot.todos.contains { $0.title.contains(tag) }
        }
        XCTAssert(found, "the to-do didn't reach the server")

        // Still connected after a restart: the Keychain kept it.
        app.terminate()
        app.launch()
        XCTAssert(app.buttons["New To-Do"].firstMatch.waitForExistence(timeout: 10))

        openSettings()
        shoot("4 settings")
        // A link opened now, even over Settings, only asks: someone else's can't be used, and a new token for this
        // device can, if the person agrees.
        open(URL(string: link)!)
        XCTAssert(app.alerts["Bureau Is Already Connected"].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        openSettings()
        open(URL(string: Connection(serverURL: url, keyConfig: key, token: "bud_notreal", deviceName: name).setupLink)!)
        XCTAssert(app.alerts["Use the New Setup Link?"].waitForExistence(timeout: 5))
        shoot("4b renewal")
        app.alerts.buttons["Cancel"].tap()
        openSettings()
        app.buttons["Devices"].firstMatch.tap()
        XCTAssert(app.staticTexts["testenv"].waitForExistence(timeout: 10) || element(containing: "testenv").exists)
        // Another device asks to join, and this one lets it.
        let second = Invitation(serverURL: url, keyConfig: key, code: try await owner.invite().code)
        let pending = try await DeviceRegistration.register(second, name: tablet, platform: .iphone)
        XCTAssert(element(containing: tablet).waitForExistence(timeout: 15))
        shoot("5 devices")
        element(containing: tablet).tap()
        XCTAssert(app.staticTexts["Code " + pending.verification.map(String.init).joined(separator: " ")].waitForExistence(timeout: 5))
        shoot("6 approve")
        app.buttons["Approve"].tap()
        let joined = try await DeviceRegistration.waitForApproval(pending, interval: .milliseconds(500))
        XCTAssertEqual(joined.deviceName, tablet)
        XCTAssert(app.navigationBars["Devices"].waitForExistence(timeout: 5))
        app.buttons["Add a Device"].firstMatch.tap()
        XCTAssert(app.images["QR code for the setup link"].waitForExistence(timeout: 10))
        shoot("7 add")
        app.buttons["Close"].firstMatch.tap()

        // Revoked from elsewhere, it says so; then it disconnects.
        let all = try await owner.devices().devices
        try await owner.revoke(device: try XCTUnwrap(all.first { $0.name == tablet }).id)
        try await owner.revoke(device: try XCTUnwrap(all.first { $0.name == name }).id)
        app.navigationBars["Devices"].buttons.firstMatch.tap()
        openSync()
        XCTAssert(element(containing: "no longer accepts").waitForExistence(timeout: 40))
        shoot("8 revoked")
        disconnect()
        XCTAssert(app.staticTexts["Welcome to Bureau"].waitForExistence(timeout: 10))
    }

    /// As a tapped link does, leaving the app running: `app.open` starts it afresh.
    private func open(_ url: URL) { XCUIDevice.shared.system.open(url) }

    private func element(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func openSync() { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sync'")).firstMatch.tap() }

    private func disconnect() {
        app.buttons["Disconnect…"].tap()
        app.buttons["Disconnect and Erase the Copy Here"].firstMatch.tap()
    }

    private func openSettings() {
        let settings = app.buttons["Settings"].firstMatch
        if !settings.waitForExistence(timeout: 2) {
            // An iPhone shows Today; the lists are a step back. An upright iPad has them in a drawer.
            for title in ["Lists", "Back", "Show Lists"] where app.buttons[title].firstMatch.exists { app.buttons[title].firstMatch.tap(); break }
        }
        XCTAssert(settings.waitForExistence(timeout: 5))
        if !settings.isHittable { app.swipeUp() }
        settings.tap()
        XCTAssert(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    private func shoot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.6)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
