import XCTest

/// The whole flow in the example app, from the floating button to "Sent.
/// Thank you", against `scripts/mock-api.py` (never a real keroseen API).
/// Run it with `scripts/e2e.sh`, which starts the mock and checks what it
/// received. Without the mock's address it's skipped.
final class ReportFlowUITests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ app: XCUIApplication, labelStartingWith prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    func testAReportGoesFromTheFloatingButtonToTheAPI() throws {
        guard let api = ProcessInfo.processInfo.environment["KEROSEEN_E2E_API"] else {
            throw XCTSkip("Needs the mock API: run scripts/e2e.sh")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KEROSEEN_API_BASE"] = api
        app.launchEnvironment["KEROSEEN_PROJECT_KEY"] = ProcessInfo.processInfo.environment["KEROSEEN_E2E_KEY"] ?? "kp_example_local"
        app.launch()

        // A network call first: the project has network bodies on, so it
        // goes with its (redacted) body.
        app.buttons["Network calls"].tap()
        app.buttons["POST /api/example/sign-in"].tap()
        XCTAssertTrue(element(app, labelStartingWith: "POST /api/example/sign-in: 401").waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()

        // The project turns the floating button on (remote config).
        app.buttons["Checkout › Payment"].tap()
        let floating = app.buttons["Report a problem"].firstMatch
        XCTAssertTrue(floating.waitForExistence(timeout: 10), "the floating button appears once the config arrives")
        shot(app, "1-app-with-floating-button")
        floating.tap()

        // Report a problem
        XCTAssertTrue(app.staticTexts["Report a problem"].waitForExistence(timeout: 5))
        let note = app.textViews["Note"]
        XCTAssertTrue(note.exists)
        note.tap()
        note.typeText("The Pay button stays grey after I add my card")
        XCTAssertTrue(app.buttons["Talk instead"].exists, "voice notes: the app declares the microphone")
        XCTAssertTrue(app.buttons["Record screen"].exists)
        shot(app, "2-report-sheet")

        // Mark up: draw a box and an arrow.
        app.buttons["Mark up"].tap()
        XCTAssertTrue(app.staticTexts["Mark up"].waitForExistence(timeout: 5))
        for tool in ["Pen", "Marker", "Arrow", "Box", "Text", "Hide"] {
            XCTAssertTrue(app.buttons[tool].exists, "\(tool) tool")
        }
        let canvas = app.images["Screenshot to draw on"]
        app.buttons["Box"].tap()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.75))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.85)))
        app.buttons["Arrow"].tap()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.55))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.73)))
        app.buttons["Pen"].tap()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.35)))
        shot(app, "3-markup")
        app.buttons["Done"].tap()

        // Record the screen: consent (the first time), the bar, Stop.
        app.buttons["Record screen"].tap()
        let start = app.buttons["Start recording"]
        if start.waitForExistence(timeout: 3) { start.tap() }
        let stop = app.buttons["Stop recording"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "the recording bar shows")
        shot(app, "3b-recording")
        sleep(2)
        stop.tap()
        let recorded = element(app, labelStartingWith: "Recording · ")
        XCTAssertTrue(recorded.waitForExistence(timeout: 10), "the sheet is back with the recording")

        // With something in it, a swipe down can't discard it (after a
        // recording too): the sheet stays, and asks.
        let grabber = app.buttons["Sheet Grabber"]
        XCTAssertTrue(grabber.exists)
        grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        let prompt = app.sheets["Discard this report?"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5), "a swipe asks before discarding a report with content")
        shot(app, "3c-discard-prompt")
        // Anchored as a popover (iOS 26), the cancel button is tapping outside.
        let keep = app.buttons["Keep editing"]
        if keep.exists { keep.tap() } else { app.otherElements["PopoverDismissRegion"].tap() }
        XCTAssertTrue(app.staticTexts["Report a problem"].waitForExistence(timeout: 5), "the report is still there")
        XCTAssertTrue(recorded.exists, "with its recording")

        // Check and send
        app.buttons["Review and send"].tap()
        XCTAssertTrue(app.staticTexts["Check and send"].waitForExistence(timeout: 5))
        let storage = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Free storage'")).firstMatch
        XCTAssertTrue(storage.exists)
        XCTAssertEqual(storage.value as? String, "0", "free storage is off until the reporter switches it on")
        for row in ["Screenshot", "Note", "Screen recording", "Device and app", "Screens and taps"] {
            let toggle = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", row)).firstMatch
            XCTAssertTrue(toggle.exists, row)
            XCTAssertEqual(toggle.value as? String, "1", row)
        }
        shot(app, "4-check-and-send")
        app.buttons["Send report"].tap()

        let sent = element(app, labelStartingWith: "Sent. Thank you")
        XCTAssertTrue(sent.waitForExistence(timeout: 15), "the mock API accepted it")
        shot(app, "5-sent")
    }
}

