import UIKit
import XCTest
@testable import Keroseen

/// The overlay above the app: the floating button (its styles, placement,
/// dragging and fading are in FloatingButtonTests), banners, the first-run
/// tip, the recording bar and the mask preview, and which touches it takes.
@MainActor
final class OverlayTests: XCTestCase {
    private var overlay: OverlayController!

    override func setUp() async throws {
        try await super.setUp()
        overlay = OverlayController(scene: Hosted.scene)
    }

    override func tearDown() async throws {
        overlay.window.isHidden = true
        overlay = nil
        try await super.tearDown()
    }

    private var view: UIView { overlay.window.rootViewController!.view }
    private func all<T: UIView>(_ type: T.Type) -> [T] { Hosted.views(type, in: view) }

    // MARK: Floating button

    func testTheFloatingButtonComesGoesAndOpensTheReporter() throws {
        XCTAssertTrue(overlay.window.isHidden, "nothing to show, so no window")
        XCTAssertFalse(overlay.window.canBecomeKey, "it never takes the keyboard from the app")
        var taps = 0
        overlay.onButtonTap = { taps += 1 }
        overlay.setButtonVisible(true)
        overlay.setButtonVisible(true)
        XCTAssertEqual(all(FloatingButtonView.self).count, 1, "one button, however often it's asked for")
        XCTAssertFalse(overlay.window.isHidden)
        let button = try XCTUnwrap(all(FloatingButtonView.self).first)
        XCTAssertEqual(button.accessibilityLabel, "Report a problem")
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(taps, 1)

        overlay.setButtonHidden(true)
        XCTAssertTrue(button.isHidden)
        overlay.setButtonHidden(false)
        XCTAssertFalse(button.isHidden)
        overlay.setButtonVisible(false)
        XCTAssertTrue(all(FloatingButtonView.self).isEmpty)
        XCTAssertTrue(overlay.window.isHidden, "the window goes with the last thing on it")
    }

