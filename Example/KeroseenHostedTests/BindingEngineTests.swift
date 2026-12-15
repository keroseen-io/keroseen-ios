import UIKit
import XCTest
@_spi(KeroseenBindings) @testable import Keroseen

/// The SDK as a binding (React Native, Flutter) drives it, in the host app:
/// who it says it is on the wire, the screen names it gives, and its capture
/// hook, with the grey screenshot that stands in whenever the hook's can't be
/// used. Each engine is started on its own folder against `HostedAPI`, as in
/// EngineTests.
@MainActor
final class BindingEngineTests: XCTestCase {
    private var root: URL!
    private var engine: Engine?
    private var window: UIWindow?
    private var savedDefaults: [String: Any?] = [:]

    static let reactNative = BindingInfo(framework: "react_native", frameworkVersion: "0.88.1", version: "1.0.0")

    /// The settings `Engine.shared` has applied: at ready, then after asking.
    private var sharedApplies = 0

    /// Counts them, for a test that starts `Engine.shared` (`tearDown`).
    private func countSharedApplies() {
        DiagnosticsSeam.hook = { [weak self] in self?.sharedApplies += 1 }
    }

    override func setUp() async throws {
        try await super.setUp()
        root = Hosted.temporaryRoot(name)
        HostedAPI.reset()
        for key in ["io.keroseen.tipShown", "io.keroseen.recordingConsent"] {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
        }
        UserDefaults.standard.set(true, forKey: "io.keroseen.tipShown")
    }

    override func tearDown() async throws {
        Hosted.tearDown(engine)
        engine = nil
        window?.isHidden = true
        window = nil
        if let shared = Engine.shared {
            Hosted.tearDown(shared)
            // It asks 127.0.0.1:9 for its settings, which refuses a moment later:
            // wait for that (its second settings applied, `countSharedApplies`),
            // so it doesn't apply the defaults to the process's network log
            // during the next test.
            await Hosted.wait("Engine.shared's settings asked for", timeout: 30) { shared.ready && self.sharedApplies >= 2 }
        }
        DiagnosticsSeam.hook = nil
        sharedApplies = 0
        Engine.shared = nil
        Keroseen.waitingCaptureHook = nil
        for (key, value) in savedDefaults {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    /// An engine a binding started (or a native app's, with nil), against a
    /// project whose API takes `framework` unless told otherwise.
    private func start(_ key: String, binding: BindingInfo? = BindingEngineTests.reactNative, accepts: [String] = ["framework"],
                       file: StaticString = #filePath, line: UInt = #line) async -> Engine {
        var config = HostedAPI.config()
        config["accepts"] = accepts
        HostedAPI.setConfig(config)
        let e = Engine(projectKey: key, options: Hosted.options)
        if let binding { e.bind(binding, captureHook: nil) }
        engine = e
        e.start(root: root, session: { HostedAPI.configuration() })
        await Hosted.wait("the engine and its settings", file: file, line: line) { e.ready && e.settings.projectName == "Meridian Health" }
        return e
    }

    /// Shows a UIKit screen with a title and a blue block, as the key window.
    @discardableResult
    private func showScreen() -> UIWindow {
        let window = UIWindow(windowScene: Hosted.scene)
        window.frame = Hosted.scene.coordinateSpace.bounds
        let controller = UIViewController()
        controller.title = "Payment Details"
        controller.view.backgroundColor = .white
        let blue = UIView(frame: CGRect(x: 20, y: 120, width: 200, height: 60))
        blue.backgroundColor = .blue
        controller.view.addSubview(blue)
        window.rootViewController = UINavigationController(rootViewController: controller)
        window.makeKeyAndVisible()
        self.window = window
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        return window
    }

    /// The masked screenshot a hook would answer: the request's size, blue,
    /// with a red secret it lists as masked but doesn't paint.
    private static let secret = CGRect(x: 40, y: 60, width: 120, height: 50)
    private static func hookScreen(_ request: Keroseen.CaptureRequest) -> Keroseen.CapturedScreen {
        let format = UIGraphicsImageRendererFormat()
        format.scale = request.scale
        let image = UIGraphicsImageRenderer(size: request.size, format: format).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(origin: .zero, size: request.size))
            UIColor.red.setFill()
            context.fill(secret)
        }
        return (image: image, masks: [secret])
    }

