import XCTest

/// The floating button's styles and keroseen's own button in the example
/// app, against `scripts/mock-api.py` (whose project turns the floating
/// button on): where each sits, and that each opens the reporter. Each
/// opens the sheet and cancels it, so nothing is sent. Run it with
/// `scripts/e2e.sh`; without the mock's address it's skipped.
final class ButtonStylesUITests: XCTestCase {
    private func launch(_ button: String, demo: String? = nil, textSize: String? = nil, accent: String? = nil) throws -> XCUIApplication {
        guard let api = ProcessInfo.processInfo.environment["KEROSEEN_E2E_API"] else {
            throw XCTSkip("Needs the mock API: run scripts/e2e.sh")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KEROSEEN_API_BASE"] = api
        app.launchEnvironment["KEROSEEN_PROJECT_KEY"] = ProcessInfo.processInfo.environment["KEROSEEN_E2E_KEY"] ?? "kp_example_local"
        app.launchEnvironment["KEROSEEN_BUTTON"] = button
        if let demo { app.launchEnvironment["KEROSEEN_DEMO"] = demo }
        if let accent { app.launchEnvironment["KEROSEEN_ACCENT"] = accent }
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launch()
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// keroseen's floating button, once the project's settings arrive.
    private func floating(_ app: XCUIApplication) -> XCUIElement {
        let button = app.buttons["Report a problem"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "the floating button appears once the config arrives")
        return button
    }

    private func opensTheReporter(_ button: XCUIElement, _ app: XCUIApplication, shot name: String? = nil) {
        button.tap()
        XCTAssertTrue(app.staticTexts["Report a problem"].waitForExistence(timeout: 5), "the sheet opened")
        if let name { shot(app, name) }
        app.buttons["Cancel"].tap()
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the sheet closed and the button is back")
    }

    func testTheCompactButtonSitsAboveTheTabBarAndOpensTheReporter() throws {
        let app = try launch("compact", demo: "race-days")
        let button = floating(app)
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.exists)
        XCTAssertEqual(button.frame.width, 44, accuracy: 0.5, "a 44-point target")
        XCTAssertEqual(bar.frame.minY - button.frame.maxY, 10, accuracy: 1, "12 points between its glass and the tab bar")
        XCTAssertGreaterThan(button.frame.minX, app.frame.midX, "on the right")
        shot(app, "compact")
        // While the list scrolls it fades, and stays where it is.
        let before = button.frame
        app.collectionViews.firstMatch.swipeUp()
        shot(app, "compact-scrolling")
        XCTAssertEqual(button.frame, before)
        opensTheReporter(button, app)
    }

    func testTheEdgeTabSitsOnTheEdgeAndOpensTheReporter() throws {
        let app = try launch("edge", demo: "race-days")
        let tab = floating(app)
        XCTAssertEqual(tab.frame.maxX, app.frame.maxX, accuracy: 0.5, "against the right edge")
        XCTAssertGreaterThanOrEqual(tab.frame.width, 44)
        XCTAssertGreaterThanOrEqual(tab.frame.height, 44)
        XCTAssertLessThan(tab.frame.maxY, app.tabBars.firstMatch.frame.minY, "above the tab bar")
        shot(app, "edge")
        opensTheReporter(tab, app)
    }

    func testKeroseensOwnButtonInTheNavigationBarOpensTheReporter() throws {
        let app = try launch("off", demo: "race-days")
        let own = app.navigationBars.buttons["Report a problem"]
        XCTAssertTrue(own.waitForExistence(timeout: 10), "the app put keroseen's button in its navigation bar")
        sleep(3) // the settings have arrived: still no floating button
        XCTAssertEqual(app.buttons.matching(identifier: "Report a problem").count, 1, "with it, the floating button is off")
        shot(app, "own-button")
        // The sheet's screenshot has a grey block where the button was.
        opensTheReporter(own, app, shot: "own-button-sheet")
    }

    func testTheButtonKeepsClearOfTheAppsOwnFloatingBar() throws {
        let app = try launch("compact", demo: "custom-bar")
        let button = floating(app)
        let bar = app.otherElements["The app's own tab bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        sleep(1) // the inset arrives as the screen appears
        XCTAssertEqual(bar.frame.minY - button.frame.maxY, 10, accuracy: 1, "12 points between its glass and the app's bar")
        shot(app, "custom-bar")
        opensTheReporter(button, app)
    }

    /// keroseen's item in the app's Help menu: the menu closes before the
    /// screenshot, and the tap on the item isn't recorded (scripts/e2e.sh
    /// checks the report the mock receives).
    func testKeroseensItemInTheAppsHelpMenuOpensTheReporter() throws {
        let app = try launch("compact")
        _ = floating(app)
        app.navigationBars.buttons["Help"].tap()
        let item = app.buttons.matching(identifier: "Report a problem").allElementsBoundByIndex.min { $0.frame.minY < $1.frame.minY }
        let report = try XCTUnwrap(item, "the menu's item")
        shot(app, "help-menu")
        report.tap()
        XCTAssertTrue(app.staticTexts["Report a problem"].waitForExistence(timeout: 5), "the sheet opened")
        sleep(1)
        shot(app, "help-menu-sheet")
        let note = app.textViews["Note"]
        note.tap()
        note.typeText("Opened from the Help menu")
        app.buttons["Review and send"].tap()
        XCTAssertTrue(app.staticTexts["Check and send"].waitForExistence(timeout: 5))
        app.buttons["Send report"].tap()
        let sent = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Sent. Thank you'")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 30), "the API accepted it")
    }

    /// A real swipe: the button fades while the long list coasts, and comes
    /// back once it's still. Seen in the screen's pixels: with a pink accent
    /// its icon is the only pink there (the list's stars are blue).
    func testAScrollFadesTheButtonAndItComesBack() throws {
        let app = try launch("compact", demo: "race-days", accent: "#FF2D55")
        let button = floating(app)
        sleep(2)
        let before = pinkIcon(in: button.frame, app)
        XCTAssertGreaterThan(before, 30, "the icon is the app's pink accent")
        app.collectionViews.firstMatch.swipeUp(velocity: .fast)
        let moving = pinkIcon(in: button.frame, app)
        shot(app, "compact-scrolling")
        XCTAssertLessThan(moving, before / 3, "faded while the list moves: \(moving) of \(before) pink pixels")
        sleep(4)
        XCTAssertGreaterThan(pinkIcon(in: button.frame, app), before * 2 / 3, "back once it's still")
    }

    /// Pixels of a strong pink (`#FF2D55`) in `frame` (points) on screen now.
    private func pinkIcon(in frame: CGRect, _ app: XCUIApplication) -> Int {
        guard let cg = XCUIScreen.main.screenshot().image.cgImage else { return 0 }
        let scale = CGFloat(cg.width) / app.frame.width
        let rect = CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale).integral
        guard let crop = cg.cropping(to: rect) else { return 0 }
        let w = crop.width, h = crop.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        var n = 0
        for i in stride(from: 0, to: px.count, by: 4) where px[i] > 200 && px[i + 1] < 110 && px[i + 2] < 150 { n += 1 }
        return n
    }

    /// In landscape, where the safe area stops short of the screen's edge,
    /// the edge tab is a rounded tab inside it, still above the tab bar.
    func testTheEdgeTabInLandscape() throws {
        let app = try launch("edge", demo: "race-days")
        let tab = floating(app)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2)
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertTrue(tab.isHittable)
        XCTAssertLessThanOrEqual(tab.frame.maxX, app.frame.maxX)
        XCTAssertLessThan(tab.frame.maxY, app.tabBars.firstMatch.frame.minY, "above the tab bar")
        // The app's screenshot comes out garbled in landscape; the screen's doesn't.
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "edge-landscape"
        attachment.lifetime = .keepAlways
        add(attachment)
        opensTheReporter(tab, app)
    }

    func testAtTheLargestTextSizeTheButtonKeepsItsSize() throws {
        let app = try launch("compact", demo: "race-days", textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        let button = floating(app)
        XCTAssertEqual(button.frame.size.width, 44, accuracy: 0.5, "like a bar button, it doesn't grow; a long press shows the Large Content Viewer")
        XCTAssertLessThan(button.frame.maxY, app.tabBars.firstMatch.frame.minY)
        shot(app, "compact-large-text")
        opensTheReporter(button, app)
    }
}
