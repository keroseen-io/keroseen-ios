import UIKit
import XCTest
@testable import Keroseen

/// The public `Keroseen` calls, before `start()` and with the SDK running.
/// A test engine stands in as `Engine.shared` and is taken out again, so
/// StartCostTests (which has to run last) still finds none.
@MainActor
final class PublicAPITests: XCTestCase {
    private var root: URL!
    private var engine: Engine?

    override func setUp() async throws {
        try await super.setUp()
        root = Hosted.temporaryRoot(name)
        HostedAPI.reset()
        XCTAssertNil(Engine.shared, "nothing has started the shared engine yet")
    }

    override func tearDown() async throws {
        Engine.shared = nil
        Keroseen.identify(email: nil)
        Hosted.tearDown(engine)
        engine = nil
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    func testBeforeStartEveryCallIsSafeAndDoesNothing() async {
        XCTAssertFalse(Keroseen.isEnabled)
        XCTAssertNil(Keroseen.report("Too early"))
        Keroseen.showReporter()
        Keroseen.trackScreen("Nowhere")
        Keroseen.showMaskPreview()
        await Hosted.settle(0.3)
        XCTAssertNil(Hosted.reporterWindow)
        Keroseen.start(projectKey: "  \n")
        XCTAssertNil(Engine.shared, "a blank project key leaves keroseen off")
        XCTAssertFalse(Keroseen.isEnabled)
    }

    func testTheCallsReachTheRunningSDK() async throws {
        let key = Hosted.key()
        let engine = await Hosted.startEngine(key: key, root: root)
        self.engine = engine
        Engine.shared = engine
        XCTAssertTrue(Keroseen.isEnabled)

        // A silent report: the screen the app named, the severity, the reporter.
        Keroseen.trackScreen("Checkout › Payment", title: "Payment")
        Keroseen.identify(email: "ana@example.com", name: "Ana Lim")
        let id = try XCTUnwrap(Keroseen.report("The total is wrong", severity: .critical))
        await Hosted.wait("the report") { !HostedAPI.reportRequests(key).isEmpty }
        let report = try XCTUnwrap(HostedAPI.reportRequests(key).first)
        XCTAssertEqual(report.headers["Idempotency-Key"], id.uuidString.lowercased())
        let data = report.data
        XCTAssertEqual(data["severity"] as? String, "critical")
        XCTAssertEqual(data["screen_name"] as? String, "Checkout › Payment")
        XCTAssertEqual(data["screen_title"] as? String, "Payment")
        XCTAssertEqual(data["author_email"] as? String, "ana@example.com")
        XCTAssertEqual(data["author_name"] as? String, "Ana Lim")

        // The app's own Help menu opens the sheet.
        var opened: [KeroseenTrigger] = []
        Keroseen.onOpen = { opened.append($0) }
        Keroseen.showReporter()
        await Hosted.wait("the sheet") { Hosted.sheet != nil }
        XCTAssertEqual(opened, [.showReporter])
        Hosted.sheet?.rootView.actions.cancel()
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }

        // The mask preview outlines a private view on screen.
        let window = try XCTUnwrap(ScreenCapture.hostKeyWindow())
        let secret = UIView(frame: CGRect(x: 30, y: 220, width: 120, height: 40))
        secret.keroseenPrivate = true
        window.addSubview(secret)
        defer { secret.removeFromSuperview() }
        Keroseen.showMaskPreview()
        let outlines = Hosted.overlayViews(UIView.self, engine).filter { $0.layer.borderWidth == 2 }
        XCTAssertTrue(outlines.contains { $0.frame.insetBy(dx: -2, dy: -2).contains(secret.frame) && $0.frame.width < secret.frame.width + 8 },
                      "the private view is outlined: \(outlines.map(\.frame))")

        engine.apply(.quiet)
        XCTAssertFalse(Keroseen.isEnabled, "off once the project is")
    }
}
