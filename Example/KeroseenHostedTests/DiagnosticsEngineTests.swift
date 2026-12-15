import UIKit
import XCTest
@testable import Keroseen
@testable import KeroseenDiagnostics

/// KeroseenDiagnostics in the host app with a real engine against
/// `HostedAPI`, through the live seam (`Host.live`, `DiagnosticsSeam`): what
/// core hands the library (its identity, the switches, a refusal against a
/// pause, the screen the app named), a handled error end to end, the
/// library's own `401` sending core quiet, the project turning handled errors
/// off or pausing, and core with the library not started sending and keeping
/// exactly what it did. (This host app links the library, and the seam is
/// pulled by the library, so a library that isn't started is an app with core
/// alone; footprint.sh's otool check and WireEncodingTests hold the app that
/// doesn't link it at all.) The test engine stands in as `Engine.shared` and is taken out
/// again, so StartCostTests (which has to run last) still finds none.
@MainActor
final class DiagnosticsEngineTests: XCTestCase {
    private var root: URL!
    private var engine: Engine?
    private var library: Diagnostics?

    override func setUp() async throws {
        try await super.setUp()
        root = Hosted.temporaryRoot(name)
        HostedAPI.reset()
        XCTAssertNil(Engine.shared, "nothing has started the shared engine yet")
    }

