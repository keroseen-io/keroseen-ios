import UIKit
import XCTest
@_spi(KeroseenBindings) @testable import Keroseen

/// What the bindings (React Native, Flutter) get from the SDK, as pure logic:
/// who they are on the wire, the screen names they give, and the capture hook's
/// call and answer. The engine and real windows: BindingEngineTests in the
/// app-hosted tests.
@MainActor
final class BindingTests: XCTestCase {
    static let reactNative = BindingInfo(framework: "react_native", frameworkVersion: "0.88.1", version: "1.0.0")
    static let flutter = BindingInfo(framework: "flutter", frameworkVersion: nil, version: "0.4.0-beta.1+7")

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    // MARK: Wrapper identity

    /// `APP_FRAMEWORKS` in packages/shared/src/contracts/enums.ts.
    static let apiFrameworks: Set<String> = ["capacitor", "cordova", "react_native", "flutter"]

    func testTheFrameworksAreNamesTheAPITakes() {
        for binding in [Self.reactNative, Self.flutter] {
            XCTAssertTrue(Self.apiFrameworks.contains((binding.wire["name"] ?? nil) ?? ""), binding.framework)
        }
    }

    func testTheHeaderNamesTheBindingAfterTheSDK() {
        XCTAssertEqual(SDKInfo.headerValue, "ios/0.1.0", "a native app's is as it was")
        XCTAssertEqual(Self.reactNative.header, "ios/0.1.0 react-native/1.0.0")
        XCTAssertEqual(Self.flutter.header, "ios/0.1.0 flutter/0.4.0-beta.1+7")
    }

    func testTheClientSendsTheHeaderItIsGiven() async throws {
        MockURLProtocol.enqueue(.json(200, ["enabled": true]))
        let client = APIClient(base: URL(string: "https://api.test.keroseen")!, projectKey: "kp_test", bundleId: "com.example.app",
                               sdk: Self.reactNative.header, configuration: MockURLProtocol.configuration())
        _ = await client.fetchConfig()
        XCTAssertEqual(MockURLProtocol.seen.first?.header("X-Keroseen-SDK"), "ios/0.1.0 react-native/1.0.0")
        XCTAssertEqual(client.request("api/app/reports", method: "POST").value(forHTTPHeaderField: "X-Keroseen-SDK"), "ios/0.1.0 react-native/1.0.0")
    }

    func testTheFrameworkVersionIsNullWhenUnknownEmptyOrTooLong() {
        XCTAssertEqual(Self.reactNative.wire, ["name": "react_native", "version": "0.88.1"])
        XCTAssertEqual(Self.flutter.wire, ["name": "flutter", "version": nil])
        XCTAssertEqual(BindingInfo(framework: "flutter", frameworkVersion: "", version: "1").wire, ["name": "flutter", "version": nil])
        let longest = "0.88.0-nightly-" + String(repeating: "a", count: 17)
        XCTAssertEqual(longest.count, 32)
        XCTAssertEqual(BindingInfo(framework: "react_native", frameworkVersion: longest, version: "1").wire["version"] ?? nil, longest)
        XCTAssertNil(BindingInfo(framework: "react_native", frameworkVersion: longest + "a", version: "1").wire["version"] ?? nil,
                     "over the API's 32 characters: none, rather than a report the API refuses")
    }

    // MARK: On the wire (`AppFramework` in contracts/app.ts)

