import XCTest

/// What Mesh shows and does outside of its own screen: Lock Screen, Dynamic Island and the actions for Siri.
final class OutsideTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    override func setUp() { continueAfterFailure = true }

    @MainActor private func start(_ app: XCUIApplication) {
        // Use the same simulated identity on first install and on subsequent launches.
        app.launchArguments = ["-silent", "YES", "-offline", "YES", "-name", "Ada"]
        app.launch()
        if springboard.buttons["Allow"].waitForExistence(timeout: 4) { springboard.buttons["Allow"].tap() }
    }
    @MainActor private func picture(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
    @MainActor func testLockScreen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        start(app)
        if app.buttons["Emergency"].waitForExistence(timeout: 5) { // otherwise the call of an earlier run goes on
            app.buttons["Emergency"].tap()
            let practice = app.switches["Practice"].firstMatch
            XCTAssertTrue(practice.waitForExistence(timeout: 5))
            if practice.value as? String != "1" {
                practice.switches.firstMatch.exists ? practice.switches.firstMatch.tap() : practice.tap()
            }
            guard practice.value as? String == "1" else { return XCTFail("Practice must be on") }
            app.buttons["I need help"].press(forDuration: 3.6)
            if springboard.buttons["Allow While Using App"].waitForExistence(timeout: 3) { springboard.buttons["Allow While Using App"].tap() }
        }
        sleep(3)
        XCUIDevice.shared.press(.home)
        sleep(3)
        picture("island")
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(2)
        XCUIDevice.shared.press(.home)
        let words = springboard.staticTexts["Practice call active"].firstMatch
        guard words.waitForExistence(timeout: 8) else { return XCTFail("Missing practice Live Activity") }
        XCTAssertFalse(springboard.staticTexts["Your call for help is running"].exists)
        if springboard.staticTexts["Allow Live Activities from Mesh?"].exists {
            springboard.buttons["Allow"].firstMatch.tap()
        }
        sleep(1)
        picture("lock")
        words.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        picture("back")
    }
    /// The simulator has no Siri. The Shortcuts app runs the same actions.
    @MainActor func testShortcuts() throws {
        let app = XCUIApplication()
        start(app)
        sleep(5)
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        for b in ["Continue", "Not Now"] where shortcuts.buttons[b].waitForExistence(timeout: 3) { shortcuts.buttons[b].tap() }
        let any: (String) -> XCUIElement = { shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", $0)).firstMatch }
        let shown: (String) -> Bool = { words in // the answers are drawn by the system, not by the Shortcuts app
            let p = NSPredicate(format: "label CONTAINS %@", words), end = Date().addingTimeInterval(20)
            while Date() < end {
                if self.springboard.descendants(matching: .any).matching(p).firstMatch.exists || shortcuts.descendants(matching: .any).matching(p).firstMatch.exists { return true }
                usleep(300_000)
            }
            return false
        }
        let press: (String) -> Void = { b in
            for a in [self.springboard, shortcuts] where a.buttons[b].firstMatch.waitForExistence(timeout: 4) { a.buttons[b].firstMatch.tap(); return }
            XCTFail("no button \(b)")
        }
        XCTAssertTrue(shortcuts.buttons["Mesh"].waitForExistence(timeout: 8))
        shortcuts.buttons["Mesh"].tap()
        XCTAssertTrue(any("Who is nearby").waitForExistence(timeout: 5))
        any("Who is nearby").tap()
        XCTAssertTrue(shown("Through others: Demo: one hop away"))
        press("Done")

        any("I am safe").tap()
        XCTAssertTrue(shown("Tell the people you have a chat with"))
        picture("shortcuts-1-safe")
        press("Send")
        XCTAssertTrue(shown("One phone nearby has it"))
        press("Done")

        XCTAssertFalse(any("Demo: one hop away").exists, "tiles with names can go to somebody else, see MeshShortcuts")
        any("Send a message").tap()
        XCTAssertTrue(shown("Who is it for?"))
        picture("shortcuts-1-who")
        for a in [springboard, shortcuts] { let b = a.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Demo: one hop away'")).firstMatch; if b.exists { b.tap(); break } }
        XCTAssertTrue(shown("What do you want to say?"))
        for a in [springboard, shortcuts] { let f = a.textFields.firstMatch.exists ? a.textFields.firstMatch : a.textViews.firstMatch; if f.exists, f.isHittable, f.label != "Search" { f.tap(); f.typeText("Hello"); break } }
        for a in [springboard, shortcuts] where a.buttons["Continue"].exists { a.buttons["Continue"].tap() } // the keyboard introduces itself
        picture("shortcuts-2-text")
        press("Done")
        XCTAssertTrue(shown("with Demo: one hop away yet") || shown("to Demo: one hop away?"))
        picture("shortcuts-3-question")
        press("Send")
        XCTAssertTrue(shown("Demo: one hop away has it."))
        picture("shortcuts-4-sent")
        press("Done")

        any("Walkie-talkie").exists ? any("Walkie-talkie").tap() : any("Walkie").tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(app.buttons["talk"].waitForExistence(timeout: 8))
        picture("shortcuts-5-talk")
    }
}