    override func tearDown() async throws {
        DiagnosticsSeam.observe(nil)
        Engine.shared = nil
        Hosted.tearDown(engine)
        engine = nil
        library = nil
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private var folder: URL { root.appendingPathComponent("diagnostics", isDirectory: true) }

    private func start(_ key: String, waitForConfig: Bool = true) async -> Engine {
        let e = await Hosted.startEngine(key: key, root: root, waitForConfig: waitForConfig)
        engine = e
        return e
    }

    /// The library on this test's folder, following `engine` through the live seam.
    private func startLibrary(for engine: Engine) -> Diagnostics {
        Engine.shared = engine
        let d = Diagnostics(folder: folder, answer: root.appendingPathComponent("allowed"), host: .live, configuration: HostedAPI.configuration())
        d.gather = 0.05
        d.start(requireConsent: false)
        library = d
        return d
    }

    private func queued(_ d: Diagnostics) -> Int { d.queue.sync { d.files().count } }

    /// Since when the library has collected crash reports, as its marks' file says.
    private func crashesSince(_ d: Diagnostics) -> Double? {
        let written = (try? Data(contentsOf: d.marksFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return written?[Diagnostics.sinceKey + "crash"] as? Double
    }

    @inline(never)
    private func recordACheckoutError(_ d: Diagnostics) {
        let saved = Diagnostics.shared
        Diagnostics.shared = d
        defer { Diagnostics.shared = saved }
        KeroseenDiagnostics.record(CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "No access for ana@example.com"]),
                                   context: "Checkout")
    }

    // MARK: What core hands over

    func testCoreHandsTheLibraryItsIdentityTheSwitchesAndWhyItsQuiet() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(HostedAPI.config(diagnostics: ["handled_errors", "exception_messages"]))
        let engine = await start(key)
        var view = try XCTUnwrap(engine.forDiagnostics)
        XCTAssertEqual(view.base, "https://api.hosted.test")
        XCTAssertEqual(view.key, key)
        XCTAssertEqual(view.sdk, "ios/\(Keroseen.sdkVersion)")
        XCTAssertFalse(view.wifiOnly)
        XCTAssertEqual(view.switches, Diagnostics.Switch.handledErrors | Diagnostics.Switch.exceptionMessages)
        XCTAssertFalse(view.refused)
        XCTAssertEqual(view.channel, "debug")

        // The item's app_context, from the app's bundle and the device.
        let host = try XCTUnwrap(HostView(view))
        XCTAssertEqual(host.bundleId, "io.keroseen.example")
        XCTAssertEqual(host.context.appName, "keroseen Example")
        XCTAssertEqual(host.context.appVersion, "1.0")
        XCTAssertEqual(host.context.appBuild, "1")
        XCTAssertEqual(host.context.channel, "debug")
        XCTAssertEqual(host.context.deviceModel, ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"])
        XCTAssertTrue(host.context.deviceModel.contains(","), "a model identifier, not a name: \(host.context.deviceModel)")
        XCTAssertEqual(host.context.osName, UIDevice.current.systemName)
        XCTAssertEqual(host.context.osVersion, UIDevice.current.systemVersion)

        // Each answer is saved to the config cache in a detached task, and
        // detached tasks run in no set order: on a busy CI runner an earlier
        // answer's save landed after the refusal's and overwrote it (PR #4's
        // run on aee807c). So each save is on disk before the next fetch.
        let cache = Hosted.cache(root, key: key)
        await Hosted.wait("the first answer saved") { cache.load()?.quiet == false }

        // Paused: quiet, every switch off, not refused (what's queued goes).
        var paused = HostedAPI.config(diagnostics: ["handled_errors"])
        paused["config"] = ["paused": true]
        HostedAPI.setConfig(paused)
        Hosted.makeSettingsStale(engine)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await Hosted.wait("paused") { engine.configState == .quiet }
        view = try XCTUnwrap(engine.forDiagnostics)
        XCTAssertEqual(view.switches, 0)
        XCTAssertFalse(view.refused)
        await Hosted.wait("the pause saved") { cache.load().map { $0.quiet && $0.refused == nil } == true }

        // Refused: the API says 401 (what's queued waits).
        HostedAPI.setConfig(["error": "Unknown project key", "code": "app_key_invalid"], status: 401)
        Hosted.makeSettingsStale(engine)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await Hosted.wait("refused") { engine.forDiagnostics?.refused == true }
        XCTAssertEqual(engine.forDiagnostics?.switches, 0)
        // And the refusal on disk before the next launch reads it: on a busy
        // CI runner the next engine read the cache first (main's run after
        // PR #6).
        await Hosted.wait("the refusal saved") { cache.load()?.refused == true }

        // The next launch starts refused, from the cache.
        Hosted.tearDown(engine)
        let next = Engine(projectKey: key, options: Hosted.options)
        self.engine = next
        XCTAssertNil(next.forDiagnostics, "nothing before the engine is ready")
        next.start(root: root, session: { HostedAPI.configuration() })
        await Hosted.wait("ready") { next.ready }
        XCTAssertEqual(next.forDiagnostics?.refused, true)
    }

    func testTheScreenIsOneTheAppNamedNeverAViewControllersTitle() async throws {
        let engine = await start(Hosted.key())
        Engine.shared = engine
        XCTAssertNil(DiagnosticsSeam.screen(), "nothing named yet")
        engine.trail.track("Checkout › Payment", title: "Pay £40 to Dr Ana Lim")
        XCTAssertEqual(DiagnosticsSeam.screen(), "Checkout › Payment", "the name, not the title")
        // A view controller whose title is what's on screen: reports may name it, a handled error never.
        let titled = UIViewController()
        titled.title = "Ana Lim"
        let window = UIWindow(frame: .zero)
        window.rootViewController = titled
        engine.trail.noteTopViewController(in: window)
        engine.trail.noteTopViewController(in: window)
        XCTAssertEqual(DiagnosticsSeam.screen(), "Checkout › Payment")
        XCTAssertFalse(DiagnosticsSeam.screen()?.contains("Ana") == true)
    }

    // MARK: A handled error, end to end

    func testAHandledErrorGoesToTheAPIWithTheEnginesIdentity() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(HostedAPI.config(diagnostics: ["handled_errors"]))
        let engine = await start(key)
        let d = startLibrary(for: engine)
        engine.trail.track("Checkout › Payment", title: nil)
        recordACheckoutError(d)

        await Hosted.wait("the post") { !HostedAPI.diagnosticsRequests(key).isEmpty }
        let post = try XCTUnwrap(HostedAPI.diagnosticsRequests(key).first)
        let config = try XCTUnwrap(HostedAPI.seen(by: key).first { $0.path == "/api/app/config" })
        for header in ["X-Keroseen-Key", "X-Keroseen-Bundle-Id", "X-Keroseen-SDK"] {
            XCTAssertEqual(post.headers[header], config.headers[header], "the engine's own \(header)")
        }
        XCTAssertEqual(post.method, "POST")
        XCTAssertEqual(post.headers["Content-Type"], "application/json")
        let item = try XCTUnwrap(post.items.first)
        XCTAssertEqual(post.items.count, 1)
        XCTAssertEqual(item["kind"] as? String, "handled")
        XCTAssertEqual(item["screen"] as? String, "Checkout › Payment")
        let error = try XCTUnwrap(item["error"] as? [String: Any])
        XCTAssertEqual(error["domain"] as? String, NSCocoaErrorDomain)
        XCTAssertEqual(error["code"] as? Int, CocoaError.fileWriteNoPermission.rawValue)
        XCTAssertEqual(error["description"] as? String, "No access for [redacted:email]")
        XCTAssertEqual(error["context"] as? String, "Checkout")
        let context = try XCTUnwrap(item["app_context"] as? [String: Any])
        XCTAssertEqual(context["app_version"] as? String, "1.0")
        XCTAssertEqual(context["channel"] as? String, "debug")
        XCTAssertNil(context["locale"])
        XCTAssertNil(context["bundle_id"], "the API takes the bundle ID from the header")

        // The first frame is this test, in a binary of the app's bundle (the test
        // bundle is in its PlugIns); the app's own binaries are listed.
        let images = try XCTUnwrap(item["images"] as? [String: String])
        let appImages = try XCTUnwrap(item["app_images"] as? [String])
        XCTAssertTrue(appImages.contains { $0.hasPrefix("KeroseenExample") }, "\(appImages)")
        let frames = try XCTUnwrap((item["threads"] as? [[String: Any]])?.first?["frames"] as? [[String: Any]])
        let first = try XCTUnwrap(frames.first)
        XCTAssertTrue(appImages.contains(images[first["image"] as? String ?? ""] ?? "?"), "the caller's binary is the app's")
        var info = Dl_info()
        XCTAssertNotEqual(dladdr(UnsafeRawPointer(bitPattern: UInt(first["address"] as? UInt64 ?? 1) - 1), &info), 0)
        XCTAssertTrue(info.dli_sname.map { String(cString: $0) }?.contains("recordACheckoutError") == true)
        await Hosted.wait("deleted once taken") { self.queued(d) == 0 }
    }