    func testAppContextCarriesTheFrameworkAsTheContractSays() throws {
        var context = WireEncodingTests.context()
        context.framework = Self.reactNative.wire
        let json = try jsonObject(WireJSON.encoder().encode(context))
        XCTAssertEqual(Set(json.keys), WireEncodingTests.appContextKeys.union(["framework"]))
        let framework = try XCTUnwrap(json["framework"] as? [String: Any])
        XCTAssertEqual(Set(framework.keys), ["name", "version"], "a strict object: no other keys")
        XCTAssertEqual(framework["name"] as? String, "react_native")
        XCTAssertEqual(framework["version"] as? String, "0.88.1")

        context.framework = Self.flutter.wire
        let encoded = String(decoding: try WireJSON.encoder().encode(context), as: UTF8.self)
        XCTAssertTrue(encoded.contains(#""framework":{"name":"flutter","version":null}"#), "an unknown version is null: \(encoded)")
    }

    func testABindingsReportIsTheNativeOneWithTheFramework() throws {
        var input = WireEncodingTests.fullInput()
        input.appContext.framework = Self.reactNative.wire
        let expected = WireEncodingTests.nativeReportJSON.replacingOccurrences(
            of: #""disk_free_mb":38000,"#, with: #""disk_free_mb":38000,"framework":{"name":"react_native","version":"0.88.1"},"#)
        XCTAssertEqual(String(decoding: try WireJSON.encoder().encode(input.fitted()), as: UTF8.self), expected)
        input.appContext.framework = nil
        XCTAssertEqual(String(decoding: try WireJSON.encoder().encode(input.fitted()), as: UTF8.self), WireEncodingTests.nativeReportJSON)
    }

    func testAReportWithTheFrameworkReadsBackFromTheQueue() throws {
        // The queue reads a report's data back to take a recording out (413).
        var input = WireEncodingTests.fullInput()
        input.appContext.framework = Self.flutter.wire
        let data = try WireJSON.encoder().encode(input)
        let read = try JSONDecoder().decode(AppReportInput.self, from: data)
        XCTAssertEqual(read.appContext, input.appContext)
        XCTAssertEqual(try WireJSON.encoder().encode(read), data)
    }

    func testTheCheckStepShowsTheFrameworkAsSent() {
        var a = WireEncodingTests.context()
        XCTAssertEqual(DetailsView.appLines(a), ["Example 2.4 (118)", "com.example.app", "TestFlight", "keroseen 0.1.0"], "a native app's lines are as they were")
        a.framework = Self.reactNative.wire
        XCTAssertEqual(DetailsView.appLines(a).last, "react_native 0.88.1")
        a.framework = Self.flutter.wire
        XCTAssertEqual(DetailsView.appLines(a).last, "flutter")
    }

    // MARK: `accepts`

    private func decode(_ json: String) throws -> AppRemoteConfig {
        try WireJSON.decoder().decode(AppRemoteConfig.self, from: Data(json.utf8))
    }

    func testTheFrameworkGoesOnlyToAnAPIThatTakesIt() throws {
        let both = try decode(#"{"enabled":true,"accepts":["device_profile","framework"]}"#)
        XCTAssertTrue(both.acceptsFramework)
        XCTAssertTrue(both.acceptsDeviceProfile)
        XCTAssertTrue(try decode(#"{"enabled":true,"accepts":[7,"framework"]}"#).acceptsFramework)
        for json in [#"{"enabled":true}"#, #"{"enabled":true,"accepts":["device_profile"]}"#, #"{"enabled":true,"accepts":"framework"}"#,
                     #"{"enabled":true,"accepts":["FRAMEWORK"]}"#] {
            XCTAssertFalse(try decode(json).acceptsFramework, json)
        }
        XCTAssertFalse(AppRemoteConfig.fallback.acceptsFramework, "before the API answers")

        var accepting = AppRemoteConfig.fallback
        accepting.acceptsFramework = true
        func framework(_ state: ConfigState) -> Bool {
            EffectiveSettings.resolve(state: state, options: .init(), channel: .debug, microphoneDeclared: false).framework
        }
        XCTAssertTrue(framework(.active(accepting)))
        XCTAssertFalse(framework(.active(.fallback)))
        XCTAssertFalse(framework(.quiet))
    }

    func testAcceptsKeepsBothFieldsInTheCache() throws {
        var config = AppRemoteConfig.fallback
        config.acceptsFramework = true
        let file = ConfigCacheFile(url: temporaryDirectory().appendingPathComponent("config.json"), projectKey: "kp_a", apiBase: URL(string: "https://api.keroseen.io")!)
        file.save(CachedConfig(fetchedAt: Date(), quiet: false, config: config))
        XCTAssertEqual(file.load()?.config?.acceptsFramework, true)
        XCTAssertEqual(file.load()?.config?.acceptsDeviceProfile, false)
        config.acceptsDeviceProfile = true
        XCTAssertEqual(try jsonObject(WireJSON.encoder().encode(config))["accepts"] as? [String], ["device_profile", "framework"])
        config.acceptsFramework = false
        XCTAssertEqual(try jsonObject(WireJSON.encoder().encode(config))["accepts"] as? [String], ["device_profile"])
    }

    // MARK: Screen names

    /// A window showing a UIKit screen with a title.
    private func titledWindow() -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let controller = UIViewController()
        controller.title = "Payment Details"
        window.rootViewController = UINavigationController(rootViewController: controller)
        return window
    }

    func testANativeAppStillNamesScreensFromItsViewControllers() {
        let trail = ScreenTrail()
        let window = titledWindow()
        XCTAssertEqual(trail.current(in: window).name, "Payment Details", "before anything's noted, the top view controller")
        trail.noteTopViewController(in: window)
        XCTAssertEqual(trail.steps.map(\.description), ["Opened Payment Details"])
        let off = ScreenTrail()
        off.trackAutomatically = false
        XCTAssertEqual(off.current(in: window).name, "Payment Details", "trackScreensAutomatically: false leaves the fallback as it was")
    }

    func testABindingNamesEveryScreen() {
        let trail = ScreenTrail()
        trail.namedByBinding = true
        let window = titledWindow()
        trail.noteTopViewController(in: window)
        XCTAssertTrue(trail.steps.isEmpty, "the framework's view controller is never a screen")
        XCTAssertEqual(trail.current(in: window).name, "Unnamed screen")
        trail.recordTap(at: CGPoint(x: 10, y: 10), label: "Pay", in: window)
        XCTAssertEqual(trail.steps.last?.url, appScreenURL(bundleId: trail.bundleId, screenName: "Unnamed screen"))

        trail.track("Checkout › Cart", title: "Your cart")
        trail.noteTopViewController(in: window)
        let screen = trail.current(in: window)
        XCTAssertEqual(screen.name, "Checkout › Cart", "the binding's name (React Navigation's route)")
        XCTAssertEqual(screen.title, "Your cart")
        XCTAssertEqual(trail.steps.filter { $0.type == .navigate }.map(\.description), ["Opened Checkout › Cart"])
    }

    // MARK: The capture hook's call

    private let request = Keroseen.CaptureRequest(size: CGSize(width: 100, height: 200), scale: 2, maskTextInputs: true, maskWebViews: true, maskMedia: true, maskVideo: false)

    private func screen(_ size: CGSize = CGSize(width: 100, height: 200), scale: CGFloat = 2, masks: [CGRect] = [],
                        color: UIColor = .blue) -> Keroseen.CapturedScreen {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        return (image: image, masks: masks)
    }

    /// Runs the hook as the engine does, and waits for `done`.
    private func call(_ hook: @escaping Keroseen.CaptureHook, timeout: TimeInterval = 1) async -> (answer: Keroseen.CapturedScreen?, calls: Int) {
        var answers: [Keroseen.CapturedScreen?] = []
        let answered = expectation(description: "done")
        CaptureHookCall.run(hook, request, timeout: timeout) { answer in
            answers.append(answer)
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: timeout + 2)
        return (answers.first ?? nil, answers.count)
    }

    func testTheHooksAnswerComesBackOnce() async {
        var asked: [Keroseen.CaptureRequest] = []
        let shot = screen()
        let (answer, calls) = await call({ request in
            asked.append(request)
            return shot
        }, timeout: 0.3)
        XCTAssertTrue(answer?.image === shot.image)
        XCTAssertEqual(asked.map(\.size), [CGSize(width: 100, height: 200)])
        XCTAssertEqual(asked.first?.maskTextInputs, true)
        try? await Task.sleep(nanoseconds: 500_000_000) // past the timeout
        XCTAssertEqual(calls, 1, "the timeout after an answer is nothing")
    }

    func testAHookThatFailsOrAnswersNothingIsNoAnswer() async {
        struct Failed: Error {}
        let thrown = await call({ _ in throw Failed() })
        XCTAssertNil(thrown.answer)
        let nothing = await call({ _ in nil })
        XCTAssertNil(nothing.answer)
    }

    func testAHookThatTakesTooLongIsCutOffAndItsLateAnswerDropped() async {
        let finished = expectation(description: "the hook ran to its end")
        var sawCancel = false
        let late = screen(color: .red)
        var answers: [Keroseen.CapturedScreen?] = []
        let started = Date()
        var waited: TimeInterval = 0
        CaptureHookCall.run({ _ in
            // Ignores cancellation, as a hook waiting on a channel might.
            let end = Date().addingTimeInterval(0.6)
            while Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
            sawCancel = Task.isCancelled
            finished.fulfill()
            return late
        }, request, timeout: 0.2) { answer in
            waited = Date().timeIntervalSince(started)
            answers.append(answer)
        }
        await fulfillment(of: [finished], timeout: 2)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(answers.count, 1, "one answer: the timeout's")
        XCTAssertNil(answers.first ?? nil)
        XCTAssertGreaterThanOrEqual(waited, 0.19)
        XCTAssertLessThan(waited, 0.5, "the caller isn't held past the timeout")
        XCTAssertTrue(sawCancel, "the hook's task is cancelled at the timeout")
    }

    func testAHookThatNeverAnswersStillLetsTheCallerGoOn() async {
        let (answer, calls) = await call({ _ in
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in } // never resumed
            return nil
        }, timeout: 0.1)
        XCTAssertNil(answer)
        XCTAssertEqual(calls, 1)
    }

    func testTheTimeoutIsHalfASecond() {
        XCTAssertEqual(Keroseen.captureHookTimeout, 0.5)
    }

    // MARK: The hook's answer as the screenshot

    func testTheHooksMasksArePaintedAgain() {
        let secret = CGRect(x: 10, y: 20, width: 40, height: 30)
        let frame = ScreenCapture.frame(from: screen(masks: [secret], color: .red), request: request) // a mask listed, not painted
        XCTAssertFalse(frame.failedClosed)
        XCTAssertEqual(frame.masks, [secret])
        let pixels = Pixels(frame.image)
        XCTAssertEqual(pixels.count(in: secret) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "the listed mask is grey")
        XCTAssertGreaterThan(pixels.count(Pixels.isSecretRed), 1000, "the rest is the hook's image")
    }

    func testTheHooksImageIsKeptToTheRequestsScale() {
        let three = ScreenCapture.frame(from: screen(scale: 3), request: request)
        XCTAssertFalse(three.failedClosed)
        XCTAssertEqual(three.image.scale, 2)
        XCTAssertEqual(three.image.size, CGSize(width: 100, height: 200))
        XCTAssertEqual(ScreenCapture.frame(from: screen(scale: 1), request: request).image.scale, 1)
        XCTAssertFalse(ScreenCapture.frame(from: screen(CGSize(width: 100.6, height: 199.4)), request: request).failedClosed, "within a point")
    }

    /// Each answer that can't be used makes an all-grey screenshot of the
    /// request's size, never the hook's image.
    func testAnAnswerThatCantBeUsedIsAllGrey() {
        var answers: [(String, Keroseen.CapturedScreen?)] = [
            ("none", nil),
            ("an empty image", (image: UIImage(), masks: [])),
            ("its size in pixels: UIImage(data:) without the scale", screen(CGSize(width: 200, height: 400), scale: 1, color: .red)),
            ("half the size", screen(CGSize(width: 50, height: 100), color: .red)),
            ("a point too wide", screen(CGSize(width: 101.5, height: 200), color: .red)),
        ]
        for bad in [CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10), CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 10), .null, .infinite] {
            answers.append(("a mask that can't be placed: \(bad)", screen(masks: [CGRect(x: 0, y: 0, width: 5, height: 5), bad], color: .red)))
        }
        for (what, answer) in answers {
            let frame = ScreenCapture.frame(from: answer, request: request)
            XCTAssertTrue(frame.failedClosed, what)
            XCTAssertEqual(frame.masks, [], what)
            XCTAssertEqual(frame.image.size, request.size, what)
            let pixels = Pixels(frame.image)
            XCTAssertEqual(pixels.count { !Pixels.isMaskGrey($0, $1, $2) }, 0, "all grey: \(what)")
        }
    }
}