/// One real report, against a real keroseen API and project. Run it with
/// scripts/e2e-staging.sh, which passes the project's key and bundle ID; what
/// arrived is checked on the board. Without the key it's skipped.
final class StagingReportUITests: XCTestCase {
    func testAReportReachesAProject() throws {
        let env = ProcessInfo.processInfo.environment
        guard let api = env["KEROSEEN_E2E_STAGING_API"], let key = env["KEROSEEN_E2E_STAGING_KEY"], let run = env["KEROSEEN_E2E_RUN"] else {
            throw XCTSkip("Run scripts/e2e-staging.sh")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KEROSEEN_API_BASE"] = api
        app.launchEnvironment["KEROSEEN_PROJECT_KEY"] = key
        app.launch()

        app.buttons["Checkout › Payment"].tap()
        XCTAssertTrue(app.buttons["Pay $40.00"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()

        let report = app.buttons["Report a problem"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 10))
        report.tap()
        XCTAssertTrue(app.staticTexts["Report a problem"].waitForExistence(timeout: 5))
        let note = app.textViews["Note"]
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.tap()
        note.typeText("SDK test from the simulator, please ignore (\(run))")

        app.buttons["Talk instead"].tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        let stopVoice = app.buttons["Stop the voice note"]
        XCTAssertTrue(stopVoice.waitForExistence(timeout: 5), "the voice note is recording")
        sleep(3)
        stopVoice.tap()
        let voice = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Voice note · '")).firstMatch
        XCTAssertTrue(voice.waitForExistence(timeout: 5), "the sheet shows the voice note")

        app.buttons["Record screen"].tap()
        let start = app.buttons["Start recording"]
        if start.waitForExistence(timeout: 3) { start.tap() }
        let stop = app.buttons["Stop recording"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "the recording bar shows")
        sleep(3)
        stop.tap()
        let recorded = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Recording · '")).firstMatch
        XCTAssertTrue(recorded.waitForExistence(timeout: 10), "the sheet is back with the recording")

        app.buttons["Review and send"].tap()
        XCTAssertTrue(app.staticTexts["Check and send"].waitForExistence(timeout: 5))
        app.buttons["Send report"].tap()
        let sent = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Sent. Thank you'")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 60), "the API accepted it")
    }
}

/// Launch time with and without keroseen's start(), for scripts/footprint.sh.
/// On a device, `KEROSEEN_LAUNCH_API_BASE` and `KEROSEEN_LAUNCH_PROJECT_KEY`
/// (`TEST_RUNNER_` with xcodebuild) point the app at a real project, so that
/// with its crash reports on, KeroseenDiagnostics' MetricKit subscriber is in
/// the measured launches (RELEASING.md › MetricKit on a device).
final class LaunchTimeUITests: XCTestCase {
    func testLaunchWithKeroseen() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["KEROSEEN_MEASURE_LAUNCH"] != nil else { throw XCTSkip("Run scripts/footprint.sh --launch") }
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            let app = XCUIApplication()
            app.launchEnvironment["KEROSEEN_API_BASE"] = env["KEROSEEN_LAUNCH_API_BASE"] ?? "http://127.0.0.1:9"
            if let key = env["KEROSEEN_LAUNCH_PROJECT_KEY"] { app.launchEnvironment["KEROSEEN_PROJECT_KEY"] = key }
            app.launch()
        }
    }

    func testLaunchWithoutKeroseen() throws {
        guard ProcessInfo.processInfo.environment["KEROSEEN_MEASURE_LAUNCH"] != nil else { throw XCTSkip("Run scripts/footprint.sh --launch") }
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            let app = XCUIApplication()
            app.launchEnvironment["KEROSEEN_DISABLED"] = "1"
            app.launch()
        }
    }
}

/// The sheet at the largest accessibility text size: the header's button
/// and title don't overlap, the note's editor holds its two-line placeholder,
/// and the actions follow it, the first above the fold and every one within
/// reach (a smaller phone scrolls for the rest, as iOS does at this size).
/// No API needed (it runs on the defaults). scripts/e2e.sh runs it.
final class SheetLayoutUITests: XCTestCase {
    func testTheSheetAtTheLargestTextSize() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment["KEROSEEN_API_BASE"] = "http://127.0.0.1:9"
        app.launch()
        app.buttons["Help"].tap()
        app.buttons["Report a problem"].firstMatch.tap()

        let title = app.staticTexts["Report a problem"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        sleep(1) // the sheet settles
        let cancel = app.buttons["Cancel"]
        XCTAssertFalse(cancel.frame.intersects(title.frame), "Cancel \(cancel.frame) runs into the title \(title.frame)")
        let note = app.textViews["Note"]
        XCTAssertGreaterThanOrEqual(note.frame.height, 150, "two lines of the largest body text and the insets")
        let review = app.buttons["Review and send"]
        let markUp = app.buttons["Mark up"]
        XCTAssertLessThanOrEqual(markUp.frame.maxY, review.frame.minY + 1, "Mark up is above the fold")
        var above = note.frame
        for action in ["Mark up", "Record screen", "Talk instead"] {
            let button = app.buttons[action]
            XCTAssertTrue(button.exists, action)
            XCTAssertGreaterThanOrEqual(button.frame.minY, above.maxY - 1, "\(action) comes after what's above it")
            above = button.frame
        }
        add(XCTAttachment(screenshot: app.screenshot()))
        let talk = app.buttons["Talk instead"]
        for _ in 0..<4 where talk.frame.maxY > review.frame.minY + 1 { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertLessThanOrEqual(talk.frame.maxY, review.frame.minY + 1, "Talk instead can be scrolled to, above the pinned button")
        // Back up to the note (only while it's out of sight: a swipe down at the top would close the sheet).
        for _ in 0..<4 where !note.isHittable { app.scrollViews.firstMatch.swipeDown() }

        note.tap()
        note.typeText("Slow")
        review.tap()
        let check = app.staticTexts["Check and send"]
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Back"].frame.intersects(check.frame))
        app.buttons["See everything that's sent"].tap()
        let sent = app.staticTexts["What's sent"]
        XCTAssertTrue(sent.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Back"].frame.intersects(sent.frame))
    }
}
