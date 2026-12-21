import XCTest

#if targetEnvironment(simulator)
/// Both layouts use the same loopback concert. Start from a clean simulator
/// when keeping pictures for the store so previous conversations stay out.
final class InboxTests: XCTestCase {
    private let app = XCUIApplication()

    private func concert(_ scene: String, appearance: String) {
        continueAfterFailure = false
        app.launchArguments = ["-silent", "YES", "-offline", "YES", "-name", "Ada", "-story", "YES",
                               "-concert", "YES", "-gallery", scene, "-appearance", appearance]
        app.launch()
    }

    private func shot(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    func testDiscoveryUpdatesTheMap() {
        concert("chats", appearance: "light")
        let reach = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '12 reachable'")).firstMatch
        XCTAssertTrue(reach.waitForExistence(timeout: 18))
        let map = app.descendants(matching: .any).matching(identifier: "network").firstMatch
        if !map.exists {
            // Phones open the map on demand. In the wide layout it is already
            // on screen when we begin discovering other phones.
            XCTAssertLessThan(app.frame.width, 800)
            reach.tap()
        }
        XCTAssertTrue(map.waitForExistence(timeout: 8))
        let updated = expectation(for: NSPredicate(format: "value == '12 devices'"), evaluatedWith: map)
        wait(for: [updated], timeout: 10)
        XCTAssertFalse(app.buttons["Walkie-talkie"].exists)
        shot("network")
    }

    func testShowPathFromConversation() {
        concert("messages", appearance: "dark")
        XCTAssertTrue(app.staticTexts["You got it. Two lemonades!"].firstMatch.waitForExistence(timeout: 20))
        // The beginning of a long chat can be behind the navigation bar.
        // A person must be able to use the title without scrolling away from
        // the latest message, including on the cover display.
        let route = app.buttons["chat-route"].firstMatch
        XCTAssertTrue(route.waitForExistence(timeout: 5))
        XCTAssertTrue(route.isHittable)
        shot("relayed-chat")
        route.tap()
        checkVisiblePath()
        shot("route")
        app.navigationBars["Find people"].buttons["Done"].tap()
        XCTAssertTrue(route.waitForExistence(timeout: 5))
    }

    func testShowPathFromTrail() {
        concert("meetup", appearance: "light")
        XCTAssertTrue(app.staticTexts["See you there!"].firstMatch.waitForExistence(timeout: 20))
        let trail = app.buttons["Kim over Bluetooth, 1 relay"].firstMatch
        XCTAssertTrue(trail.waitForExistence(timeout: 5))
        if trail.frame.minY < app.navigationBars.firstMatch.frame.maxY {
            app.scrollViews.containing(.staticText, identifier: "See you there!").firstMatch.swipeDown()
        }
        trail.tap()
        checkVisiblePath()
    }

    private func checkVisiblePath() {
        let open = app.buttons["Open chat"].firstMatch
        let via = app.staticTexts["Via Nora"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 6))
        XCTAssertTrue(via.waitForExistence(timeout: 6))
        XCTAssertTrue(open.isHittable)
        XCTAssertTrue(via.isHittable)
    }

    func testResizeFollowsTheLatestMessageUntilYouScrollBack() throws {
        let device = XCUIDevice.shared
        device.orientation = .portrait
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        concert("messages", appearance: "dark")
        // On a wide screen the same line can appear in the sidebar preview.
        let last = app.scrollViews.staticTexts["You got it. Two lemonades!"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 20))
        try XCTSkipIf(app.frame.width >= 700, "Use the narrow phone layout for this test.")
        device.orientation = .landscapeLeft
        func visible(_ element: XCUIElement) {
            let e = expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: element)
            wait(for: [e], timeout: 6)
        }
        visible(last)
        shot("landscape-latest")
        app.scrollViews.containing(.staticText, identifier: "You got it. Two lemonades!").firstMatch.swipeDown()
        let latest = app.buttons["Latest message"].firstMatch
        visible(latest)
        latest.tap()
        visible(last)
        device.orientation = .portrait
        visible(last)
        shot("portrait-latest")
    }
}
#endif