    func testAnErrorRecordedBeforeTheEngineIsReadyWaitsForItsSwitches() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(HostedAPI.config(diagnostics: ["handled_errors"]))
        let engine = Engine(projectKey: key, options: Hosted.options)
        self.engine = engine
        let d = startLibrary(for: engine) // KeroseenDiagnostics.start(requireConsent:) first: the order is forgiving
        recordACheckoutError(d)
        d.queue.sync {} // recorded on the main thread: decided at once on the library's queue
        XCTAssertEqual(queued(d), 0, "nothing on disk before the switches are known")
        engine.start(root: root, session: { HostedAPI.configuration() })
        await Hosted.wait("the post") { HostedAPI.diagnosticsRequests(key).count == 1 }
    }

    /// The marks for MetricKit's reports have no protection class, so a
    /// launch before the device's first unlock reads them (a device check:
    /// RELEASING.md). If they can't be read all the same (a Simulator has no
    /// data protection: taking away the permission to read stands in),
    /// nothing is collected and "collecting since" isn't reset, and they're
    /// read again when the app comes to the foreground, not an hour later at
    /// core's next settings.
    func testMarksThatCantBeReadAtLaunchAreReadWhenTheAppComesToTheForeground() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(HostedAPI.config(diagnostics: ["crashes", "handled_errors"]))
        let engine = await start(key)
        let longAgo = Date().timeIntervalSince1970 - 86400
        let marks = folder.appendingPathComponent(".marks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [Diagnostics.sinceKey + "crash": longAgo]).write(to: marks)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: marks.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marks.path) }
        let d = startLibrary(for: engine)
        await Hosted.wait("core's view") { d.queue.sync { d.view != nil } }
        XCTAssertEqual(d.queue.sync { d.on }, 0)
        XCTAssertNil(d.queue.sync { d.source })
        recordACheckoutError(d)
        d.queue.sync {}
        XCTAssertEqual(queued(d), 0)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marks.path)
        let asked = HostedAPI.configRequests(key)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await Hosted.wait("read again") { d.queue.sync { d.on } != 0 }
        XCTAssertEqual(HostedAPI.configRequests(key), asked, "core's settings are fresh: not asked again")
        XCTAssertTrue(d.queue.sync { d.source } is MetricKitSource)
        XCTAssertEqual(crashesSince(d), longAgo, "collecting since then, still")
        recordACheckoutError(d)
        await Hosted.wait("the post") { HostedAPI.diagnosticsRequests(key).count == 1 }
        await Hosted.wait("deleted once taken") { self.queued(d) == 0 }
        d.setAllowed(false) // MetricKit's subscriber removed
        await Hosted.wait("unsubscribed") { d.queue.sync { d.source == nil } }
    }

    /// And when the network returns (core calls the hook there too).
    func testMarksThatCantBeReadAtLaunchAreReadWhenTheNetworkReturns() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(HostedAPI.config(diagnostics: ["handled_errors"]))
        let engine = await start(key)
        let marks = folder.appendingPathComponent(".marks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [String: Any]()).write(to: marks)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: marks.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marks.path) }
        let d = startLibrary(for: engine)
        await Hosted.wait("core's view") { d.queue.sync { d.view != nil } }
        XCTAssertEqual(d.queue.sync { d.on }, 0)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marks.path)
        let asked = HostedAPI.configRequests(key)
        engine.networkChanged(Hosted.offline)
        engine.networkChanged(Hosted.wifi)
        await Hosted.wait("read again") { d.queue.sync { d.on } == Diagnostics.Switch.handledErrors }
        XCTAssertEqual(HostedAPI.configRequests(key), asked, "core's settings are fresh: not asked again")
        recordACheckoutError(d)
        await Hosted.wait("the post") { HostedAPI.diagnosticsRequests(key).count == 1 }
        await Hosted.wait("deleted once taken") { self.queued(d) == 0 }
    }

    // MARK: Off, paused, refused

    func testTheLibrarysOwn401SendsCoreQuietAndKeepsTheItem() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(HostedAPI.config(diagnostics: ["handled_errors"]))
        let engine = await start(key)
        let d = startLibrary(for: engine)
        HostedAPI.answerDiagnostics(.init(status: 401, json: ["error": "This app's bundle ID is not one of the project's", "code": "bundle_not_allowed"]))
        recordACheckoutError(d)
        await Hosted.wait("core quiet") { engine.configState == .quiet }
        XCTAssertTrue(engine.refused, "refused, not paused: the next launch asks again")
        XCTAssertFalse(engine.settings.active)
        await Hosted.wait("the library told") { d.queue.sync { d.view?.refused == true } }
        XCTAssertEqual(queued(d), 1, "kept, for when the API takes the key")
        XCTAssertEqual(HostedAPI.diagnosticsRequests(key).count, 1)
    }

    func testTurningHandledErrorsOffDeletesWhatWasQueued() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(HostedAPI.config(diagnostics: ["handled_errors"]))
        let engine = await start(key)
        let d = startLibrary(for: engine)
        HostedAPI.answerDiagnostics(.init(status: 503, json: ["error": "later"]))
        recordACheckoutError(d)
        await Hosted.wait("the post") { HostedAPI.diagnosticsRequests(key).count == 1 }
        XCTAssertEqual(queued(d), 1, "kept after a 503")

        // An admin turns handled errors off; the app comes back and reads it.
        HostedAPI.setConfig(HostedAPI.config(diagnostics: ["crashes"]))
        Hosted.makeSettingsStale(engine)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await Hosted.wait("deleted") { self.queued(d) == 0 }
        XCTAssertEqual(d.on, Diagnostics.Switch.crashes)
        // Crash reports on: MetricKit's own subscriber, in a real app (a Simulator delivers nothing to it).
        XCTAssertTrue(d.queue.sync { d.source } is MetricKitSource)
        XCTAssertNotNil(crashesSince(d), "collecting from now")
        var paused = HostedAPI.config(diagnostics: ["crashes"])
        paused["enabled"] = false
        HostedAPI.setConfig(paused)
        Hosted.makeSettingsStale(engine)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await Hosted.wait("unsubscribed") { d.queue.sync { d.source == nil } }
        XCTAssertNil(crashesSince(d))
    }

    func testAPausedProjectDeletesAndAReportsRefusalKeeps() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(HostedAPI.config(diagnostics: ["handled_errors"]))
        let engine = await start(key)
        let d = startLibrary(for: engine)
        HostedAPI.answerDiagnostics(.init(status: 503, json: [:]), .init(status: 503, json: [:]))
        recordACheckoutError(d)
        await Hosted.wait("kept") { self.queued(d) == 1 }

        // A report's 401: core quiet and refused, the library keeps its item.
        HostedAPI.answerReports(.init(status: 401, json: ["code": "app_key_invalid"]))
        _ = engine.silentReport(comment: "Checkout froze", severity: nil, screenName: nil, attachments: [])
        await Hosted.wait("refused") { d.queue.sync { d.view?.refused == true } }
        XCTAssertEqual(queued(d), 1)

        // The project is paused instead (a later answer): the library's item goes.
        var paused = HostedAPI.config(diagnostics: ["handled_errors"])
        paused["enabled"] = false
        HostedAPI.setConfig(paused)
        engine.lastConfigFetch = nil
        engine.lastConfigAttempt = nil
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await Hosted.wait("deleted") { self.queued(d) == 0 }
        XCTAssertFalse(engine.refused)
    }

    // MARK: Core without the library

    func testCoreWithoutTheLibraryStartedSendsAndKeepsExactlyWhatItDid() async throws {
        let key = Hosted.key()
        // Every switch on: without the library nothing reads them.
        HostedAPI.setConfig(HostedAPI.config(diagnostics: ["crashes", "hangs", "handled_errors", "exception_messages"]))
        let engine = await start(key)
        XCTAssertNil(DiagnosticsSeam.hook, "no library: nothing follows the settings")
        _ = try XCTUnwrap(engine.silentReport(comment: "Checkout froze", severity: nil, screenName: "Checkout", attachments: []))
        await Hosted.wait("the report") { HostedAPI.reportRequests(key).count == 1 }
        // Nothing could send more: no library is started (the hook is nil).
        XCTAssertEqual(HostedAPI.seen(by: key).map(\.path), ["/api/app/config", "/api/app/reports"], "only what core sent before")
        let report = try XCTUnwrap(HostedAPI.reportRequests(key).first)
        XCTAssertEqual(report.headers["X-Keroseen-SDK"], "ios/\(Keroseen.sdkVersion)")
        XCTAssertTrue(Set(report.data.keys).isSubset(of: ["comment", "severity", "screen_name", "screen_title", "author_name", "author_email", "guest_token",
                                                          "app_context", "screen_trail", "network_log", "app_logs", "recording_seconds", "voice_seconds"]),
                      "Release 1's keys only")
        let context = try XCTUnwrap(report.data["app_context"] as? [String: Any])
        XCTAssertEqual(Set(context.keys), ["bundle_id", "app_name", "app_version", "app_build", "channel", "device_model", "os_name", "os_version",
                                           "locale", "screen_width", "screen_height", "screen_scale", "orientation", "network_type", "battery_level",
                                           "low_power_mode", "memory_free_mb", "disk_free_mb", "sdk_version"])
        let folders = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        XCTAssertFalse(folders.contains("diagnostics"), "nothing of the library's on disk: \(folders)")
        XCTAssertEqual(Set(folders).subtracting(["config.json", "logs.jsonl", "queue", "drafts", "guest_token"]), [], "core's files only")
        await Hosted.wait("the settings cached") { Hosted.cache(self.root, key: key).load()?.config?.diagnostics == 15 }
    }
}
