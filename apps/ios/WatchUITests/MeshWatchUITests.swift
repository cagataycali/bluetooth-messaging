import XCTest

#if targetEnvironment(simulator)
/// Run with the iPhone simulator paired, after MeshUITests.testConcert, while the iPhone demo is running.
final class MeshWatchUITests: XCTestCase {
    private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    private func concert(large: Bool = false) -> (XCUIApplication, XCUIElement) {
        continueAfterFailure = false
        let app = XCUIApplication()
        if large { app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"] }
        app.launch()
        let kim = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'watch-chat' AND label CONTAINS 'Kim'")).firstMatch
        // The first WatchConnectivity request can wait for the companion's installation to register.
        XCTAssertTrue(kim.waitForExistence(timeout: 40), "Pair this simulator with the Mesh concert demo on iPhone.")
        XCTAssertFalse(app.staticTexts["Everyone nearby"].exists)
        return (app, kim)
    }

    /// Run against a paired iPhone simulator launched with -program YES -name Ada.
    func testAskProgram() {
        askProgram(dropUpdates: false)
    }

    func testAskProgramWithoutLiveUpdates() {
        askProgram(dropUpdates: true)
    }

    func testAskProgramWithoutReceiptOrLiveUpdates() {
        askProgram(dropUpdates: true, dropReceipt: true)
    }

    private func askProgram(dropUpdates: Bool, dropReceipt: Bool = false) {
        continueAfterFailure = false
        let app = XCUIApplication()
        if dropUpdates { app.launchArguments = ["-dropWatchProgramUpdates", "YES"] }
        if dropReceipt { app.launchArguments += ["-dropWatchProgramReceipt", "YES"] }
        app.launch()
        let station = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Tin Station'")).firstMatch
        XCTAssertTrue(station.waitForExistence(timeout: 40))
        capture(app, "programs")
        station.tap()
        let message = app.buttons["watch-reply"]
        XCTAssertTrue(message.waitForExistence(timeout: 6))
        message.tap()
        let status = app.buttons["Status?"]
        XCTAssertTrue(status.waitForExistence(timeout: 6))
        status.tap()
        app.buttons["watch-send"].tap()
        let allow = app.buttons["watch-program-allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 6))
        capture(app, "program-confirm")
        allow.tap()
        if app.staticTexts["Answering…"].exists { capture(app, "stream") }
        XCTAssertTrue(app.staticTexts["Answer"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["The lab is open until six."].exists)
        capture(app, "answer")
    }

    // Run again with the iPhone simulator launched with -alone YES to check queueing instead.
    func testReplyAtConcert() {
        let (app, kim) = concert()
        let offline = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'No one in range'")).firstMatch.exists
        let words = offline ? "I’m here" : "On my way"
        let receipt = offline ? "Saved on iPhone" : "Delivered"
        capture(app, "recent")
        kim.tap()
        let reply = app.buttons["watch-reply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 6))
        capture(app, "chat")
        reply.tap()
        let suggestion = app.buttons[words]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 6))
        capture(app, "choose")
        let send = app.buttons["watch-send"]
        XCTAssertFalse(send.exists)
        suggestion.tap()
        XCTAssertTrue(send.isEnabled)
        XCTAssertTrue(send.label.contains("Kim"))
        capture(app, "confirm")
        send.tap()
        let latest = app.descendants(matching: .any).matching(identifier: "watch-latest").firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        let match = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", words, receipt)
        wait(for: [expectation(for: match, evaluatedWith: latest)], timeout: 15)
        // The receipt is accessible before watchOS finishes the sheet dismissal animation.
        Thread.sleep(forTimeInterval: 0.7)
        capture(app, offline ? "queued" : "delivered")
    }

    func testKeepAndClearDraft() {
        let (app, kim) = concert(large: true)
        kim.tap()
        let reply = app.buttons["watch-reply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 6))
        capture(app, "reading")
        reply.tap()
        let choice = app.buttons["On my way"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        let send = app.buttons["watch-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        capture(app, "review")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        XCTAssertTrue(reply.label.contains("Edit draft"))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(kim.waitForExistence(timeout: 5))
        XCTAssertTrue(kim.label.contains("Draft"))
        capture(app, "draft")
        kim.tap()
        reply.tap()
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        app.buttons["Clear"].tap()
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        XCTAssertFalse(send.exists)
    }
}
#endif
