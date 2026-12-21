import CoreImage
import XCTest

#if targetEnvironment(simulator)
final class AppearanceUITests: XCTestCase {
    private let app = XCUIApplication()
    private let device = XCUIDevice.shared

    override func setUp() {
        continueAfterFailure = false
        app.launchArguments = ["-silent", "YES", "-offline", "YES", "-alone", "YES", "-name", "Ada"]
    }

    override func tearDown() { device.appearance = .light }

    private func openProfile() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 2) { allow.tap() }
        let profile = app.buttons["You and the mesh"]
        // At accessibility sizes the Duo sidebar can fit only the system overflow menu.
        if !profile.waitForExistence(timeout: 4) {
            let more = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'More' OR identifier == 'ellipsis'")).firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 3))
            more.tap()
        }
        let entry = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'You and the mesh'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 4))
        entry.tap()
        XCTAssertTrue(app.buttons["System"].waitForExistence(timeout: 5))
    }

    private func choose(_ name: String) {
        let button = app.buttons[name]
        for _ in 0..<4 where !button.isHittable { app.swipeUp(velocity: .slow) }
        button.tap()
        XCTAssertTrue(button.isSelected)
    }

    // Older iOS versions can report the new system appearance before a sheet redraws.
    private func checkSurface(_ name: String, dark: Bool, deviceChanged: Bool = false) throws {
        let context = CIContext()
        // A second system change in quick succession can take over five seconds on iPad.
        let deadline = Date().addingTimeInterval(deviceChanged ? 12 : 5)
        var rgba = [UInt8](repeating: 0, count: 4)
        var shot: XCUIScreenshot
        repeat {
            Thread.sleep(forTimeInterval: 0.35)
            shot = app.screenshot()
            let image = CIImage(cgImage: try XCTUnwrap(shot.image.cgImage))
            let average = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
            context.render(average, toBitmap: &rgba, rowBytes: 4, bounds: average.extent, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        } while (rgba[1] < 160) != dark && Date() < deadline
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(rgba[1] < 160, dark, "\(name) average color \(rgba)")
    }

    func testAppearanceFollowsSelectionAndPersists() throws {
        app.launch()
        device.appearance = .light
        openProfile()
        choose("Dark")
        try checkSurface("profile-dark", dark: true)
        app.buttons["Done"].tap()
        try checkSurface("chats-dark", dark: true)
        app.terminate()
        app.launch()
        openProfile()
        XCTAssertTrue(app.buttons["Dark"].isSelected)
        try checkSurface("profile-relaunched", dark: true)
        choose("System")
        try checkSurface("profile-follow-light", dark: false)
        device.appearance = .dark
        XCTAssertEqual(device.appearance, .dark)
        try checkSurface("profile-follow-dark", dark: true, deviceChanged: true)
        choose("Light")
        try checkSurface("profile-light", dark: false)
        choose("System")
        try checkSurface("profile-system-dark", dark: true)
        device.appearance = .light
        try checkSurface("profile-system-light", dark: false, deviceChanged: true)
    }

    func testAppearanceWithLargeText() throws {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        device.appearance = .light
        openProfile()
        choose("Dark")
        try checkSurface("profile-large-text", dark: true)
        if !app.buttons["System"].isHittable {
            app.buttons["Done"].tap()
            openProfile()
        }
        choose("System")
    }
}
#endif