    private var draft: ReportDraft? { Hosted.sheet?.rootView.draft }

    private func closeSheet(_ engine: Engine) async {
        Hosted.sheet?.rootView.actions.cancel()
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }
    }

    /// The screenshot that stands in for a hook's that can't be used: the
    /// window's size, every pixel grey, said to be so.
    private func assertAllGrey(_ frame: ScreenCapture.Frame, _ host: UIWindow, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(frame.failedClosed, file: file, line: line)
        XCTAssertEqual(frame.image.size, host.bounds.size, file: file, line: line)
        XCTAssertEqual(Pixels(frame.image).count { !Pixels.isMaskGrey($0, $1, $2) }, 0, "never the window drawn without the hook's masks", file: file, line: line)
    }

    // MARK: Wrapper identity

    func testABindingSaysWhoItIsAndItsFrameworkGoesToAnAPIThatTakesIt() async throws {
        let key = Hosted.key()
        let engine = await start(key)
        let config = try XCTUnwrap(HostedAPI.seen(by: key).first { $0.path == "/api/app/config" })
        XCTAssertEqual(config.headers["X-Keroseen-SDK"], "ios/\(Keroseen.sdkVersion) react-native/1.0.0")
        XCTAssertTrue(engine.settings.framework)

        let id = try XCTUnwrap(engine.silentReport(comment: "The total is wrong", severity: nil, screenName: "Cart", attachments: []))
        await Hosted.wait("the report") { !HostedAPI.reportRequests(key).isEmpty }
        let report = try XCTUnwrap(HostedAPI.reportRequests(key).first)
        XCTAssertEqual(report.headers["Idempotency-Key"], id.uuidString.lowercased())
        XCTAssertEqual(report.headers["X-Keroseen-SDK"], "ios/\(Keroseen.sdkVersion) react-native/1.0.0")
        let context = try XCTUnwrap(report.data["app_context"] as? [String: Any])
        let framework = try XCTUnwrap(context["framework"] as? [String: Any])
        XCTAssertEqual(framework as NSDictionary, ["name": "react_native", "version": "0.88.1"])
        XCTAssertEqual(context["sdk_version"] as? String, Keroseen.sdkVersion)
    }

    func testAnAPIThatDoesntTakeTheFrameworkGetsNoneButStillHearsTheBinding() async throws {
        let key = Hosted.key()
        let engine = await start(key, binding: BindingInfo(framework: "flutter", frameworkVersion: nil, version: "0.3.0"), accepts: ["device_profile"])
        XCTAssertFalse(engine.settings.framework)
        _ = try XCTUnwrap(engine.silentReport(comment: "Sync failed", severity: nil, screenName: "Home", attachments: []))
        await Hosted.wait("the report") { !HostedAPI.reportRequests(key).isEmpty }
        let report = try XCTUnwrap(HostedAPI.reportRequests(key).first)
        XCTAssertEqual(report.headers["X-Keroseen-SDK"], "ios/\(Keroseen.sdkVersion) flutter/0.3.0", "the header isn't validated, so it always says")
        let context = try XCTUnwrap(report.data["app_context"] as? [String: Any])
        XCTAssertNil(context["framework"], "the API would refuse a key it doesn't take")
    }

    func testANativeAppSendsNeitherEvenToAnAPIThatTakesTheFramework() async throws {
        let key = Hosted.key()
        let engine = await start(key, binding: nil)
        XCTAssertEqual(engine.sdkHeader, SDKInfo.headerValue)
        XCTAssertNil(engine.framework)
        XCTAssertTrue(engine.settings.framework, "the API takes it…")
        _ = try XCTUnwrap(engine.silentReport(comment: "Checkout froze", severity: nil, screenName: "Checkout", attachments: []))
        await Hosted.wait("the report") { !HostedAPI.reportRequests(key).isEmpty }
        for seen in HostedAPI.seen(by: key) {
            XCTAssertEqual(seen.headers["X-Keroseen-SDK"], "ios/\(Keroseen.sdkVersion)", "\(seen.path): exactly as before")
        }
        let report = try XCTUnwrap(HostedAPI.reportRequests(key).first)
        let context = try XCTUnwrap(report.data["app_context"] as? [String: Any])
        XCTAssertNil(context["framework"], "…but a native app has none to send")
        XCTAssertEqual(Set(context.keys), ["bundle_id", "app_name", "app_version", "app_build", "channel", "device_model", "os_name", "os_version",
                                           "locale", "screen_width", "screen_height", "screen_scale", "orientation", "network_type",
                                           "battery_level", "low_power_mode", "memory_free_mb", "disk_free_mb", "sdk_version"])
    }

    // MARK: Screen names

    func testABindingsScreensAreTheOnesItNamesANativeAppsAsBefore() async throws {
        showScreen()
        let native = await start(Hosted.key() + "native", binding: nil)
        XCTAssertEqual(native.trail.current(in: ScreenCapture.hostKeyWindow()).name, "Payment Details", "a native app: the top view controller")
        Hosted.tearDown(native)

        let key = Hosted.key()
        let engine = await start(key)
        let host = ScreenCapture.hostKeyWindow()
        engine.trail.noteTopViewController(in: try XCTUnwrap(host))
        XCTAssertEqual(engine.trail.current(in: host).name, "Unnamed screen", "never the framework's view controller")
        _ = try XCTUnwrap(engine.silentReport(comment: "First", severity: nil, screenName: nil, attachments: []))
        engine.trail.track("Checkout › Cart", title: "Your cart") // Keroseen.trackScreen, as a binding calls it
        _ = try XCTUnwrap(engine.silentReport(comment: "Second", severity: nil, screenName: nil, attachments: []))
        await Hosted.wait("both reports") { HostedAPI.reportRequests(key).count == 2 }
        let reports = HostedAPI.reportRequests(key).map(\.data)
        XCTAssertEqual(reports.compactMap { $0["screen_name"] as? String }.sorted(), ["Checkout › Cart", "Unnamed screen"])
        let second = try XCTUnwrap(reports.first { $0["comment"] as? String == "Second" })
        XCTAssertEqual(second["screen_title"] as? String, "Your cart")
        let trail = (second["screen_trail"] as? [[String: Any]] ?? []).compactMap { $0["description"] as? String }
        XCTAssertEqual(trail, ["Opened Checkout › Cart"], "no view controller in the trail")
    }

    // MARK: The capture hook

    func testTheSheetShowsTheHooksScreenshotWithItsMasksAndNoRecording() async throws {
        let host = showScreen()
        let engine = await start(Hosted.key())
        var requests: [Keroseen.CaptureRequest] = []
        engine.captureHook = { request in
            requests.append(request)
            try await Task.sleep(nanoseconds: 100_000_000) // a frame or so, as Flutter's would
            return Self.hookScreen(request)
        }
        var opened: [KeroseenTrigger] = []
        Keroseen.onOpen = { opened.append($0) }

        engine.beginReport(.floatingButton)
        XCTAssertTrue(engine.capturing)
        engine.beginReport(.shake) // while the hook draws
        await Hosted.wait("the sheet") { self.draft != nil }
        XCTAssertFalse(engine.capturing)
        XCTAssertEqual(opened, [.floatingButton], "one report at a time")
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.size, host.bounds.size)
        XCTAssertEqual(request.scale, min(host.screen.scale, 2))
        XCTAssertTrue(request.maskTextInputs, "the project's mask_text_inputs")
        XCTAssertTrue(request.maskWebViews)
        XCTAssertTrue(request.maskMedia)
        XCTAssertFalse(request.maskVideo, "video players show unless the app masks them")

        let draft = try XCTUnwrap(draft)
        XCTAssertTrue(engine.settings.screenRecording, "the project allows recording…")
        XCTAssertFalse(draft.settings.screenRecording, "…but the sheet doesn't offer it while a hook takes the screenshots")
        XCTAssertFalse(draft.capture.failedClosed)
        XCTAssertEqual(draft.capture.masks, [Self.secret])
        XCTAssertEqual(draft.capture.image.size, host.bounds.size)
        let pixels = Pixels(draft.capture.image)
        XCTAssertEqual(pixels.count(Pixels.isSecretRed), 0, "the mask the hook listed is painted")
        XCTAssertGreaterThan(pixels.count(Pixels.isMarkerBlue), 1000, "it's the hook's image, not the window")
        await closeSheet(engine)

        engine.captureHook = nil
        engine.beginReport(.showReporter)
        await Hosted.wait("the sheet") { self.draft != nil }
        XCTAssertTrue(try XCTUnwrap(self.draft).settings.screenRecording, "recording is back once the hook goes")
        await closeSheet(engine)
    }

    func testAHookRegisteredWhileTheSheetIsOpenStopsARecordingStarting() async throws {
        showScreen()
        let engine = await start(Hosted.key())
        engine.rememberRecordingConsent()
        engine.beginReport(.showReporter)
        await Hosted.wait("the sheet") { self.draft != nil }
        XCTAssertTrue(try XCTUnwrap(draft).settings.screenRecording, "offered when the sheet opened")
        engine.captureHook = { request in Self.hookScreen(request) }
        Hosted.sheet?.rootView.actions.record()
        await Hosted.settle(0.6)
        XCTAssertNotNil(Hosted.sheet, "the sheet stays: no recording starts")
        XCTAssertTrue(Hosted.overlayViews(RecordingPill.self, engine).isEmpty, "no recording bar")
        await closeSheet(engine)
    }

    func testAHookThatFailsAnswersNothingOrSomethingUnusableGivesAGreyScreenshot() async throws {
        let host = showScreen()
        let engine = await start(Hosted.key())
        struct Failed: Error {}
        let wrongSize = Self.hookScreen(.init(size: CGSize(width: host.bounds.width * 2, height: host.bounds.height * 2), scale: 1,
                                              maskTextInputs: true, maskWebViews: true, maskMedia: true, maskVideo: false))
        let hooks: [Keroseen.CaptureHook] = [
            { _ in throw Failed() },
            { _ in nil },
            { _ in (image: UIImage(), masks: []) },
            { _ in wrongSize }, // made from bytes without the scale: its size is in pixels
            { request in (image: Self.hookScreen(request).image, masks: [CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)]) },
        ]
        for hook in hooks {
            var calls = 0
            engine.captureHook = { request in
                calls += 1
                return try await hook(request)
            }
            engine.beginReport(.showReporter)
            await Hosted.wait("the sheet") { self.draft != nil }
            XCTAssertEqual(calls, 1)
            assertAllGrey(try XCTUnwrap(draft).capture, host)
            await closeSheet(engine)
        }
    }

    func testAHookThatTakesTooLongGivesAGreyScreenshotAndItsLateAnswerIsDropped() async throws {
        let host = showScreen()
        let engine = await start(Hosted.key())
        var opened = 0
        Keroseen.onOpen = { _ in opened += 1 }
        var finished = false
        engine.captureHook = { request in
            // Ignores cancellation, as a hook waiting on a channel might.
            let end = Date().addingTimeInterval(2.5)
            while Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
            finished = true
            return Self.hookScreen(request)
        }
        engine.beginReport(.showReporter)
        await Hosted.wait("the sheet") { self.draft != nil }
        XCTAssertFalse(finished, "the sheet didn't wait for the hook")
        let draft = try XCTUnwrap(draft)
        assertAllGrey(draft.capture, host)
        await Hosted.wait("the hook to finish") { finished }
        await Hosted.settle(0.2)
        XCTAssertTrue(self.draft === draft, "the late answer changes nothing")
        XCTAssertEqual(opened, 1)
        await closeSheet(engine)
    }

    func testNothingOpensIfTheProjectGoesQuietWhileTheHookDraws() async throws {
        showScreen()
        let engine = await start(Hosted.key())
        var opened: [KeroseenTrigger] = []
        Keroseen.onOpen = { opened.append($0) }
        engine.captureHook = { [weak engine] request in
            engine?.apply(.quiet)
            return Self.hookScreen(request)
        }
        engine.beginReport(.showReporter)
        await Hosted.wait("the hook") { !engine.capturing }
        await Hosted.settle(0.3)
        XCTAssertNil(Hosted.reporterWindow)
        XCTAssertEqual(opened, [])
    }

    func testASilentReportSendsTheHooksScreenshot() async throws {
        let host = showScreen()
        let key = Hosted.key()
        let engine = await start(key)
        var calls = 0
        engine.captureHook = { request in
            calls += 1
            return Self.hookScreen(request)
        }
        let id = try XCTUnwrap(engine.silentReport(comment: "Sync failed", severity: nil, screenName: "Home", attachments: []), "the id comes back at once")
        await Hosted.wait("the report") { !HostedAPI.reportRequests(key).isEmpty }
        XCTAssertEqual(calls, 1)
        let report = try XCTUnwrap(HostedAPI.reportRequests(key).first)
        XCTAssertEqual(report.headers["Idempotency-Key"], id.uuidString.lowercased())
        let jpeg = try XCTUnwrap(report.parts.first { $0.name == "screenshot" }?.body)
        // A JPEG reads back at scale 1: its points are the screenshot's pixels.
        let pixels = Pixels(try XCTUnwrap(UIImage(data: jpeg)))
        let factor = min(host.screen.scale, 2)
        XCTAssertEqual(CGFloat(pixels.width), host.bounds.width * factor, accuracy: 1, "the hook's image, at the request's scale")
        // JPEG blurs edges, so inside the mask, away from them.
        let inner = Self.secret.insetBy(dx: 4, dy: 4)
        let mask = CGRect(x: inner.minX * factor, y: inner.minY * factor, width: inner.width * factor, height: inner.height * factor)
        XCTAssertEqual(pixels.count(in: mask, Pixels.isSecretRed), 0, "the listed mask is grey in what's sent")
        XCTAssertGreaterThan(pixels.count(in: mask, Pixels.isMaskGrey), 1000)
        XCTAssertGreaterThan(pixels.count(Pixels.isMarkerBlue), 1000, "the hook's image")
    }

    // MARK: Network calls

    /// Records a call as React Native's module does, from its own queue.
    private func recordFromBindingQueue(_ path: String) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                Keroseen.recordNetworkCall(method: "GET", url: "https://api.app.example\(path)?token=t0k", status: 200, durationMs: 50, startedAt: Date())
                done.resume()
            }
        }
    }

    private var networkURLs: [String] { NetworkLog.shared.snapshot().map(\.url) }

    /// A binding's engine on this test's folder, not waiting for its settings.
    private func startBinding(_ key: String) async -> Engine {
        let e = Engine(projectKey: key, options: Hosted.options)
        e.bind(Self.reactNative, captureHook: nil)
        engine = e
        e.start(root: root, session: { HostedAPI.configuration() })
        await Hosted.wait("the engine") { e.ready }
        return e
    }

    /// The network log is the process's: each of these starts and ends with
    /// it empty and its settings unknown.
    private func resetNetworkLog() {
        NetworkLog.shared.settings = .init()
        NetworkLog.shared.clear()
    }

    /// A project an admin paused (`config.paused`; the API also answers
    /// `enabled: false` then, which `switchedOff` stands for).
    private static var paused: [String: Any] {
        var json = HostedAPI.config()
        var config = json["config"] as? [String: Any] ?? [:]
        config["paused"] = true
        json["config"] = config
        return json
    }

    func testABindingsFirstNetworkCallsAreKeptThroughTheProjectsAnswerAndGoInItsReports() async throws {
        resetNetworkLog()
        defer { resetNetworkLog() }
        _ = showScreen()
        await recordFromBindingQueue("/before-start")
        HostedAPI.holdConfig()
        let key = Hosted.key()
        let engine = await startBinding(key)
        XCTAssertTrue(engine.settings.active, "nothing saved, so the defaults stand in meanwhile")
        XCTAssertFalse(NetworkLog.shared.settings.known)
        await recordFromBindingQueue("/while-asking")
        XCTAssertEqual(networkURLs, ["https://api.app.example/before-start", "https://api.app.example/while-asking"])

        HostedAPI.releaseConfig()
        await Hosted.wait("the settings") { engine.settings.projectName == "Meridian Health" }
        XCTAssertEqual(networkURLs, ["https://api.app.example/before-start", "https://api.app.example/while-asking"])
        await recordFromBindingQueue("/after")
        XCTAssertEqual(networkURLs.last, "https://api.app.example/after", "and then at once")

        _ = try XCTUnwrap(engine.silentReport(comment: "Sync failed", severity: nil, screenName: "Home", attachments: []))
        await Hosted.wait("the report") { !HostedAPI.reportRequests(key).isEmpty }
        let report = try XCTUnwrap(HostedAPI.reportRequests(key).first)
        let calls = try XCTUnwrap(report.data["network_log"] as? [[String: Any]])
        XCTAssertEqual(calls.compactMap { $0["url"] as? String },
                       ["https://api.app.example/before-start", "https://api.app.example/while-asking", "https://api.app.example/after"])
        XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: calls), as: UTF8.self).contains("t0k"), "never the query")
    }

    func testABindingsAndTheHelpersFirstCallsAreDroppedWhenThePausedProjectAnswers() async throws {
        resetNetworkLog()
        defer { resetNetworkLog() }
        HostedAPI.setConfig(Self.paused)
        await recordFromBindingQueue("/before-start")
        HostedAPI.holdConfig()
        let engine = await startBinding(Hosted.key())
        await recordFromBindingQueue("/while-asking")
        // The app's own instrumented session, through the helper, meanwhile.
        let configuration = HostedAPI.configuration()
        Keroseen.instrument(configuration)
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        _ = try await session.data(from: URL(string: "https://api.hosted.test/native?token=t0k")!)
        XCTAssertEqual(networkURLs, ["https://api.app.example/before-start", "https://api.app.example/while-asking", "https://api.hosted.test/native"],
                       "kept while the project is asked")

        HostedAPI.releaseConfig()
        await Hosted.wait("quiet") { engine.configState == .quiet && NetworkLog.shared.settings.known }
        XCTAssertEqual(networkURLs, [], "the kill switch: the binding's and the helper's dropped once it answers")
        await recordFromBindingQueue("/after")
        _ = try await session.data(from: URL(string: "https://api.hosted.test/native-after")!)
        XCTAssertEqual(networkURLs, [], "nor any while it's paused")
    }

    func testARefusedKeyAtTheFirstAskDropsABindingsFirstCalls() async throws {
        resetNetworkLog()
        defer { resetNetworkLog() }
        HostedAPI.setConfig(HostedAPI.config(), status: 401)
        await recordFromBindingQueue("/before-start")
        HostedAPI.holdConfig()
        let engine = await startBinding(Hosted.key())
        await recordFromBindingQueue("/while-asking")
        XCTAssertEqual(networkURLs.count, 2)
        HostedAPI.releaseConfig()
        await Hosted.wait("quiet") { engine.configState == .quiet && NetworkLog.shared.settings.known }
        XCTAssertTrue(engine.refused)
        XCTAssertEqual(networkURLs, [])
    }

    func testWithSavedSettingsABindingsNetworkCallsAreKeptOnceTheEngineIsReady() async throws {
        resetNetworkLog()
        defer { resetNetworkLog() }
        let key = Hosted.key()
        var remote = AppRemoteConfig.fallback
        remote.projectName = "Meridian Health"
        Hosted.cache(root, key: key).save(CachedConfig(fetchedAt: Date(), quiet: false, config: remote))
        await recordFromBindingQueue("/before-start")
        _ = await startBinding(key)
        XCTAssertTrue(NetworkLog.shared.settings.known, "the saved answer is the project's")
        XCTAssertEqual(networkURLs, ["https://api.app.example/before-start"])
        XCTAssertEqual(HostedAPI.configRequests(key), 0, "fresh, so not asked again")
    }

    func testSavedOffOrRefusedSettingsDropABindingsFirstCallsAtLaunch() async throws {
        defer { resetNetworkLog() }
        var remote = AppRemoteConfig.fallback
        remote.projectName = "Meridian Health"
        for refused in [false, true] {
            resetNetworkLog()
            let key = Hosted.key() + (refused ? "Refused" : "Off")
            Hosted.cache(root, key: key).save(CachedConfig(fetchedAt: Date(), quiet: true, config: remote, refused: refused ? true : nil))
            await recordFromBindingQueue("/before-start")
            let engine = await startBinding(key)
            XCTAssertTrue(NetworkLog.shared.settings.known, "the saved answer is the project's")
            XCTAssertEqual(networkURLs, [], refused ? "a refused key" : "paused or switched off")
            if refused {
                // A refused key is asked about again at the next launch: here the project answers, on.
                await Hosted.wait("the answer") { engine.settings.active }
                await recordFromBindingQueue("/after")
                XCTAssertEqual(networkURLs, ["https://api.app.example/after"])
            }
            Hosted.tearDown(engine)
        }
    }

    func testAnOfflineFirstLaunchKeepsABindingsCallsUntilAnAnswerThatSaysOff() async throws {
        resetNetworkLog()
        var applies = 0
        DiagnosticsSeam.hook = { applies += 1 }
        defer {
            DiagnosticsSeam.hook = nil
            resetNetworkLog()
        }
        HostedAPI.setConfig(HostedAPI.config(), status: 503)
        await recordFromBindingQueue("/before-start")
        let key = Hosted.key()
        let engine = await startBinding(key)
        await Hosted.wait("the failed ask applied") { applies >= 2 }
        XCTAssertEqual(HostedAPI.configRequests(key), 1)
        XCTAssertTrue(engine.settings.active, "the defaults stand in")
        XCTAssertFalse(NetworkLog.shared.settings.known, "nothing saved and no answer: the next answer decides")
        await recordFromBindingQueue("/offline")
        XCTAssertEqual(networkURLs, ["https://api.app.example/before-start", "https://api.app.example/offline"])

        // The network comes back, and the project answers: switched off.
        HostedAPI.setConfig(HostedAPI.config(enabled: false))
        engine.lastConfigAttempt = Date().addingTimeInterval(-61)
        engine.networkChanged(Hosted.offline)
        engine.networkChanged(Hosted.wifi)
        await Hosted.wait("the answer") { engine.configState == .quiet && NetworkLog.shared.settings.known }
        XCTAssertEqual(HostedAPI.configRequests(key), 2)
        XCTAssertEqual(networkURLs, [], "dropped by the first real answer")
    }

    // MARK: The entry points a binding calls

    func testABindingStartsTheSDKAndRegistersItsHookBeforeOrAfter() async throws {
        XCTAssertNil(Engine.shared)
        let hook: Keroseen.CaptureHook = { _ in nil }
        Keroseen.setCaptureHook(hook)
        XCTAssertNotNil(Keroseen.waitingCaptureHook, "kept for start")
        countSharedApplies()
        Keroseen.start(projectKey: "kp_binding_start", options: .init(apiBase: URL(string: "http://127.0.0.1:9")!, triggers: .init(firstRunTip: false)),
                       framework: "react_native", frameworkVersion: "0.88.1", bindingVersion: "1.0.0")
        let engine = try XCTUnwrap(Engine.shared)
        XCTAssertEqual(engine.sdkHeader, "ios/\(Keroseen.sdkVersion) react-native/1.0.0")
        XCTAssertEqual(engine.framework, ["name": "react_native", "version": "0.88.1"])
        XCTAssertTrue(engine.trail.namedByBinding)
        XCTAssertNotNil(engine.captureHook, "the hook registered before start is the engine's")
        XCTAssertNil(Keroseen.waitingCaptureHook)
        await Hosted.wait("the engine") { engine.ready }

        Keroseen.setCaptureHook(nil)
        XCTAssertNil(engine.captureHook, "removed after start")
        Keroseen.setCaptureHook(hook)
        XCTAssertNotNil(engine.captureHook, "and registered after start")

        Keroseen.start(projectKey: "kp_app_start") // an app's own start, later: the first wins
        XCTAssertTrue(Engine.shared === engine)
        XCTAssertEqual(engine.sdkHeader, "ios/\(Keroseen.sdkVersion) react-native/1.0.0")
    }

    func testAnAppsStartFirstDropsABindingsWaitingHook() async throws {
        Keroseen.setCaptureHook { _ in nil }
        countSharedApplies()
        Keroseen.start(projectKey: "kp_app_first", options: .init(apiBase: URL(string: "http://127.0.0.1:9")!, triggers: .init(firstRunTip: false)))
        let engine = try XCTUnwrap(Engine.shared)
        XCTAssertNil(engine.captureHook, "a native engine never draws through a binding's hook")
        XCTAssertNil(Keroseen.waitingCaptureHook)
        XCTAssertEqual(engine.sdkHeader, SDKInfo.headerValue)
        XCTAssertFalse(engine.trail.namedByBinding)
        await Hosted.wait("the engine") { engine.ready }
    }

    func testAFrameworkKeroseenDoesntKnowLeavesItOff() {
        Keroseen.setCaptureHook { _ in nil }
        Keroseen.start(projectKey: "kp_expo", framework: "expo", frameworkVersion: "56", bindingVersion: "1.0.0")
        XCTAssertNil(Engine.shared, "Expo apps are react_native")
        XCTAssertNil(Keroseen.waitingCaptureHook, "its hook isn't kept")
        Keroseen.start(projectKey: "  ", framework: "flutter", frameworkVersion: nil, bindingVersion: "1.0.0")
        XCTAssertNil(Engine.shared, "a blank key, as for an app")
    }
}
