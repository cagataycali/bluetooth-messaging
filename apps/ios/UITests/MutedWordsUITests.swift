import XCTest

#if targetEnvironment(simulator)
final class MutedWordsUITests: XCTestCase {
    func testMuteIncomingTextAndKeepReportAndBlock() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-silent", "YES", "-offline", "YES", "-name", "Ada"]
        let field = app.textFields["Word or phrase"]
        let remove = app.buttons["Remove you said"]
        func openList() {
            app.launch()
            let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
            if allow.waitForExistence(timeout: 2) { allow.tap() }
            let profile = app.buttons["You and the mesh"]
            XCTAssertTrue(profile.waitForExistence(timeout: 6))
            profile.tap()
            let link = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Muted words'")).firstMatch
            for _ in 0..<5 where !link.exists || !link.isHittable { app.swipeUp(velocity: .slow) }
            link.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5))
        }
        func shot(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        openList()
        if remove.exists { remove.tap() }
        field.tap()
        if app.buttons["Continue"].waitForExistence(timeout: 1) { app.buttons["Continue"].tap() }
        field.typeText("you said")
        app.buttons["Add"].tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        shot("muted-words")
        app.terminate()
        app.launch()
        let far = app.buttons.matching(NSPredicate(format: "identifier == 'chat-row' AND label CONTAINS 'Demo: one hop away'")).firstMatch
        XCTAssertTrue(far.waitForExistence(timeout: 10))
        far.tap()
        let composer = app.textFields["Message"].exists ? app.textFields["Message"] : app.textViews["Message"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        if app.buttons["Continue"].waitForExistence(timeout: 1) { app.buttons["Continue"].tap() }
        composer.typeText("Meet at noon")
        app.buttons["Send"].tap()
        let hidden = app.staticTexts["Message hidden"].firstMatch
        XCTAssertTrue(hidden.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Delivered"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["You said: Meet at noon"].exists)
        shot("filtered-chat")
        hidden.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Report"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Block'")).firstMatch.exists)
        XCTAssertFalse(app.buttons["Copy"].exists)
        app.terminate()
        openList()
        remove.tap()
        XCTAssertFalse(remove.exists)
    }
}
#endif
