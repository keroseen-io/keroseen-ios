import XCTest

/// The report sheet's check-and-send and "what's sent" pages, by what they
/// offer and what they say is sent (not by layout), against
/// `scripts/mock-api.py`. None of these sends a report: scripts/e2e.sh
/// checks the one ReportFlowUITests sends. Without the mock it's skipped.
final class SheetUITests: XCTestCase {
    private func launch() throws -> XCUIApplication {
        guard let api = ProcessInfo.processInfo.environment["KEROSEEN_E2E_API"] else {
            throw XCTSkip("Needs the mock API: run scripts/e2e.sh")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KEROSEEN_API_BASE"] = api
        app.launchEnvironment["KEROSEEN_PROJECT_KEY"] = ProcessInfo.processInfo.environment["KEROSEEN_E2E_KEY"] ?? "kp_example_local"
        app.launch()
        return app
    }

    private func openReport(_ app: XCUIApplication, note: String) {
        let report = app.buttons["Report a problem"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 10))
        report.tap()
        XCTAssertTrue(app.staticTexts["Report a problem"].waitForExistence(timeout: 5))
        let field = app.textViews["Note"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(note)
    }

    private func toggle(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// Flips a row's switch (its control is at the row's trailing end).
    private func flip(_ row: XCUIElement) {
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
    }

    private func text(_ app: XCUIApplication, startingWith prefix: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    func testTheCheckStepListsWhatIsSentAndWontSendWithoutANoteOrVoiceNote() throws {
        let app = try launch()
        let report = app.buttons["Report a problem"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 10))
        report.tap()
        XCTAssertTrue(app.staticTexts["Report a problem"].waitForExistence(timeout: 5))
        for offer in ["Mark up", "Record screen", "Talk instead"] {
            XCTAssertTrue(app.buttons[offer].exists, "the project has \(offer) on")
        }
        let review = app.buttons["Review and send"]
        XCTAssertFalse(review.isEnabled, "nothing to send yet")
        app.textViews["Note"].tap()
        app.textViews["Note"].typeText("Card declined twice")
        XCTAssertTrue(review.isEnabled)
        review.tap()

        XCTAssertTrue(app.staticTexts["Check and send"].waitForExistence(timeout: 5))
        for row in ["Screenshot", "Note", "Device and app", "Screens and taps", "App logs"] {
            XCTAssertEqual(toggle(app, row).value as? String, "1", "\(row) is in, until switched off")
        }
        XCTAssertEqual(toggle(app, "Free storage").value as? String, "0", "free storage is out until switched on")
        XCTAssertFalse(toggle(app, "Voice note").exists, "no voice note, no row")
        XCTAssertFalse(toggle(app, "Screen recording").exists, "no recording, no row")
        XCTAssertFalse(toggle(app, "Network calls").exists, "no calls made, no row")
        XCTAssertTrue(app.staticTexts["Goes to Meridian Health's team, with keroseen"].exists)
        XCTAssertTrue(app.staticTexts["keroseen's AI (keroIQ) may read it to help the team."].exists, "the project has keroIQ on")
        XCTAssertFalse(text(app, startingWith: "Sent as ").exists, "anonymous until the app identifies the reporter")

        // The note is what makes it sendable.
        let note = toggle(app, "Note")
        flip(note)
        XCTAssertEqual(note.value as? String, "0")
        XCTAssertFalse(app.buttons["Send report"].isEnabled)
        XCTAssertTrue(app.staticTexts["Leave the note or the voice note in."].exists)
        flip(note)
        XCTAssertTrue(app.buttons["Send report"].isEnabled)
        XCTAssertFalse(app.staticTexts["Leave the note or the voice note in."].exists)

        // Everything that's sent, as it will be sent.
        app.buttons["See everything that's sent"].tap()
        XCTAssertTrue(app.staticTexts["What's sent"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Card declined twice"].exists, "the note")
        XCTAssertTrue(app.staticTexts["Home"].exists, "the screen")
        XCTAssertTrue(app.staticTexts["io.keroseen.example"].exists, "the app")
        XCTAssertTrue(app.staticTexts["Anonymous"].exists, "the reporter")
        XCTAssertTrue(text(app, startingWith: "[info] Example app launched").exists, "the app's log, with its level")
        XCTAssertFalse(text(app, startingWith: "iPhone · ").exists, "the full model while Device and app is on")
        app.buttons["Back"].firstMatch.tap()

        // With "Device and app" off, the model is just "iPhone".
        XCTAssertTrue(app.staticTexts["Check and send"].waitForExistence(timeout: 5))
        flip(toggle(app, "Device and app"))
        XCTAssertTrue(app.staticTexts["Only the app version, iOS version and screen size"].exists)
        app.buttons["See everything that's sent"].tap()
        XCTAssertTrue(app.staticTexts["What's sent"].waitForExistence(timeout: 5))
        XCTAssertTrue(text(app, startingWith: "iPhone · iOS ").exists, "only the kind of device")
        app.buttons["Back"].firstMatch.tap()

        // Back to the note, and away: it asks first, and Discard closes it.
        XCTAssertTrue(app.staticTexts["Check and send"].waitForExistence(timeout: 5))
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        let discard = app.buttons["Discard"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "a report with a note asks before it's thrown away")
        discard.tap()
        XCTAssertTrue(app.staticTexts["Report a problem"].waitForNonExistence(timeout: 5), "the sheet has gone")
    }

    func testMarkupThatsBeenUndoneIsntSentAsMarkup() throws {
        let app = try launch()
        openReport(app, note: "The total is cut off")

        app.buttons["Mark up"].tap()
        XCTAssertTrue(app.staticTexts["Mark up"].waitForExistence(timeout: 5))
        app.buttons["Text"].tap()
        app.images["Screenshot to draw on"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        let prompt = app.alerts["Add text"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        prompt.textFields.firstMatch.typeText("Here")
        prompt.buttons["Add"].tap()
        XCTAssertTrue(app.buttons["Undo"].isEnabled)
        app.buttons["Done"].tap()

        app.buttons["Review and send"].tap()
        XCTAssertTrue(app.staticTexts["Check and send"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["With your markup; grey blocks hidden"].exists)

        app.buttons["Back"].firstMatch.tap()
        app.buttons["Mark up"].tap()
        XCTAssertTrue(app.staticTexts["Mark up"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Undo"].isEnabled, "the text is still there to undo")
        app.buttons["Undo"].tap()
        XCTAssertFalse(app.buttons["Undo"].isEnabled)
        app.buttons["Done"].tap()
        app.buttons["Review and send"].tap()
        XCTAssertTrue(app.staticTexts["Check and send"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Grey blocks hidden"].exists, "nothing left of the markup")
        XCTAssertFalse(app.staticTexts["With your markup; grey blocks hidden"].exists)
    }

    func testAReporterTheAppIdentifiedIsNamed() throws {
        let app = try launch()
        app.buttons["Account"].tap()
        app.buttons["Identify as Ana"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        openReport(app, note: "My balance is wrong")
        app.buttons["Review and send"].tap()
        XCTAssertTrue(app.staticTexts["Check and send"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Sent as Ana Lim (ana@example.com)"].exists)
        app.buttons["See everything that's sent"].tap()
        XCTAssertTrue(app.staticTexts["What's sent"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Ana Lim · ana@example.com"].exists)
        XCTAssertFalse(app.staticTexts["Anonymous"].exists)
    }

    func testACallIsShownAsItsSentWithItsSecretsRedacted() throws {
        let app = try launch()
        app.buttons["Network calls"].tap()
        app.buttons["POST /api/example/sign-in"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'POST /api/example/sign-in: 401'")).firstMatch
            .waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        openReport(app, note: "Sign-in says the password is wrong")
        app.buttons["Review and send"].tap()

        XCTAssertTrue(app.staticTexts["Check and send"].waitForExistence(timeout: 5))
        let calls = toggle(app, "Network calls")
        XCTAssertEqual(calls.value as? String, "1")
        XCTAssertTrue(app.staticTexts["1 call: addresses, timings and some content"].exists, "the project has bodies on")
        app.buttons["See everything that's sent"].tap()
        XCTAssertTrue(app.staticTexts["What's sent"].waitForExistence(timeout: 5))
        XCTAssertTrue(text(app, startingWith: "POST http://127.0.0.1:").exists, "the address, without its query")
        let sent = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Sent: '")).firstMatch
        XCTAssertTrue(sent.exists)
        XCTAssertTrue(sent.label.contains("[redacted]"), sent.label)
        XCTAssertFalse(sent.label.contains("hunter2"), "the password isn't sent")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Received: '")).firstMatch.label.contains("Wrong email or password"))
        app.buttons["Back"].firstMatch.tap()

        // Switched off, the calls aren't sent at all.
        XCTAssertTrue(app.staticTexts["Check and send"].waitForExistence(timeout: 5))
        flip(calls)
        XCTAssertEqual(calls.value as? String, "0")
        app.buttons["See everything that's sent"].tap()
        XCTAssertTrue(app.staticTexts["What's sent"].waitForExistence(timeout: 5))
        XCTAssertFalse(text(app, startingWith: "POST http://127.0.0.1:").exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Sent: '")).firstMatch.exists)
    }

    /// scripts/e2e.sh turns the example app's microphone off for this one,
    /// when it has the simulator's id, and resets it afterwards.
    func testWithTheMicrophoneOffTheSheetSaysToTypeInstead() throws {
        guard ProcessInfo.processInfo.environment["KEROSEEN_E2E_MIC_DENIED"] == "1" else {
            throw XCTSkip("scripts/e2e.sh turns the microphone off for this test when DESTINATION is id=<simulator>")
        }
        let app = try launch()
        let report = app.buttons["Report a problem"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 10))
        report.tap()
        XCTAssertTrue(app.buttons["Talk instead"].waitForExistence(timeout: 5), "offered: the app declares the microphone")
        app.buttons["Talk instead"].tap()
        XCTAssertTrue(app.staticTexts["The microphone is off for this app, so type your note instead."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Talk instead"].exists)
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists, "iOS isn't asked again")
        XCTAssertFalse(app.buttons["Review and send"].isEnabled, "nothing to send without a note")
    }
}