    func testTouchesGoThroughTheOverlayExceptOnItsControls() throws {
        overlay.setButtonVisible(true)
        view.layoutIfNeeded()
        let button = try XCTUnwrap(all(FloatingButtonView.self).first)
        XCTAssertNil(overlay.window.hitTest(CGPoint(x: view.bounds.midX, y: view.bounds.midY), with: nil), "the app gets touches off the button")
        let hit = overlay.window.hitTest(CGPoint(x: button.frame.midX, y: button.frame.midY), with: nil)
        XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true, "the button gets its own")
    }

    // MARK: Banners

    func testABannerSaysItsPieceAndGoesByItself() async throws {
        overlay.showBanner(style: .sent, title: "Sent. Thank you", detail: "The team has your report.", duration: 0.3)
        XCTAssertFalse(overlay.window.isHidden)
        let banner = try XCTUnwrap(all(BannerView.self).first)
        XCTAssertEqual(banner.accessibilityLabel, "Sent. Thank you. The team has your report.")
        XCTAssertTrue(banner.accessibilityTraits.contains(.staticText))
        XCTAssertFalse(banner.accessibilityTraits.contains(.button), "only an offer is a button")

        // A newer one takes its place.
        overlay.showBanner(style: .failed, title: "Couldn't send this report", detail: nil, duration: 0.3)
        XCTAssertEqual(all(BannerView.self).map(\.accessibilityLabel), ["Couldn't send this report"])
        await Hosted.wait("the banner to go") { self.all(BannerView.self).isEmpty }
        XCTAssertTrue(overlay.window.isHidden)
    }

    func testTappingAnOfferRunsItOnceAndTakesItAway() async throws {
        var taps = 0
        overlay.showBanner(style: .prompt, title: "Report a problem with this screen?", detail: "Tap to send it to the team.", duration: 5) { taps += 1 }
        let banner = try XCTUnwrap(all(BannerView.self).first)
        XCTAssertTrue(banner.accessibilityTraits.contains(.button))
        banner.sendActions(for: .touchUpInside)
        XCTAssertEqual(taps, 1)
        await Hosted.wait("the offer to go") { self.all(BannerView.self).isEmpty }
        XCTAssertTrue(overlay.window.isHidden)
        overlay.dismissBanner(animated: true) // already gone: nothing happens
    }

    // MARK: Tip, recording bar, mask preview

    func testTheTipShowsAndGoesAfterAFewSeconds() async throws {
        overlay.showTip("Tap the button to report a problem")
        overlay.showTip("Tap the button to report a problem")
        XCTAssertEqual(all(PaddedLabel.self).map(\.text), ["Tap the button to report a problem"], "one tip at a time")
        let tip = try XCTUnwrap(all(PaddedLabel.self).first)
        XCTAssertGreaterThan(tip.intrinsicContentSize.width, tip.font.pointSize, "padded around its text")
        XCTAssertFalse(overlay.window.isHidden)
        await Hosted.wait("the tip to go", timeout: 7) { self.all(PaddedLabel.self).isEmpty }
        XCTAssertTrue(overlay.window.isHidden)
    }

    func testTheRecordingBarShowsTheTimeAndStops() throws {
        var stops = 0
        _ = overlay.showPill { XCTFail("the first bar was replaced") }
        let pill = overlay.showPill { stops += 1 }
        XCTAssertEqual(all(RecordingPill.self).count, 1, "one bar at a time")
        XCTAssertFalse(overlay.window.isHidden)
        pill.update(seconds: 65.9)
        XCTAssertTrue(Hosted.views(UILabel.self, in: pill).contains { $0.accessibilityLabel == "Recording 1:05" })
        let stop = try XCTUnwrap(Hosted.views(UIButton.self, in: pill).first { $0.accessibilityLabel == "Stop recording" })
        stop.sendActions(for: .touchUpInside)
        XCTAssertEqual(stops, 1)
        overlay.hidePill()
        XCTAssertNil(overlay.pill)
        XCTAssertTrue(all(RecordingPill.self).isEmpty)
        XCTAssertTrue(overlay.window.isHidden)
    }

    func testTheMaskPreviewOutlinesWhatsMaskedForThreeSeconds() async throws {
        let rect = CGRect(x: 20, y: 100, width: 200, height: 44)
        overlay.showMaskPreview([rect])
        let outlined = all(UIView.self).filter { $0.frame == rect && $0.layer.borderWidth == 2 }
        XCTAssertEqual(outlined.count, 1)
        XCTAssertFalse(overlay.window.isHidden)
        XCTAssertNil(overlay.window.hitTest(CGPoint(x: rect.midX, y: rect.midY), with: nil), "the preview doesn't take touches")
        await Hosted.wait("the preview to go", timeout: 5) { self.all(UIView.self).allSatisfy { $0.frame != rect } }
        XCTAssertTrue(overlay.window.isHidden)
    }

    /// A bug, left for a fix: with no tip showing, the mask preview keeps its
    /// outlines in the tip's place (Overlay.swift:196), and showTip removes
    /// whatever is in that place (Overlay.swift:93). So a tip that comes while
    /// the preview is up (the first-run tip, 1.5 s after the settings arrive)
    /// takes the preview away at once instead of after three seconds.
    func testATipLeavesTheMaskPreviewUp() throws {
        let rect = CGRect(x: 20, y: 100, width: 200, height: 44)
        overlay.showMaskPreview([rect])
        overlay.showTip("Tap the button to report a problem")
        let outlined = all(UIView.self).contains { $0.frame == rect && $0.layer.borderWidth == 2 }
        XCTAssertTrue(outlined, "the preview stays up for its three seconds")
    }

    // MARK: The SDK's windows defer to the app

    func testTheSDKsWindowsLeaveTheStatusBarAndRotationToTheApp() throws {
        let host = try XCTUnwrap(ScreenCapture.hostKeyWindow())
        let top = try XCTUnwrap(ScreenTrail.topViewController(host.rootViewController))
        let root = HostDeferringViewController()
        XCTAssertEqual(root.supportedInterfaceOrientations, top.supportedInterfaceOrientations)
        XCTAssertEqual(root.preferredStatusBarStyle, top.preferredStatusBarStyle)
        XCTAssertEqual(root.prefersStatusBarHidden, top.prefersStatusBarHidden)
    }
}

/// `beginBackgroundTask` for uploads that carry on after the app is put away.
@MainActor
final class BackgroundTaskTests: XCTestCase {
    func testATaskIsBegunAndEndedOnce() async {
        let tasks = UIKitBackgroundTasks()
        let token = await tasks.begin(onExpire: {})
        XCTAssertNotNil(token, "the app is in the foreground, so iOS grants one")
        XCTAssertNotEqual(token, UIBackgroundTaskIdentifier.invalid.rawValue)
        await tasks.end(token)
        await tasks.end(token) // ended already: not ended again
        await tasks.end(nil)
        let another = await tasks.begin(onExpire: {})
        XCTAssertNotNil(another)
        await tasks.end(another)
    }
}
