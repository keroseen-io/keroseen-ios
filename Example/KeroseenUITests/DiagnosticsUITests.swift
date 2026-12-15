import XCTest

/// A handled error from the example app to `scripts/mock-api.py` (never a
/// real keroseen API): Help › Record a handled error calls
/// `KeroseenDiagnostics.record`, and the mock takes the item, checked as the
/// API's schema checks it. `scripts/e2e.sh` starts the mock with handled
/// errors on, then checks what it took. Without the mock's address it's
/// skipped.
final class DiagnosticsUITests: XCTestCase {
    /// What the mock has taken and dropped (`GET /api/mock/diagnostics`).
    private func mock(_ api: String) -> (accepted: Int, dropped: [String], configs: Int) {
        guard let url = URL(string: api + "/api/mock/diagnostics"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (0, [], 0) }
        return (json["accepted"] as? Int ?? 0, json["dropped"] as? [String] ?? [], json["configs"] as? Int ?? 0)
    }

    private func waitForMock(_ api: String, _ what: String, timeout: TimeInterval, _ done: ((accepted: Int, dropped: [String], configs: Int)) -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !done(mock(api)) {
            if Date() > end { return XCTFail("timed out waiting for \(what): \(mock(api))") }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    func testAHandledErrorReachesTheAPI() throws {
        guard let api = ProcessInfo.processInfo.environment["KEROSEEN_E2E_API"] else {
            throw XCTSkip("Needs the mock API: run scripts/e2e.sh")
        }
        continueAfterFailure = false
        let before = mock(api)
        let app = XCUIApplication()
        app.launchEnvironment["KEROSEEN_API_BASE"] = api
        app.launchEnvironment["KEROSEEN_PROJECT_KEY"] = ProcessInfo.processInfo.environment["KEROSEEN_E2E_KEY"] ?? "kp_example_local"
        app.launch()
        // The project's settings first: they say whether handled errors are on.
        // Fetched at this launch, or by an earlier UI test in this run with the
        // same key (scripts/e2e.sh's): the app keeps them for an hour, the
        // diagnostics switches included, and doesn't ask again.
        waitForMock(api, "the app's settings", timeout: 15) { $0.configs > before.configs || before.configs > 0 }

        app.buttons["Help"].tap()
        let record = app.buttons["Record a handled error"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()

        waitForMock(api, "the handled error", timeout: 30) { $0.accepted > before.accepted }
        XCTAssertEqual(mock(api).dropped, before.dropped, "nothing dropped as invalid")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "after-recording-a-handled-error"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
