import CoreLocation
import UIKit
import XCTest

/// Runs in the simulator against the in-process demo peers.
final class MeshUITests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 37.3349, longitude: -122.009))
    }
    override func tearDown() { XCUIDevice.shared.appearance = .light }

    private func openTinStation(_ app: XCUIApplication, longHistory: Bool = false) {
        let jump = app.buttons["show-programs"]
        let station = app.buttons["program-row"].firstMatch
        // iPadOS 18 can include the offscreen sidebar gutter in a landscape row's frame.
        // Its visible title still has a valid activation point.
        func target() -> XCUIElement {
            station.frame.minX < app.frame.minX ? station.staticTexts["Tin Station"] : station
        }
        if longHistory {
            XCTAssertTrue(jump.waitForExistence(timeout: 10))
            XCTAssertGreaterThanOrEqual(jump.frame.height, 44)
            shot(app, "program-jump")
            jump.tap()
            XCTAssertTrue(station.waitForExistence(timeout: 6))
            XCTAssertTrue(target().isHittable)
            shot(app, "program-list")
        } else {
            // A previous conversation or the accessibility font can fill the first screen.
            for _ in 0..<4 {
                if station.waitForExistence(timeout: 2), target().isHittable,
                   station.frame.midY < app.frame.maxY - 44 { break }
                if jump.exists && jump.isHittable { jump.tap() } else { app.swipeUp() }
            }
            XCTAssertTrue(station.waitForExistence(timeout: 6))
            XCTAssertTrue(target().isHittable)
        }
        XCTAssertTrue(station.label.contains("Tin Station"))
        if app.launchArguments.contains("-programVoice") {
            XCTAssertTrue(station.label.contains("Voice"))
            XCTAssertTrue(station.label.contains("Photos"))
        }
        target().tap()
    }

    private func approveProgram(_ app: XCUIApplication, label: String) {
        let allow = app.buttons["program-allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 6))
        XCTAssertEqual(allow.label, label)
        XCTAssertTrue(app.staticTexts["Share with this program?"].exists)
        XCTAssertTrue(app.staticTexts["Tin Station"].exists)
        shot(app, "program-confirm")
        allow.tap()
    }

    func testProgramCancelNoteAndResetSharing() {
        let app = XCUIApplication()
        app.launchArguments = ["-program", "YES", "-name", "Ada", "-silent", "YES"]
        app.launch()
        openTinStation(app)
        let suggestion = app.buttons["What can you help me with?"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 6))
        suggestion.tap()
        if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        let send = app.buttons["Send note"]
        send.tap()
        let cancel = app.buttons["program-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 6))
        let copyID = app.buttons["Copy program ID"]
        XCTAssertTrue(copyID.waitForExistence(timeout: 4))
        let address = copyID.value as? String ?? ""
        XCTAssertTrue(address.hasPrefix("btm:") && address.count == 36)
        XCTAssertGreaterThanOrEqual(copyID.frame.height, 44)
        copyID.tap()
        XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 3))
        XCTAssertTrue(cancel.exists)
        cancel.tap()
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields.firstMatch.value as? String, "What can you help me with?")
        XCTAssertFalse(app.staticTexts["Note delivered to device"].exists)
        send.tap()
        approveProgram(app, label: "Allow and send note")
        XCTAssertTrue(app.staticTexts["Note delivered to device"].waitForExistence(timeout: 10))
        app.buttons["Program details"].tap()
        let reset = app.buttons["Ask before sharing again"]
        let block = app.buttons["Block Tin Station"]
        XCTAssertTrue(app.navigationBars["Program details"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["Copy program ID"].value as? String, address)
        // On a short phone the list can create Report before the last row is on screen.
        for _ in 0..<3 where !block.exists || !block.isHittable { app.swipeUp() }
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Report"].exists)
        XCTAssertTrue(block.isHittable)
        shot(app, "program-details")
        reset.tap()
        app.buttons["Done"].tap()
        let message = app.textFields.firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        message.tap()
        message.typeText("Another question")
        app.buttons["Ask"].tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 6))
        cancel.tap()
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertEqual(message.value as? String, "Another question")
    }

    func testProgramCancelVoiceWithLargeText() {
        let app = XCUIApplication()
        app.launchArguments = ["-program", "YES", "-programVoice", "YES", "-name", "Ada", "-silent", "YES",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        XCUIDevice.shared.appearance = .dark
        app.launch()
        openTinStation(app)
        let voice = app.buttons["Talk via OpenAI"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        voice.tap()
        let cancel = app.buttons["program-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["program-microphone"].exists)
        shot(app, "program-confirm-large")
        let allow = app.buttons["program-allow"]
        let decline = app.buttons["program-decline"]
        let form = app.scrollViews["program-permission"]
        XCTAssertTrue(form.waitForExistence(timeout: 5))
        for _ in 0..<6 {
            if decline.exists && decline.isHittable && decline.frame.maxY <= form.frame.maxY + 1 { break }
            form.swipeUp()
        }
        XCTAssertTrue(allow.isHittable)
        XCTAssertTrue(decline.isHittable)
        XCTAssertLessThanOrEqual(decline.frame.maxY, form.frame.maxY + 1)
        shot(app, "program-confirm-large-action")
        decline.tap()
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["program-microphone"].exists)
        XCTAssertFalse(app.staticTexts["Answer"].exists)
    }

    private func openProgramVoice(mic: String, large: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-program", "YES", "-programVoice", "YES", "-name", "Ada", "-silent", "YES",
                               "-programMicrophone", mic]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] }
        app.launch()
        openTinStation(app)
        let voice = app.buttons["Talk via OpenAI"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        voice.tap()
        XCTAssertTrue(app.buttons["program-cancel"].waitForExistence(timeout: 5))
        let allow = app.buttons["program-allow"]
        for _ in 0..<5 where !allow.exists || !allow.isHittable { app.swipeUp() }
        allow.tap()
        return app
    }

    func testProgramMicrophoneGrantInLandscapeWithLargeText() {
        let app = openProgramVoice(mic: "ask", large: true)
        let enable = app.buttons["program-enable-microphone"]
        XCTAssertTrue(enable.waitForExistence(timeout: 5))
        let mic = app.buttons["program-microphone"]
        XCTAssertFalse(mic.exists)
        shot(app, "program-enable-mic")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(enable.isHittable)
        shot(app, "program-enable-landscape")
        enable.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 6))
        let camera = app.buttons["program-voice-camera"]
        XCTAssertTrue(camera.isHittable)
        XCTAssertTrue(mic.isHittable)
        XCTAssertFalse(mic.frame.intersects(camera.frame))
        XCTAssertFalse(app.staticTexts["Voice message"].exists)
        shot(app, "program-mic-landscape")
        mic.press(forDuration: 1.2)
        let answer = app.staticTexts["Your voice came through one relay. The lab closes at six."]
        XCTAssertTrue(answer.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Answer"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Done"].isHittable)
        shot(app, "program-caption-landscape")
    }

    func testProgramMicrophoneDenialOffersSettingsWithoutRecording() {
        let app = openProgramVoice(mic: "decline")
        let enable = app.buttons["program-enable-microphone"]
        XCTAssertTrue(enable.waitForExistence(timeout: 5))
        enable.tap()
        let settings = app.buttons["program-microphone-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertTrue(settings.isHittable)
        XCTAssertFalse(app.buttons["program-microphone"].exists)
        XCTAssertFalse(app.staticTexts["Voice message"].exists)
        shot(app, "program-denied")
        app.buttons["Done"].tap()
        let voice = app.buttons["Talk via OpenAI"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        voice.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 6))
        XCTAssertFalse(enable.exists)
    }

    private func composeWithPhoto(_ text: String, landscape: Bool) -> XCUIApplication {
        let orientation = landscape ? "landscape" : "portrait"
        XCUIDevice.shared.orientation = .portrait
        let app = openProgramVoice(mic: "ready", large: true)
        let camera = app.buttons["program-voice-camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 5))
        if landscape {
            addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
            XCUIDevice.shared.orientation = .landscapeLeft
            // The window can rotate before the presented voice sheet finishes resizing.
            let deadline = Date().addingTimeInterval(6)
            var previous = CGRect.null
            repeat {
                let bounds = app.frame, frame = camera.frame
                if bounds.width > bounds.height && bounds.contains(frame) && frame == previous { break }
                previous = frame
                Thread.sleep(forTimeInterval: 0.3)
            } while Date() < deadline
        }
        XCTAssertEqual(app.frame.width > app.frame.height, landscape)
        XCTAssertTrue(camera.isHittable)
        camera.tap()
        let shutter = app.buttons["Take photo"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 5))
        shot(app, "program-camera-" + orientation)
        XCTAssertTrue(shutter.isHittable)
        XCTAssertTrue(app.buttons["Cancel"].isHittable)
        XCTAssertTrue(app.buttons["Switch camera"].isHittable)
        shutter.tap()
        let mic = app.buttons["program-microphone"]
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        shot(app, "program-voice-photo-" + orientation)
        XCTAssertTrue(mic.isHittable)
        app.buttons["Done"].tap()
        let remove = app.buttons["Remove photo"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Voice message"].exists)
        shot(app, "program-photo-" + orientation)
        let message = app.textFields.firstMatch
        message.tap()
        if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        message.typeText(text)
        shot(app, "program-keyboard-" + orientation)
        let keyboard = app.keyboards.firstMatch
        let bar = app.navigationBars.firstMatch
        for control in [remove, message, app.buttons["Ask"], app.buttons["Talk via OpenAI"]] {
            XCTAssertTrue(control.isHittable, control.label)
            if keyboard.exists { XCTAssertFalse(control.frame.intersects(keyboard.frame), control.label) }
            XCTAssertFalse(control.frame.intersects(bar.frame), control.label)
        }
        return app
    }

    func testProgramLandscapePhotoAndKeyboardWithLargeText() {
        let app = composeWithPhoto("What is the color?", landscape: true)
        app.buttons["Remove photo"].tap()
        XCTAssertEqual(app.textFields.firstMatch.value as? String, "What is the color?")
        XCTAssertFalse(app.staticTexts["Answer"].exists)
    }

    func testProgramPortraitPhotoAndKeyboardWithLargeText() {
        let app = composeWithPhoto("Can you describe the color, size, and position of the ball in my photo?", landscape: false)
        app.buttons["Ask"].tap()
        XCTAssertTrue(app.staticTexts["In your photo"].waitForExistence(timeout: 12))
    }

    func testProgramVoiceDismissalKeepsCaptions() {
        let app = openProgramVoice(mic: "ready")
        let mic = app.buttons["program-microphone"]
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        mic.press(forDuration: 0.65)
        app.buttons["Done"].tap()
        let answer = app.staticTexts["Your voice came through one relay. The lab closes at six."]
        XCTAssertTrue(answer.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Answer"].waitForExistence(timeout: 5))
        XCTAssertFalse(mic.exists)
        XCTAssertTrue(app.buttons["program-read-aloud"].waitForExistence(timeout: 4))
        app.buttons["Talk via OpenAI"].tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["program-read-aloud"].exists)
        XCTAssertTrue(answer.exists)
        XCTAssertEqual(mic.label, "Hold to talk")
    }

    func testProgramMicrophoneRetryPreservesPhotoUntilFreshHold() {
        let app = openProgramVoice(mic: "unavailable")
        let camera = app.buttons["program-voice-camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 5))
        camera.tap()
        let shutter = app.buttons["Take photo"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 5))
        shutter.tap()
        let remove = app.buttons.matching(NSPredicate(format: "label == 'Remove photo'")).firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        let mic = app.buttons["program-microphone"]
        mic.press(forDuration: 0.6)
        let retry = app.buttons["program-microphone-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        shot(app, "program-no-microphone")
        XCTAssertTrue(remove.isHittable)
        XCTAssertFalse(app.staticTexts["Voice message"].exists)
        retry.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        XCTAssertTrue(remove.isHittable)
        XCTAssertFalse(app.staticTexts["Voice message"].exists)
        mic.tap()
        XCTAssertTrue(remove.isHittable, "A tap should keep the photo local until an intentional hold.")
        XCTAssertFalse(app.staticTexts["Voice message"].exists)
        mic.press(forDuration: 1.2)
        XCTAssertTrue(app.staticTexts["I can hear you and see a yellow ball on the striped background."].waitForExistence(timeout: 12))
        XCTAssertFalse(remove.exists)
    }

    func testProgramVoice() {
        let app = XCUIApplication()
        app.launchArguments = ["-program", "YES", "-programVoice", "YES", "-name", "Ada", "-silent", "YES"]
        app.launch()
        openTinStation(app)
        let voice = app.buttons["Talk via OpenAI"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        shot(app, "program-welcome")
        voice.tap()
        approveProgram(app, label: "Allow and open Voice")
        let warning = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Bluetooth encryption ends'")).firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["Camera"].exists)
        XCTAssertFalse(app.switches["Live typing"].exists)
        shot(app, "program-voice")
        let mic = app.buttons["program-microphone"]
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        mic.press(forDuration: 1.2)
        XCTAssertTrue(app.staticTexts["Answer"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Your voice came through one relay. The lab closes at six."].exists)
        shot(app, "program-caption")
        app.buttons["Done"].tap()
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Your voice came through one relay. The lab closes at six."].exists)
    }

    /// Follow the same concert as the chat gallery. A loopback station only
    /// responds to an actual JPEG and, in Voice, a matching Opus transmission.
    func testConcertProgram() {
        let app = XCUIApplication()
        app.launchArguments = ["-program", "YES", "-programVoice", "YES", "-gallery", "festival",
                               "-silent", "YES", "-offline", "YES", "-name", "Ada", "-appearance", "system"]
        let device = XCUIDevice.shared
        device.appearance = .light
        let onPad = UIDevice.current.userInterfaceIdiom == .pad
        if onPad { device.orientation = .landscapeLeft }
        addTeardownBlock {
            XCUIDevice.shared.appearance = .light
            if onPad { XCUIDevice.shared.orientation = .portrait }
        }
        app.launch()
        XCTAssertTrue(app.buttons["program-row"].firstMatch.waitForExistence(timeout: 14))
        openTinStation(app)
        func poster(_ camera: XCUIElement) {
            XCTAssertTrue(camera.waitForExistence(timeout: 6))
            camera.tap()
            let shutter = app.buttons["Take photo"]
            XCTAssertTrue(shutter.waitForExistence(timeout: 6))
            shutter.tap()
            XCTAssertTrue(app.buttons["Remove photo"].waitForExistence(timeout: 5))
        }
        poster(app.buttons["Camera"])
        app.buttons["Ask"].tap()
        approveProgram(app, label: "Allow and send photo")
        XCTAssertTrue(app.staticTexts["Answer"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["River Nights"].exists)
        shot(app, "festival-photo")
        device.appearance = .dark
        app.buttons["Talk via OpenAI"].tap()
        let mic = app.buttons["program-microphone"]
        XCTAssertTrue(mic.waitForExistence(timeout: 8))
        poster(app.buttons["program-voice-camera"])
        XCTAssertTrue(mic.isEnabled)
        shot(app, "festival-hold")
        mic.press(forDuration: 1.4)
        let answer = app.staticTexts["The first band starts at 8 PM on the Main Stage. Gates open at 6:30 PM."]
        XCTAssertTrue(answer.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Answer"].waitForExistence(timeout: 6))
        shot(app, "festival-voice")
        XCTAssertTrue(mic.waitForExistence(timeout: 10))
        shot(app, "festival-reply")
        app.buttons["Done"].tap()
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        shot(app, "festival-history")
    }

    func testProgramCamera() {
        XCUIDevice.shared.appearance = .dark
        let app = XCUIApplication()
        app.launchArguments = ["-program", "YES", "-programVoice", "YES", "-name", "Ada", "-silent", "YES"]
        app.launch()
        openTinStation(app)
        func attach(voice: Bool = false) {
            let camera = app.buttons[voice ? "program-voice-camera" : "Camera"]
            XCTAssertTrue(camera.waitForExistence(timeout: 5))
            camera.tap()
            let shutter = app.buttons["Take photo"]
            XCTAssertTrue(shutter.waitForExistence(timeout: 5))
            shot(app, "program-camera")
            shutter.tap()
            XCTAssertTrue(app.buttons["Remove photo"].waitForExistence(timeout: 5))
        }
        attach()
        XCTAssertFalse(app.buttons["Send note"].exists)
        app.buttons["View photo"].tap()
        XCTAssertTrue(app.buttons["Close photo"].waitForExistence(timeout: 5))
        shot(app, "program-review")
        app.buttons["Close photo"].tap()
        app.buttons["Remove photo"].tap()
        XCTAssertFalse(app.buttons["Ask"].isEnabled)
        attach()
        app.buttons["Ask"].tap()
        let cancel = app.buttons["program-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 6))
        XCTAssertTrue(app.images["One attached photo"].exists)
        cancel.tap()
        XCTAssertTrue(app.buttons["Remove photo"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Answer"].exists)
        app.buttons["Ask"].tap()
        approveProgram(app, label: "Allow and send photo")
        XCTAssertTrue(app.staticTexts["Answer"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["In your photo"].exists)
        XCTAssertTrue(app.staticTexts["A yellow ball sits against a striped background."].exists)
        shot(app, "program-photo-answer")
        app.buttons["Talk via OpenAI"].tap()
        XCTAssertTrue(app.buttons["program-microphone"].waitForExistence(timeout: 5))
        attach(voice: true)
        shot(app, "program-voice-photo")
        app.buttons["program-microphone"].press(forDuration: 1.3)
        let answer = app.staticTexts["I can hear you and see a yellow ball on the striped background."]
        XCTAssertTrue(answer.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Answer"].waitForExistence(timeout: 5))
        shot(app, "program-voice-photo-answer")
        app.buttons["Done"].tap()
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        shot(app, "program-history-dark")
    }

    func testProgramFromChatKeepsPersonalDraftSeparate() {
        let app = XCUIApplication()
        app.launchArguments = ["-program", "YES", "-programVoice", "YES", "-programLate", "YES", "-name", "Ada", "-silent", "YES"]
        app.launch()
        chatRow(app, "Demo: one hop away").tap()
        let chat = app.textFields.firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5))
        chat.tap()
        if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        chat.typeText("Personal draft")
        let shortcut = app.buttons["Open program"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 14))
        shot(app, "program-in-chat")
        shortcut.tap()
        XCTAssertTrue(app.buttons["Talk via OpenAI"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Ask"].isEnabled)
        XCTAssertFalse(app.textFields.firstMatch.value as? String == "Personal draft")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(shortcut.waitForExistence(timeout: 6))
        XCTAssertEqual(chat.value as? String, "Personal draft")
    }

    func testProgram() {
        let app = XCUIApplication()
        app.launchArguments = ["-program", "YES", "-name", "Ada", "-silent", "YES", "-hideWatchChats", "NO", "-gallery", "history"]
        app.launch()
        for _ in 0..<3 {
            let deny = springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Allow' AND label BEGINSWITH 'Don'")).firstMatch
            if deny.waitForExistence(timeout: 2) { deny.tap() }
        }
        openTinStation(app, longHistory: true)
        let message = app.textFields.firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Talk via OpenAI"].exists)
        XCTAssertFalse(app.buttons["program-read-aloud"].exists)
        message.tap()
        if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        message.typeText("When does the lab close?")
        app.buttons["Ask"].tap()
        approveProgram(app, label: "Allow and ask")
        if app.staticTexts["Answering…"].exists { shot(app, "program-stream") }
        XCTAssertTrue(app.staticTexts["Answer"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["The lab is open until six."].exists)
        shot(app, "program-answer")
        let read = app.buttons["program-read-aloud"]
        XCTAssertTrue(read.waitForExistence(timeout: 4))
        XCTAssertEqual(read.label, "Read answer aloud")
        XCTAssertTrue(read.isHittable)
        read.tap()
        let stop = app.buttons["program-reader-stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertTrue(stop.isHittable)
        shot(app, "program-reading")
        stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
        XCTAssertEqual(read.label, "Read answer aloud")
        XCTAssertTrue(app.staticTexts["The lab is open until six."].exists)
        read.tap()
        let voice = app.buttons["program-reader-voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 4))
        voice.tap()
        let automatic = app.buttons["reader-auto"]
        XCTAssertTrue(automatic.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["reader-voice"].firstMatch.exists)
        shot(app, "program-voice-options")
        automatic.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 6))
        stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == 'The lab is open until six.'")).count, 1)
    }

    private let looks = [("light", false, false), ("dark", true, false), ("large", false, true)]

    /// Starts the app past its setup. `silent` keeps the demo voices off the loudspeaker of this computer.
    private func launch(dark: Bool = false, large: Bool = false, people: Int = 0, offline: Bool = false, emergency: Bool = false, closedAfter: Int = 0) -> XCUIApplication {
        XCUIDevice.shared.appearance = dark ? .dark : .light
        let app = XCUIApplication()
        app.launchArguments = ["-silent", "YES", "-people", "\(people)"]
        if offline { app.launchArguments += ["-offline", "YES"] }
        if emergency { app.launchArguments += ["-emergency", "YES"] }
        if closedAfter > 0 { app.launchArguments += ["-closedAfter", "\(closedAfter)"] }
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] }
        app.launch()
        XCUIDevice.shared.appearance = dark ? .dark : .light // once more: before the launch it is sometimes ignored
        if app.buttons["Get started"].waitForExistence(timeout: 2) { app.buttons["Get started"].tap() }
        let name = app.textFields["Your name"]
        if name.waitForExistence(timeout: 3) {
            name.tap(); name.typeText("Ada"); app.buttons["Start messaging"].tap()
            if springboard.buttons["Allow"].waitForExistence(timeout: 5) { springboard.buttons["Allow"].tap() }
        }
        return app
    }
    @discardableResult
    private func find(_ app: XCUIApplication, _ text: String, timeout: Double = 10) -> XCUIElement {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(e.waitForExistence(timeout: timeout), "missing: \(text)")
        return e
    }

    /// A practice call may still be pinned above the chat with the same person.
    @discardableResult
    private func chatRow(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'chat-row' AND label CONTAINS %@", name)).firstMatch
        // SwiftUI only creates rows close to the screen. An alert and large
        // text can use the entire first screen on a small phone.
        for _ in 0..<6 {
            if row.waitForExistence(timeout: 2) { return row }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(row.waitForExistence(timeout: 3), "missing chat with \(name)")
        return row
    }

    /// The public room has voice only, and what plays while it is closed stays silent and leaves a line in the chat.
    func testPublicVoiceAndMissedCalls() {
        for (look, dark, large) in looks {
            let app = launch(dark: dark, large: large)
            chatRow(app, "Everyone nearby").tap()
            app.buttons["Walkie-talkie"].firstMatch.tap()
            let talk = app.buttons["talk"]
            XCTAssertTrue(talk.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["Camera"].exists); XCTAssertFalse(app.staticTexts["Live typing"].exists)
            talk.press(forDuration: 1.5)
            wait(for: [expectation(for: NSPredicate(format: "label == 'Demo: one hop away is talking'"), evaluatedWith: talk)], timeout: 8)
            sleep(1)
            shot(app, "public-\(look)-1-listening")
            app.buttons["Done"].tap()
            _ = find(app, "Listen")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            chatRow(app, "Demo: next to you").tap()
            let field = app.textFields["Message"].exists ? app.textFields["Message"] : app.textViews["Message"]
            field.tap(); field.typeText("Call me"); app.buttons["Send"].tap()
            XCTAssertTrue(app.buttons["Listen"].waitForExistence(timeout: 8))
            shot(app, "public-\(look)-2-talking-in-chat")
            _ = find(app, "talked on the walkie-talkie")
            XCTAssertTrue(app.buttons["Listen"].waitForNonExistence(timeout: 10))
            shot(app, "public-\(look)-3-missed")
            app.terminate()
        }
    }
    func testNetwork() {
        for (look, dark, large) in looks {
            for people in look == "large" ? [10] : [0, 10, 58] {
                let app = launch(dark: dark, large: large, people: people)
                _ = chatRow(app, "Everyone nearby")
                app.buttons["Find people"].tap()
                app.buttons["Network"].tap()
                _ = find(app, "\(people + 2) people, ", timeout: 30)
                sleep(4)
                shot(app, "network-\(look)-\(people + 2)")
                let drawing = app.descendants(matching: .any)["network"], open = app.buttons["Open chat"]
                for k in 1...14 where !open.exists { drawing.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5 - Double(k) * 0.033)).tap(); _ = open.waitForExistence(timeout: 0.3) }
                XCTAssertTrue(open.exists)
                shot(app, "network-\(look)-\(people + 2)-touched")
                open.tap()
                XCTAssertTrue(app.buttons["Walkie-talkie"].firstMatch.waitForExistence(timeout: 5))
                app.terminate()
            }
        }
    }
    /// Only ever with practice, and only against the demo peers inside this process.
    /// The three seconds must not depend on the animation. Needs Reduce Motion in the simulator:
    /// xcrun simctl spawn <simulator> defaults write com.apple.Accessibility ReduceMotionEnabled -bool YES
    func testHoldWithReducedMotion() throws {
        try XCTSkipUnless(UIAccessibility.isReduceMotionEnabled, "Reduce Motion is off")
        let app = launch()
        _ = chatRow(app, "Demo: next to you")
        app.buttons["Emergency"].tap()
        allowLocation()
        let practice = app.switches["Practice"]
        scroll(app, to: practice); practice.switches.firstMatch.exists ? practice.switches.firstMatch.tap() : practice.tap()
        XCTAssertEqual(practice.value as? String, "1") // never without it
        let help = app.buttons["I need help"]
        for _ in 0..<4 where !help.isHittable { app.swipeDown() }
        for short in [0.1, 1, 2] {
            help.press(forDuration: short)
            XCTAssertFalse(app.staticTexts["Your call for help"].waitForExistence(timeout: 4), "\(short) seconds are not enough")
        }
        help.press(forDuration: 3.4)
        XCTAssertTrue(app.staticTexts["Your call for help"].waitForExistence(timeout: 3))
        XCTAssertTrue(find(app, "Practice. This is not a real emergency.").exists)
        shot(app, "emergency-reduced-motion")
        let end = app.buttons["End the practice"]
        scroll(app, to: end)
        end.tap()
        app.buttons["End the practice now"].firstMatch.tap()
        XCTAssertTrue(app.buttons["I need help"].waitForExistence(timeout: 5))
    }
    func testEmergencyPractice() {
        for (look, dark, large) in looks {
            var app = launch(dark: dark, large: large)
            // A chat with one of them, because "I am safe" is only shown to those who know the person.
            chatRow(app, "Demo: next to you").tap()
            let field = app.textFields["Message"].exists ? app.textFields["Message"] : app.textViews["Message"]
            field.tap(); field.typeText("Hello"); app.buttons["Send"].tap()
            _ = find(app, "You said: Hello")
            app.terminate()

            // Others call, and one of them is safe.
            app = launch(dark: dark, large: large, emergency: true)
            let call = find(app, "Demo: one hop away needs help", timeout: 20)
            sleep(6) // until the notification is gone
            shot(app, "emergency-\(look)-1-list")
            call.tap()
            allowLocation()
            _ = find(app, " south-east of you", timeout: 20)
            shot(app, "emergency-\(look)-2-call")
            scroll(app, to: app.buttons["On my way"]); app.buttons["On my way"].tap()
            _ = find(app, "Sent")
            shot(app, "emergency-\(look)-3-answered")
            app.buttons["Done"].firstMatch.tap()
            find(app, "Practice: is safe").tap()
            _ = find(app, "Demo: next to you is safe")
            sleep(1)
            shot(app, "emergency-\(look)-4-safe-in-chat")
            app.navigationBars.buttons.element(boundBy: 0).tap()

            // Our own call. Practice is switched on first, and checked.
            app.buttons["Emergency"].tap()
            sleep(1)
            shot(app, "emergency-\(look)-5-choices")
            let practice = app.switches["Practice"]
            scroll(app, to: practice); practice.switches.firstMatch.exists ? practice.switches.firstMatch.tap() : practice.tap()
            XCTAssertEqual(practice.value as? String, "1")
            let help = app.buttons["I need help"]
            for _ in 0..<4 where !help.isHittable { app.swipeDown() }
            XCTAssertTrue(find(app, "Practice. This is not a real emergency.").exists)
            help.press(forDuration: 1)
            XCTAssertFalse(app.staticTexts["Your call for help"].exists, "one second is not enough")
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'I am safe'")).firstMatch.tap()
            _ = find(app, "Practice: you said at")
            shot(app, "emergency-\(look)-6-practice")
            for _ in 0..<4 where !help.isHittable { app.swipeDown() }
            help.press(forDuration: 3.4)
            XCTAssertTrue(app.staticTexts["Your call for help"].waitForExistence(timeout: 3))
            _ = find(app, "Passed to 1 phone")
            _ = find(app, "Demo: next to you is on the way, about 10 minutes", timeout: 12)
            sleep(5)
            shot(app, "emergency-\(look)-7-mine")
            let hurt = app.buttons["Hurt"]
            scroll(app, to: hurt); hurt.tap()
            XCTAssertTrue(hurt.isSelected)
            shot(app, "emergency-\(look)-8-details")
            let end = app.buttons["End the practice"]
            scroll(app, to: end)
            shot(app, "emergency-\(look)-9-end")
            end.tap(); app.buttons["End the practice now"].firstMatch.tap()
            XCTAssertTrue(app.buttons["I need help"].waitForExistence(timeout: 5))
            app.terminate()
        }
    }
    private func scroll(_ app: XCUIApplication, to e: XCUIElement) {
        for _ in 0..<8 where !e.exists || !e.isHittable { app.swipeUp(velocity: .slow) }
    }

    /// The statistics are labels, not controls. Check their position instead of hit testing.
    private func revealStatistic(_ app: XCUIApplication, _ label: String) {
        let item = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        let visible = app.frame.insetBy(dx: 0, dy: 106)
        for _ in 0..<6 {
            if item.exists && visible.intersects(item.frame) { return }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(item.exists && visible.intersects(item.frame), "\(label) should be visible")
    }

    /// Swiped away: the planned notification still comes.
    func testClosedReminder() {
        let app = launch(closedAfter: 8)
        _ = chatRow(app, "Everyone nearby")
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.terminate()
        XCTAssertTrue(springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Mesh may be closed'")).firstMatch.waitForExistence(timeout: 20))
    }
    /// A public message that nobody took waits, and says so.
    func testStatusAndPublicMessage() {
        for (look, dark, large) in looks {
            let app = launch(dark: dark, large: large)
            chatRow(app, "Everyone nearby").tap()
            let field = app.textFields["Message everyone"].exists ? app.textFields["Message everyone"] : app.textViews["Message everyone"]
            field.tap(); field.typeText("Is anybody there?"); app.buttons["Send"].tap()
            _ = find(app, "Passed to 1 phone")
            shot(app, "public-message-\(look)")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            app.buttons["You and the mesh"].tap()
            revealStatistic(app, "Packets passed on for others")
            shot(app, "status-\(look)")
            app.terminate()
        }
    }
    private func allowLocation() {
        if springboard.buttons["Allow While Using App"].waitForExistence(timeout: 3) { springboard.buttons["Allow While Using App"].tap() }
    }
    func testPlaces() {
        for (look, dark, large) in looks {
            for offline in [false, true] {
                // Somewhere else each time, because pictures of places that were seen before are kept.
                XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: (offline ? 37.8199 : 37.3349) + (dark ? 0.004 : large ? 0.008 : 0), longitude: offline ? -122.4783 : -122.009))
                let app = launch(dark: dark, large: large, offline: offline), name = "place-\(look)" + (offline ? "-offline" : "")
                chatRow(app, "Demo: next to you").tap()
                app.buttons["Attach"].tap(); app.buttons["Location"].tap()
                allowLocation()
                _ = find(app, "Accurate to about", timeout: 20)
                sleep(3)
                let map = app.maps.firstMatch, choose = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Send this place'")).firstMatch
                map.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6)).press(forDuration: 0.1, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3)), withVelocity: .slow, thenHoldForDuration: 0.3)
                sleep(3)
                shot(app, name + "-1-choose")
                let before = choose.label
                XCTAssertTrue(before.hasSuffix("south-east of you"), before)
                let field = app.textFields["Label, such as Meeting point"]
                field.tap(); field.typeText("Water tap")
                sleep(1)
                XCTAssertEqual(choose.label, before, "the keyboard must not move the place")
                field.typeText("\n")
                choose.tap()
                let theirs = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Location: Meeting point'"))
                XCTAssertTrue(theirs.firstMatch.waitForExistence(timeout: 10))
                XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Location: Water tap' AND label CONTAINS ' of you'")).firstMatch.waitForExistence(timeout: 10))
                sleep(4)
                XCTAssertTrue(theirs.element(boundBy: theirs.count - 1).isHittable, "the chat follows new messages")
                shot(app, name + "-2-chat")
                theirs.element(boundBy: theirs.count - 1).tap()
                XCTAssertTrue(app.buttons["Show on compass"].waitForExistence(timeout: 5))
                sleep(4)
                shot(app, name + "-3-full")
                app.buttons["Copy coordinates"].tap(); XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 3))
                app.buttons["Show on compass"].tap()
                _ = find(app, "Shared place")
                sleep(1)
                shot(app, name + "-4-compass")
                app.navigationBars["Find people"].buttons["Done"].tap()
                if !offline { app.buttons["Drawing"].tap(); sleep(1); shot(app, name + "-5-drawing") }
                app.buttons["Done"].firstMatch.tap()
                app.navigationBars.buttons.element(boundBy: 0).tap()
                XCTAssertTrue(app.staticTexts["Location: Meeting point"].waitForExistence(timeout: 5), "chat list")
                chatRow(app, "Everyone nearby").tap()
                app.buttons["Attach"].tap(); app.buttons["Location"].tap()
                _ = find(app, "Everyone in the mesh will see this place.")
                sleep(2)
                shot(app, name + "-6-public")
                app.terminate()
            }
        }
    }
    func testCompass() {
        for (look, dark, large) in looks {
            let app = launch(dark: dark, large: large, people: 8)
            _ = chatRow(app, "Everyone nearby")
            app.buttons["Find people"].tap()
            allowLocation()
            _ = find(app, " m north-east", timeout: 20)
            sleep(3)
            shot(app, "compass-\(look)")
            app.terminate()
        }
    }
    private func enable(_ label: String, in app: XCUIApplication) {
        let row = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let control = row.switches.firstMatch.exists ? row.switches.firstMatch : row
        scroll(app, to: control)
        if control.value as? String != "1" { control.tap() }
        XCTAssertEqual(control.value as? String, "1")
    }

    func testWalkieTalkie() {
        for (look, dark, large) in looks {
            let app = launch(dark: dark, large: large)
            chatRow(app, "Demo: next to you").tap()
            app.buttons["Walkie-talkie"].firstMatch.tap()
            let talk = app.buttons["talk"]
            XCTAssertTrue(talk.waitForExistence(timeout: 5)); XCTAssertEqual(talk.label, "Hold to talk")
            shot(app, "talk-\(look)-1-ready")
            enable("Camera", in: app)
            let pressing = XCTestExpectation()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.shot(app, "talk-\(look)-2-talking"); pressing.fulfill() }
            talk.press(forDuration: 2.5)
            let busy = NSPredicate(format: "label == 'Demo: next to you is talking'")
            wait(for: [expectation(for: busy, evaluatedWith: talk)], timeout: 8)
            XCTAssertFalse(talk.isEnabled)
            sleep(1)
            shot(app, "talk-\(look)-3-listening")
            wait(for: [expectation(for: NSPredicate(format: "label == 'Hold to talk'"), evaluatedWith: talk)], timeout: 10)
            enable("Live typing", in: app)
            let field = app.textFields["Type to Demo: next to you"].exists ? app.textFields["Type to Demo: next to you"] : app.textViews["Type to Demo: next to you"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap(); field.typeText("Bring water")
            _ = find(app, "I can see")
            shot(app, "talk-\(look)-4-typing")
            app.buttons["Send"].tap()
            _ = find(app, "You said: Bring water")
            shot(app, "talk-\(look)-5-sent")
            app.buttons["Done"].tap()
            app.terminate()
        }
    }
    #if targetEnvironment(simulator)
    /// Use the same simulated people for the compass and a private, two-way call.
    func testNearbyTools() {
        let app = XCUIApplication()
        app.launchArguments = ["-name", "Ada", "-silent", "YES", "-offline", "YES",
                               "-gallery", "tools", "-story", "YES", "-appearance", "system"]
        XCUIDevice.shared.appearance = .light
        app.launch()
        let ben = app.buttons.matching(NSPredicate(format: "identifier == 'chat-row' AND label CONTAINS 'Ben' AND label CONTAINS 'Are you all right?'")).firstMatch
        XCTAssertTrue(ben.waitForExistence(timeout: 16))
        let find = app.buttons["Find people"].firstMatch
        XCTAssertTrue(find.waitForExistence(timeout: 6))
        find.tap()
        allowLocation()
        let direction = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'm north-east'")).firstMatch
        // A fresh iPad simulator can take over 25 seconds to deliver the permission response.
        XCTAssertTrue(direction.waitForExistence(timeout: 45))
        shot(app, "nearby-compass")
        app.navigationBars["Find people"].buttons["Done"].tap()
        ben.tap()
        XCUIDevice.shared.appearance = .dark
        let start = app.buttons["Walkie-talkie"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        let talk = app.buttons["talk"]
        XCTAssertTrue(talk.waitForExistence(timeout: 5))
        talk.press(forDuration: 1.25)
        wait(for: [expectation(for: NSPredicate(format: "label == 'Ben is talking'"), evaluatedWith: talk)], timeout: 10)
        shot(app, "nearby-walkie")
        app.buttons["Done"].firstMatch.tap()
    }
    #endif

    /// For the website, run with TEST_RUNNER_PICTURES=dark or light and TEST_RUNNER_PHOTO=<file>.
    /// Needs a fresh installation and a status bar that says 9:41 PM.
    func testPictures() throws {
        let set = ProcessInfo.processInfo.environment
        guard let wanted = set["PICTURES"] else { throw XCTSkip("only when asked for") }
        let look = wanted == "dark"
        XCUIDevice.shared.appearance = look ? .dark : .light
        let app = XCUIApplication(), name: (String) -> String = { $0 + (look ? "" : "-light") }
        app.launchArguments = ["-silent", "YES", "-offline", "YES", "-story", "YES"] + (set["PHOTO"].map { ["-storyPhoto", $0] } ?? [])
        // A time zone in which it is 9:39 PM now, so that the messages fit the status bar.
        var away = (21 * 60 + 39 - Int(Date().timeIntervalSince1970 / 60) % 1440 + 1440) % 1440
        if away > 720 { away -= 1440 }
        app.launchEnvironment["TZ"] = String(format: "GMT%@%02d%02d", away < 0 ? "-" : "+", abs(away) / 60, abs(away) % 60)
        app.launch()
        XCUIDevice.shared.appearance = look ? .dark : .light
        if app.buttons["Get started"].waitForExistence(timeout: 2) { app.buttons["Get started"].tap() }
        let field = app.textFields["Your name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "needs a fresh installation")
        field.tap(); field.typeText("Ada"); app.buttons["Start messaging"].tap()
        if springboard.buttons["Allow"].waitForExistence(timeout: 5) { springboard.buttons["Allow"].tap() }

        _ = find(app, "Are you all right?", timeout: 20)
        app.buttons["Find people"].tap()
        allowLocation()
        _ = find(app, " m north-east", timeout: 20)
        sleep(4)
        shot(app, name("compass"))
        app.buttons["Network"].tap()
        _ = find(app, "12 people, 4 ", timeout: 20)
        sleep(3)
        shot(app, name("network"))
        app.navigationBars["Find people"].buttons["Done"].tap()

        find(app, "Are you all right?").tap()
        let write = app.textFields["Message"].exists ? app.textFields["Message"] : app.textViews["Message"]
        write.tap(); write.typeText("Yes. Power is out here too."); app.buttons["Send"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Location: School gate'")).firstMatch.waitForExistence(timeout: 20))
        write.tap(); write.typeText("On my way"); app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["Delivered"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)
        shot(app, name("nearby"))
        find(app, "You: On my way").tap() // once more, now without the keyboard
        sleep(2)
        shot(app, name("chat"))
        app.buttons["Walkie-talkie"].firstMatch.tap()
        let talk = app.buttons["talk"]
        XCTAssertTrue(talk.waitForExistence(timeout: 5))
        talk.press(forDuration: 1)
        wait(for: [expectation(for: NSPredicate(format: "label == 'Ben is talking'"), evaluatedWith: talk)], timeout: 8)
        sleep(1)
        shot(app, name("talk"))
        app.buttons["Done"].firstMatch.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Emergency"].tap()
        XCTAssertTrue(app.buttons["I need help"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, name("emergency")) // only looked at, never pressed
        app.buttons["Done"].firstMatch.tap()
    }
    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: XCUIDevice.shared.orientation.isLandscape ? XCUIScreen.main.screenshot() : app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
    /// Rows that change while they appear once kept the layout busy for ever, but only when a finger opened the chat.
    func testLongChatWithPlaces() {
        let app = XCUIApplication()
        _ = launch()
        app.terminate()
        app.launchArguments = ["-silent", "YES", "-places", "12", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        find(app, "That was the last one", timeout: 20)
        app.terminate()
        app.launchArguments[3] = "0"
        for _ in 1...3 {
            app.launch()
            chatRow(app, "Demo: next to you").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(app.staticTexts["That was the last one"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["That was the last one"].isHittable, "a chat opens at its end")
            shot(app, "long-chat")
            app.terminate()
        }
    }

    #if targetEnvironment(simulator)
    func testWatchPrivacyChoicesPersist() {
        let app = XCUIApplication()
        app.launchArguments = ["-silent", "YES", "-offline", "YES", "-alone", "YES", "-name", "Ada"]
        let alerts = app.switches["Hide private text in alerts"].firstMatch
        let watch = app.switches["Hide chats and programs on Apple Watch"].firstMatch
        func toggle(_ control: XCUIElement) {
            // SwiftUI exposes the full row as a switch. Aim for the thumb at its trailing edge.
            let before = control.value as? String
            let x = control.frame.width > 100 ? 0.88 : 0.5
            control.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
            XCTAssertNotEqual(control.value as? String, before)
        }
        func openProfile() {
            app.launch()
            if springboard.buttons["Allow"].waitForExistence(timeout: 2) { springboard.buttons["Allow"].tap() }
            let profile = app.buttons["You and the mesh"]
            XCTAssertTrue(profile.waitForExistence(timeout: 6))
            profile.tap()
            scroll(app, to: watch)
            XCTAssertTrue(watch.isHittable)
        }
        openProfile()
        let initialWatch = watch.value as? String
        let initialAlerts = alerts.value as? String
        XCTAssertNotNil(initialAlerts)
        XCTAssertNotNil(initialWatch)
        toggle(watch)
        XCTAssertEqual(alerts.value as? String, initialAlerts)
        toggle(alerts)
        shot(app, "watch-privacy")
        app.terminate()
        openProfile()
        XCTAssertNotEqual(watch.value as? String, initialWatch)
        XCTAssertNotEqual(alerts.value as? String, initialAlerts)
        toggle(watch)
        toggle(alerts)
        XCTAssertEqual(watch.value as? String, initialWatch)
        XCTAssertEqual(alerts.value as? String, initialAlerts)
    }

    // These launch arguments create an isolated mesh only on the simulator.
    func testBluetoothOnboarding() {
        let app = XCUIApplication()
        app.launchArguments = ["-silent", "YES", "-offline", "YES", "-name", ""]
        app.launch()
        let send = app.buttons["Send demo message"]
        XCTAssertTrue(send.waitForExistence(timeout: 6))
        XCTAssertFalse(app.textFields["Your name"].exists)
        send.tap()
        _ = find(app, "See you there!")
        _ = find(app, "Delivered through Sam")
        app.buttons["Get started"].tap()
        let start = app.buttons["Start messaging"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertFalse(start.isEnabled)
        let name = app.textFields["Your name"]
        name.tap()
        name.typeText("Ada")
        XCTAssertTrue(start.isEnabled)
        start.tap()
        if springboard.buttons["Allow"].waitForExistence(timeout: 3) { springboard.buttons["Allow"].tap() }
        _ = chatRow(app, "Everyone nearby")
        _ = find(app, "2 reachable")
        app.terminate()
        app.launchArguments = ["-silent", "YES", "-offline", "YES"]
        app.launch()
        _ = chatRow(app, "Everyone nearby")
        XCTAssertFalse(send.exists, "the welcome screen is only for a new user")
    }

    /// Open a real conversation on a busy simulated mesh. Kim is out of direct range.
    func testConcert() {
        _ = meetKim()
    }

    private func meetKim() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-silent", "YES", "-offline", "YES", "-story", "YES", "-concert", "YES", "-name", "Ada"]
        app.launch()
        if springboard.buttons["Allow"].waitForExistence(timeout: 2) { springboard.buttons["Allow"].tap() }
        find(app, "Just got here! Where should we meet?", timeout: 15)
        shot(app, "concert-chats")
        find(app, "12 reachable").tap()
        find(app, "12 people, 4 in your own range")
        shot(app, "concert-network")
        app.navigationBars["Find people"].buttons["Done"].tap()
        find(app, "Just got here! Where should we meet?").tap()
        let field = app.textFields["Message"].exists ? app.textFields["Message"] : app.textViews["Message"]
        field.tap()
        field.typeText("Meet by the stage?")
        app.buttons["Send"].tap()
        find(app, "Delivered")
        find(app, "See you there!")
        shot(app, "concert-reply")
        return app
    }

    /// The simulator exercises the real iOS action. Only the mesh peers are simulated.
    func testReplyFromPrivateAlert() {
        let app = meetKim()
        app.terminate()
        app.launch()
        let kim = chatRow(app, "Kim")
        XCUIDevice.shared.press(.home)
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Where should we meet?'")).firstMatch
        // The public concert notices can queue ahead of the private one.
        XCTAssertTrue(banner.waitForExistence(timeout: 40))
        banner.press(forDuration: 1.1)
        let reply = springboard.buttons["Reply privately"].firstMatch
        if reply.waitForExistence(timeout: 1) { reply.tap() } // iOS can present input immediately.
        let field = springboard.textFields.firstMatch.exists ? springboard.textFields.firstMatch : springboard.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        let text = "At the garden gate"
        field.typeText(text)
        shot(springboard, "notification-reply")
        springboard.buttons["Send"].firstMatch.tap()
        // A crash after saving can go unnoticed if activate() silently relaunches Mesh.
        XCTAssertFalse(app.wait(for: .notRunning, timeout: 2))
        XCTAssertTrue([XCUIApplication.State.runningBackground, .runningBackgroundSuspended].contains(app.state))
        app.activate()
        XCTAssertTrue(kim.waitForExistence(timeout: 5))
        kim.tap()
        find(app, text)
        shot(app, "notification-chat")
    }

    func testFindSomeoneAndKeepDraftsSeparate() {
        let app = launch(dark: true, offline: true)
        find(app, "2 reachable").tap()
        find(app, "2 people, 1 in your own range")
        app.navigationBars["Find people"].buttons["Done"].tap()

        app.buttons["Search"].tap()
        let search = app.textFields["Search chats and people"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("one hop")
        let far = chatRow(app, "Demo: one hop away")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Demo: next to you'")).firstMatch.exists)
        far.tap()

        let field = app.textFields["Message"].exists ? app.textFields["Message"] : app.textViews["Message"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Meet by the stage?")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        find(app, "Draft")
        app.buttons["Close search"].tap()
        chatRow(app, "Everyone nearby").tap()
        let room = app.textFields["Message everyone"].exists ? app.textFields["Message everyone"] : app.textViews["Message everyone"]
        XCTAssertTrue(room.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Send"].isEnabled)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        find(app, "Draft").tap()
        let restored = app.textFields.firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        XCTAssertEqual(restored.value as? String, "Meet by the stage?")
        app.terminate()
    }

    func testInviteWhenAlone() {
        let app = XCUIApplication()
        app.launchArguments = ["-silent", "YES", "-offline", "YES", "-alone", "YES", "-name", "Ada"]
        app.launch()
        if springboard.buttons["Allow"].waitForExistence(timeout: 2) { springboard.buttons["Allow"].tap() }
        find(app, "Looking for people")
        let invite = app.buttons["Invite a friend"]
        scroll(app, to: invite)
        invite.tap()
        find(app, "Mesh download link")
        XCTAssertFalse(app.images["Verification code"].exists)
        shot(app, "invite")
        app.buttons["Done"].tap()
        let demo = app.buttons["Try the Bluetooth demo"]
        scroll(app, to: demo)
        demo.tap()
        app.buttons["Send demo message"].tap()
        find(app, "Delivered through Sam")
        app.buttons["Done"].tap()
        find(app, "Looking for people")
        chatRow(app, "Everyone nearby").tap()
        let field = app.textFields["Message everyone"].exists ? app.textFields["Message everyone"] : app.textViews["Message everyone"]
        field.tap()
        field.typeText("Is anyone by the stage?")
        app.buttons["Send"].tap()
        find(app, "Waiting for someone to connect")
    }

    #endif

    func testChatThroughARelay() {
        let app = XCUIApplication()
        #if targetEnvironment(simulator)
        // A previous practice call can leave the simulator's location permission denied.
        // Exercise the prompt when the user opens the compass.
        app.resetAuthorizationStatus(for: .location)
        #endif
        app.launchArguments = ["-silent", "YES", "-offline", "YES"]
        addUIInterruptionMonitor(withDescription: "notifications") { alert in
            guard alert.buttons["Allow"].exists else { return false }
            alert.buttons["Allow"].tap()
            return true
        }
        app.launch()
        if app.buttons["Get started"].waitForExistence(timeout: 2) { app.buttons["Get started"].tap() }
        let name = app.textFields["Your name"]
        if name.waitForExistence(timeout: 5) {
            shot(app, "1-setup")
            name.tap(); name.typeText("Ada"); app.buttons["Start messaging"].tap()
        }
        if springboard.buttons["Allow"].waitForExistence(timeout: 5) { springboard.buttons["Allow"].tap() }
        let far = chatRow(app, "Demo: one hop away")
        shot(app, "2-chats")
        far.tap()
        let field = app.textFields["Message"].exists ? app.textFields["Message"] : app.textViews["Message"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("Is the trail open?"); app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["You said: Is the trail open?"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Delivered"].waitForExistence(timeout: 5))
        shot(app, "3-chat")
        app.buttons["More"].firstMatch.tap()
        app.buttons["Verify"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Demo: one hop away's digits"].waitForExistence(timeout: 5))
        shot(app, "4-verify")
        app.buttons["Done"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        chatRow(app, "Everyone nearby").tap()
        let all = app.textFields["Message everyone"].exists ? app.textFields["Message everyone"] : app.textViews["Message everyone"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap(); all.typeText("Hello everyone"); app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["Hello everyone"].firstMatch.waitForExistence(timeout: 5))
        shot(app, "5-public")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Find people"].tap()
        if springboard.buttons["Allow While Using App"].waitForExistence(timeout: 5) { springboard.buttons["Allow While Using App"].tap() }
        XCTAssertTrue(app.staticTexts["Find people"].waitForExistence(timeout: 5))
        let directions = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'north-east' OR label CONTAINS 'south-east'"))
        XCTAssertTrue(directions.firstMatch.waitForExistence(timeout: 15))
        sleep(2)
        shot(app, "5b-find")
        app.buttons["Done"].tap()
        app.buttons["You and the mesh"].tap()
        revealStatistic(app, "Bluetooth connections")
        shot(app, "6-status")
        app.terminate(); app.launch() // history survives a restart
        find(app, "You said: Is the trail open?")
        shot(app, "7-relaunch")
    }
}
