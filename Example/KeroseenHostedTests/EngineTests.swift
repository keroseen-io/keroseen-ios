import UIKit
import XCTest
@testable import Keroseen

/// The engine in the host app, started on a folder of its own against
/// `HostedAPI`: the settings it fetches, caches and refreshes, quiet mode,
/// the screenshot trigger, the first-run tip and silent reports.
@MainActor
final class EngineTests: XCTestCase {
    private var root: URL!
    private var engine: Engine?
    private var savedDefaults: [String: Any?] = [:]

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
        for (key, value) in savedDefaults {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private func start(_ key: String, options: Keroseen.Options = Hosted.options, waitForConfig: Bool = true,
                       file: StaticString = #filePath, line: UInt = #line) async -> Engine {
        let e = await Hosted.startEngine(key: key, root: root, options: options, waitForConfig: waitForConfig, file: file, line: line)
        engine = e
        return e
    }

    // MARK: Settings

    func testStartUsesItsFolderFetchesTheSettingsAndCachesThem() async throws {
        let key = Hosted.key()
        let drafts = root.appendingPathComponent("drafts", isDirectory: true)
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
        let leftover = drafts.appendingPathComponent("recording-left.mp4")
        try Data([1, 2, 3]).write(to: leftover)

        let engine = await start(key)
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path), "media from a report the app was closed during is deleted at start")
        let request = try XCTUnwrap(HostedAPI.seen(by: key).first { $0.path == "/api/app/config" })
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.headers["X-Keroseen-Bundle-Id"], "io.keroseen.example")
        XCTAssertEqual(request.headers["X-Keroseen-SDK"], "ios/\(Keroseen.sdkVersion)")
        XCTAssertEqual(engine.settings.projectName, "Meridian Health")
        XCTAssertEqual(engine.channel, .debug, "a debug build in the Simulator")
        XCTAssertTrue(engine.settings.screenshotTrigger)
        XCTAssertTrue(engine.settings.voiceNotes, "the example app declares the microphone")
        XCTAssertEqual(Hosted.overlayViews(FloatingButtonView.self, engine).count, 1, "the project's floating button is on the scene")

        let cache = Hosted.cache(root, key: key)
        await Hosted.wait("the settings to be cached") { cache.load() != nil }
        XCTAssertEqual(cache.load()?.quiet, false)
        XCTAssertEqual(cache.load()?.config?.projectName, "Meridian Health")

        // The next launch uses the fresh copy and doesn't ask.
        Hosted.tearDown(engine)
        self.engine = nil
        let next = await start(key, waitForConfig: false)
        await Hosted.settle(0.5)
        XCTAssertEqual(HostedAPI.configRequests(key), 1, "a fresh copy isn't fetched again")
        XCTAssertEqual(next.settings.projectName, "Meridian Health")
    }

    func testComingBackToTheAppRefreshesStaleSettingsAtMostOnceAMinute() async throws {
        let key = Hosted.key()
        let engine = await start(key)
        XCTAssertEqual(HostedAPI.configRequests(key), 1)
        let foreground = { NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil) }

        foreground()
        await Hosted.settle(0.3)
        XCTAssertEqual(HostedAPI.configRequests(key), 1, "settings under an hour old aren't asked for again")

        HostedAPI.setConfig(HostedAPI.config(name: "Meridian Health (renamed)", floatingButton: false))
        Hosted.makeSettingsStale(engine)
        foreground()
        await Hosted.wait("the new settings") { engine.settings.projectName == "Meridian Health (renamed)" }
        XCTAssertEqual(HostedAPI.configRequests(key), 2)
        XCTAssertTrue(Hosted.overlayViews(FloatingButtonView.self, engine).isEmpty, "the new settings are applied: the button goes")

        // An hour old again, but asked for a moment ago: not again yet.
        engine.lastConfigFetch = Date().addingTimeInterval(-ConfigRules.maxAge - 1)
        foreground()
        await Hosted.settle(0.3)
        XCTAssertEqual(HostedAPI.configRequests(key), 2, "at most once a minute")
    }

    func testTheNetworkComingBackRefreshesStaleSettings() async throws {
        let key = Hosted.key()
        let engine = await start(key)
        await Hosted.settle(0.3) // the network monitor's first answer
        engine.networkChanged(Hosted.wifi)
        await Hosted.settle(0.3)
        Hosted.makeSettingsStale(engine)
        let before = HostedAPI.configRequests(key)

        engine.networkChanged(Hosted.wifi)
        await Hosted.settle(0.3)
        XCTAssertEqual(HostedAPI.configRequests(key), before, "a change while connected isn't the network coming back")

        engine.networkChanged(Hosted.offline)
        await Hosted.settle(0.3)
        XCTAssertFalse(engine.network.connected)
        XCTAssertEqual(HostedAPI.configRequests(key), before)

        engine.networkChanged(Hosted.wifi)
        await Hosted.wait("a refresh when the network returns") { HostedAPI.configRequests(key) == before + 1 }
        XCTAssertTrue(engine.network.connected)
    }

    func testA401GoesQuietRemembersItAndKeepsTheReport() async throws {
        let key = Hosted.key()
        let engine = await start(key)
        let cache = Hosted.cache(root, key: key)
        // The first answer's save (a detached task) on disk before the 401's,
        // which reads it for the project's settings: detached tasks run in no
        // set order (DiagnosticsEngineTests, PR #4's run on aee807c).
        await Hosted.wait("the first answer saved") { cache.load()?.quiet == false }
        var events: [KeroseenReportEvent] = []
        Keroseen.onReportEvent = { events.append($0) }
        HostedAPI.answerReports(.init(status: 401, json: ["error": "Unknown project key", "code": "app_key_invalid"]))
        // Settings an hour old: the hour of quiet counts from the 401, not from them.
        Hosted.makeSettingsStale(engine)

        let id = try XCTUnwrap(engine.silentReport(comment: "Checkout froze", severity: nil, screenName: nil, attachments: []))
        await Hosted.wait("the 401") { events.contains(.paused(reportID: id)) }
        XCTAssertEqual(engine.configState, .quiet)
        XCTAssertFalse(engine.settings.active)
        XCTAssertTrue(Hosted.overlayViews(FloatingButtonView.self, engine).isEmpty, "the floating button goes")
        XCTAssertNil(engine.silentReport(comment: "Another", severity: nil, screenName: nil, attachments: []), "nothing more is sent")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("queue/\(id.uuidString)/data.json").path),
                      "the report stays on disk for the next launch")

        await Hosted.wait("quiet to be cached") { cache.load()?.quiet == true }
        XCTAssertEqual(cache.load()?.config?.projectName, "Meridian Health", "the project's settings are kept for when it's back on")
        XCTAssertEqual(cache.load()?.refused, true, "as a refusal")

        // In this run, quiet for the hour from the 401: coming back to the app doesn't ask.
        let asked = HostedAPI.configRequests(key)
        let since = try XCTUnwrap(engine.lastConfigFetch)
        XCTAssertLessThan(Date().timeIntervalSince(since), 10, "the hour starts at the 401")
        engine.lastConfigAttempt = Date().addingTimeInterval(-61)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await Hosted.settle(0.3)
        XCTAssertEqual(HostedAPI.configRequests(key), asked, "not asked again within the hour")

        // The developer fixes the project's bundle IDs and reopens the app:
        // that launch asks at once, and the kept report is sent.
        Hosted.tearDown(engine)
        self.engine = nil
        let starting = ConfigRules.initial(cache: cache.load(), now: Date())
        XCTAssertEqual(starting.state, .quiet, "it starts quiet, until the API answers")
        XCTAssertTrue(starting.shouldFetch)
        let next = await start(key, waitForConfig: false)
        await Hosted.wait("asked again at the next launch") { HostedAPI.configRequests(key) == asked + 1 }
        await Hosted.wait("back on") { next.settings.active }
        await Hosted.wait("the kept report") { HostedAPI.reportRequests(key).count == 2 }
        XCTAssertEqual(HostedAPI.reportRequests(key).last?.headers["Idempotency-Key"], id.uuidString.lowercased(), "the same report, sent once it's accepted")
        await Hosted.wait("the refusal to be forgotten") { cache.load()?.refused == nil && cache.load()?.quiet == false }
    }

    /// Launched before the device's first unlock, a queued report's files
    /// can't be opened (no permission to read its record stands in: a
    /// Simulator has no data protection). It's kept, nothing is said of it, and
    /// it's sent, once, when the app next comes to the foreground.
    func testAReportThatCantBeReadAtLaunchIsSentWhenTheAppComesToTheForeground() async throws {
        let key = Hosted.key()
        let engine = await start(key)
        let cache = Hosted.cache(root, key: key)
        await Hosted.wait("the first answer saved") { cache.load()?.quiet == false }
        var events: [KeroseenReportEvent] = []
        Keroseen.onReportEvent = { events.append($0) }
        // Refused, so this launch keeps the report for the next one.
        HostedAPI.answerReports(.init(status: 401, json: ["error": "Unknown project key", "code": "app_key_invalid"]))
        let id = try XCTUnwrap(engine.silentReport(comment: "Checkout froze", severity: nil, screenName: nil, attachments: []))
        await Hosted.wait("the 401") { events.contains(.paused(reportID: id)) }
        await Hosted.wait("quiet to be cached") { cache.load()?.refused == true }
        Hosted.tearDown(engine)
        self.engine = nil

        let meta = root.appendingPathComponent("queue/\(id.uuidString)/meta.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: meta)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta) }
        events = []
        Keroseen.onReportEvent = { events.append($0) }
        let next = await start(key, waitForConfig: false)
        await Hosted.wait("back on") { next.settings.active }
        let queue = try XCTUnwrap(next.queue)
        let locked = await queue.locked
        XCTAssertTrue(locked)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil) // still locked
        await Hosted.settle(0.3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: meta), "kept on disk")
        XCTAssertEqual(events, [], "and nothing said of it")
        XCTAssertEqual(HostedAPI.reportRequests(key).count, 1)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await Hosted.wait("the report") { events.contains { if case .sent(id, _) = $0 { return true } else { return false } } }
        await Hosted.settle(0.3)
        XCTAssertEqual(HostedAPI.reportRequests(key).count, 2, "sent once")
        XCTAssertEqual(HostedAPI.reportRequests(key).last?.headers["Idempotency-Key"], id.uuidString.lowercased())
        XCTAssertFalse(FileManager.default.fileExists(atPath: meta))
    }

    func testARefusedKeyIsAskedAboutAtEachLaunchAndHeldForTheHourWithinOne() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(["error": "Unknown project key", "code": "app_key_invalid"], status: 401)
        let engine = await start(key)
        await Hosted.wait("quiet") { engine.configState == .quiet }
        XCTAssertEqual(HostedAPI.configRequests(key), 1)
        XCTAssertFalse(engine.settings.active)

        // Within the run: the app and the network coming back don't ask for the hour.
        engine.lastConfigAttempt = Date().addingTimeInterval(-61)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        engine.networkChanged(Hosted.offline)
        engine.networkChanged(Hosted.wifi)
        await Hosted.settle(0.3)
        XCTAssertEqual(HostedAPI.configRequests(key), 1, "the hour holds within a run")

        // Still refused at the next launch: asked, and quiet again.
        Hosted.tearDown(engine)
        self.engine = nil
        let second = await start(key)
        XCTAssertEqual(HostedAPI.configRequests(key), 2, "asked again at the next launch")
        await Hosted.settle(0.3)
        XCTAssertEqual(second.configState, .quiet)

        // A launch whose question fails (offline) asks when the network returns.
        Hosted.tearDown(second)
        self.engine = nil
        HostedAPI.setConfig(HostedAPI.config(), status: 503)
        let third = await start(key)
        XCTAssertEqual(HostedAPI.configRequests(key), 3)
        await Hosted.settle(0.3)
        XCTAssertEqual(third.configState, .quiet, "a failed ask keeps it quiet")
        HostedAPI.setConfig(HostedAPI.config())
        third.lastConfigAttempt = Date().addingTimeInterval(-61)
        third.networkChanged(Hosted.offline)
        third.networkChanged(Hosted.wifi)
        await Hosted.wait("asked when the network returned") { HostedAPI.configRequests(key) == 4 }
        await Hosted.wait("on") { third.settings.active }
    }

    func testAPausedOrSwitchedOffProjectStaysQuietForTheHourAcrossLaunches() async throws {
        var paused = HostedAPI.config()
        paused["config"] = ["paused": true]
        for (what, config) in [("paused", paused), ("enabled: false", HostedAPI.config(enabled: false))] {
            let key = Hosted.key() + what.filter(\.isLetter)
            HostedAPI.setConfig(config)
            let engine = await start(key)
            await Hosted.wait("quiet") { engine.configState == .quiet }
            let cache = Hosted.cache(root, key: key)
            await Hosted.wait("quiet to be cached") { cache.load()?.quiet == true }
            XCTAssertNil(cache.load()?.refused, "\(what), not refused")

            Hosted.tearDown(engine)
            self.engine = nil
            let next = await start(key, waitForConfig: false)
            await Hosted.settle(0.5)
            XCTAssertEqual(next.configState, .quiet, what)
            XCTAssertEqual(HostedAPI.configRequests(key), 1, "not asked again within the hour: \(what)")
            Hosted.tearDown(next)
            self.engine = nil
        }
    }

    func testAQuietProjectNeitherOpensTheReporterNorSends() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(HostedAPI.config(enabled: false))
        var opened: [KeroseenTrigger] = []
        Keroseen.onOpen = { opened.append($0) }
        let engine = Engine(projectKey: key, options: Hosted.options)
        self.engine = engine
        engine.start(root: root, session: { HostedAPI.configuration() })
        await Hosted.wait("quiet") { engine.ready && engine.configState == .quiet }

        engine.beginReport(.showReporter)
        await Hosted.settle(0.5)
        XCTAssertNil(Hosted.reporterWindow)
        XCTAssertEqual(opened, [])
        XCTAssertNil(engine.silentReport(comment: "Hello", severity: nil, screenName: nil, attachments: []))
        XCTAssertTrue(Hosted.overlayViews(FloatingButtonView.self, engine).isEmpty)
        XCTAssertTrue(HostedAPI.reportRequests(key).isEmpty)
    }

    // MARK: Triggers

    func testAReporterAskedForBeforeStartFinishesOpensOnceReady() async throws {
        let key = Hosted.key()
        var opened: [KeroseenTrigger] = []
        Keroseen.onOpen = { opened.append($0) }
        let engine = Engine(projectKey: key, options: Hosted.options)
        self.engine = engine
        engine.start(root: root, session: { HostedAPI.configuration() })
        engine.beginReport(.showReporter)
        XCTAssertFalse(engine.ready, "start() returned at once; the setup is still running")

        await Hosted.wait("the sheet") { Hosted.sheet != nil }
        let sheet = Hosted.sheet
        XCTAssertEqual(opened, [.showReporter])
        engine.beginReport(.shake)
        await Hosted.settle(0.3)
        XCTAssertEqual(opened, [.showReporter], "one report at a time")
        sheet?.rootView.actions.cancel()
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }
    }

    func testTakingAScreenshotOffersAReportWhileTheProjectAllowsIt() async throws {
        let key = Hosted.key()
        let engine = await start(key)
        var opened: [KeroseenTrigger] = []
        Keroseen.onOpen = { opened.append($0) }
        let screenshot = { NotificationCenter.default.post(name: UIApplication.userDidTakeScreenshotNotification, object: nil) }

        screenshot()
        await Hosted.wait("the offer") { Hosted.banner(engine) != nil }
        XCTAssertEqual(Hosted.banner(engine), "Report a problem with this screen?. Tap to send it to the team.")
        let banner = try XCTUnwrap(Hosted.overlayViews(BannerView.self, engine).first)
        XCTAssertTrue(banner.accessibilityTraits.contains(.button), "the offer is a button")
        banner.sendActions(for: .touchUpInside)
        await Hosted.wait("the sheet") { Hosted.sheet != nil }
        XCTAssertEqual(opened, [.screenshot])
        XCTAssertNil(Hosted.banner(engine), "tapping the offer takes it away")

        screenshot()
        await Hosted.settle(0.3)
        XCTAssertNil(Hosted.banner(engine), "no offer while a report is open")
        Hosted.sheet?.rootView.actions.cancel()
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }

        // The project turns the trigger off.
        HostedAPI.setConfig(HostedAPI.config(screenshotTrigger: false))
        Hosted.makeSettingsStale(engine)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await Hosted.wait("the trigger to go off") { !engine.settings.screenshotTrigger }
        screenshot()
        await Hosted.settle(0.5)
        XCTAssertNil(Hosted.banner(engine), "no offer once the project turns it off")
        XCTAssertEqual(opened, [.screenshot])
    }

    func testTheFirstRunTipShowsOnceAndIsRemembered() async throws {
        let key = Hosted.key()
        UserDefaults.standard.removeObject(forKey: "io.keroseen.tipShown")
        var options = Hosted.options
        options.triggers.firstRunTip = true
        let engine = await start(key, options: options)
        let tip = { Hosted.overlayViews(PaddedLabel.self, engine).first }

        await Hosted.wait("the tip", timeout: 5) { tip() != nil }
        XCTAssertEqual(tip()?.text, "Tap the button to report a problem", "the Simulator can't shake, so the tip names the button")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "io.keroseen.tipShown"), "it's remembered")
        await Hosted.wait("the tip to go", timeout: 6) { tip() == nil }

        engine.apply(engine.configState)
        Hosted.tearDown(engine)
        self.engine = nil
        let next = await start(key, options: options, waitForConfig: false)
        await Hosted.settle(2)
        XCTAssertTrue(Hosted.overlayViews(PaddedLabel.self, next).isEmpty, "shown once, not at every launch")
    }

    // MARK: Reports

    func testASilentReportSendsOnlyTheAttachmentsKeroseenTakes() async throws {
        let key = Hosted.key()
        let engine = await start(key)
        let megabytes10 = 10 * 1024 * 1024
        let attachments: [Keroseen.Attachment] = [
            .init(data: Data([0x89, 0x50, 0x4E, 0x47]) + Data(count: 100), filename: "a.png", mimeType: "image/png"),
            .init(data: Data("notes".utf8), filename: "notes.txt", mimeType: "text/plain"),
            .init(data: Data(count: megabytes10 + 1), filename: "huge.pdf", mimeType: "application/pdf"),
            .init(data: Data(count: megabytes10), filename: "max.pdf", mimeType: "application/pdf"),
            .init(data: Data("b".utf8), filename: "b.jpg", mimeType: "IMAGE/JPEG"),
            .init(data: Data("c".utf8), filename: "c.zip", mimeType: "application/zip"),
            .init(data: Data("d".utf8), filename: "d.zip", mimeType: "application/zip"),
            .init(data: Data("e".utf8), filename: "e.zip", mimeType: "application/zip"),
        ]
        var submitted: [UUID] = []
        Keroseen.onSubmit = { submitted.append($0) }

        let id = try XCTUnwrap(engine.silentReport(comment: "Checkout froze", severity: .major, screenName: "Checkout", attachments: attachments))
        await Hosted.wait("the report") { !HostedAPI.reportRequests(key).isEmpty }
        let report = try XCTUnwrap(HostedAPI.reportRequests(key).first)
        XCTAssertEqual(report.headers["Idempotency-Key"], id.uuidString.lowercased())
        XCTAssertEqual(submitted, [id])
        let parts = report.parts
        XCTAssertEqual(parts.prefix(2).map(\.name), ["data", "screenshot"])
        XCTAssertEqual(parts.filter { $0.name == "attachments" }.map(\.filename), ["a.png", "max.pdf", "b.jpg", "c.zip", "d.zip"],
                       "not a text file or one over 10 MB; a type in capitals is fine; five at most")
        XCTAssertEqual(parts.first { $0.filename == "max.pdf" }?.body.count, megabytes10)
        let data = report.data
        XCTAssertEqual(data["comment"] as? String, "Checkout froze")
        XCTAssertEqual(data["severity"] as? String, "major")
        XCTAssertEqual(data["screen_name"] as? String, "Checkout")
        XCTAssertNil(data["screen_title"], "a name given by the app has no title")
        XCTAssertTrue((data["app_context"] as? [String: Any])?["disk_free_mb"] is NSNull, "free storage only goes in a report the reporter checked")

        XCTAssertNil(engine.silentReport(comment: "  \n ", severity: nil, screenName: nil, attachments: []))
        XCTAssertNil(engine.silentReport(comment: "<b></b>", severity: nil, screenName: nil, attachments: []), "a comment of only tags is empty")
        await Hosted.settle(0.3)
        XCTAssertEqual(HostedAPI.reportRequests(key).count, 1)
    }

    func testTheReporterIdIsMadeAtTheFirstReportAndGoesWithTheAppsFiles() async throws {
        let key = Hosted.key()
        var engine = await start(key)
        let file = root.appendingPathComponent("guest_token")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "starting makes none, and the settings were fetched without one")

        // A silent report makes it; the sheet's report carries the same one.
        XCTAssertNotNil(engine.silentReport(comment: "Checkout froze", severity: nil, screenName: nil, attachments: []))
        await Hosted.wait("the report") { HostedAPI.reportRequests(key).count == 1 }
        let first = try XCTUnwrap(HostedAPI.reportRequests(key)[0].data["guest_token"] as? String)
        XCTAssertNotNil(UUID(uuidString: first))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), first)
        let draft = makeDraft(engine)
        draft.note = "It froze again"
        let sent = await engine.submit(draft)
        XCTAssertNotNil(sent)
        await Hosted.wait("the second report") { HostedAPI.reportRequests(key).count == 2 }
        XCTAssertEqual(HostedAPI.reportRequests(key)[1].data["guest_token"] as? String, first)

        // One that can't be read (a launch before the first unlock) isn't replaced: the report goes without it.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        XCTAssertNotNil(engine.silentReport(comment: "Locked", severity: nil, screenName: nil, attachments: []))
        await Hosted.wait("the third report") { HostedAPI.reportRequests(key).count == 3 }
        XCTAssertNil(HostedAPI.reportRequests(key)[2].data["guest_token"])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), first)

        // Deleting the app deletes its container; installed again, it's another id.
        Hosted.tearDown(engine)
        self.engine = nil
        try FileManager.default.removeItem(at: root)
        engine = await start(key)
        XCTAssertNotNil(engine.silentReport(comment: "Installed again", severity: nil, screenName: nil, attachments: []))
        await Hosted.wait("the fourth report") { HostedAPI.reportRequests(key).count == 4 }
        let next = try XCTUnwrap(HostedAPI.reportRequests(key)[3].data["guest_token"] as? String)
        XCTAssertNotEqual(next, first)
    }

    func testAReportIsKeptWithinTheUploadLimitRecordingFirst() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(HostedAPI.config(maxUploadBytes: 1 << 20))
        let engine = await start(key)
        XCTAssertEqual(engine.settings.maxUploadBytes, 1 << 20)
        let drafts = root.appendingPathComponent("drafts", isDirectory: true)
        func file(_ name: String, _ bytes: Int) throws -> URL {
            let url = drafts.appendingPathComponent(name)
            try (Data([0, 0, 0, 0x18]) + Data("ftypM4A ".utf8) + Data(count: bytes)).write(to: url)
            return url
        }

        // Screenshot, voice note and recording are over 1 MB together: the recording goes.
        let draft = makeDraft(engine)
        draft.note = "It froze"
        draft.voice = MediaClip(url: try file("voice-1.m4a", 400_000), seconds: 12.04)
        draft.recording = MediaClip(url: try file("recording-1.mp4", 700_000), seconds: 9)
        let id = await engine.submit(draft)
        XCTAssertEqual(id, draft.id)
        await Hosted.wait("the report") { HostedAPI.reportRequests(key).count == 1 }
        var report = try XCTUnwrap(HostedAPI.reportRequests(key).last)
        XCTAssertEqual(report.parts.map(\.name), ["data", "screenshot", "audio"])
        XCTAssertEqual(report.data["voice_seconds"] as? Double, 12)
        XCTAssertNil(report.data["recording_seconds"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.recording!.url.path), "the recording left out is deleted")

        // A voice note over the limit on its own goes too, and says so in the note.
        let voiceOnly = makeDraft(engine)
        voiceOnly.voice = MediaClip(url: try file("voice-2.m4a", 1_100_000), seconds: 290)
        voiceOnly.include.screenshot = false
        let second = await engine.submit(voiceOnly)
        XCTAssertNotNil(second)
        await Hosted.wait("the second report") { HostedAPI.reportRequests(key).count == 2 }
        report = try XCTUnwrap(HostedAPI.reportRequests(key).last)
        XCTAssertEqual(report.parts.map(\.name), ["data"], "no audio, and no screenshot (switched off)")
        XCTAssertEqual(report.data["comment"] as? String, "A voice note was recorded, but it was too large to send.")
        XCTAssertNil(report.data["voice_seconds"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: voiceOnly.voice!.url.path))
    }

    func testTheFirstAnswerWaitTimesOutAndCanBeCancelled() async {
        let engine = Engine(projectKey: Hosted.key(), options: Hosted.options)
        var answers: [KeroseenReportEvent?] = []
        engine.firstOutcome(for: UUID(), timeout: 0.2) { answers.append($0) }
        await Hosted.wait("the timeout") { answers.count == 1 }
        XCTAssertNil(answers[0] ?? nil, "no answer in time is nil")

        var cancelled: [KeroseenReportEvent?] = []
        let id = UUID()
        engine.firstOutcome(for: id, timeout: 0.2) { cancelled.append($0) }
        engine.cancelOutcome(for: id)
        await Hosted.settle(0.4)
        XCTAssertTrue(cancelled.isEmpty, "a cancelled wait never answers")
        XCTAssertEqual(answers.count, 1, "the first wait answered once")
    }

    private func makeDraft(_ engine: Engine) -> ReportDraft {
        let capture = ScreenCapture.Frame(image: ScreenCapture.placeholder(size: CGSize(width: 120, height: 260)), masks: [], failedClosed: false)
        return ReportDraft(trigger: .showReporter, capture: capture, screen: .init(name: "Home", title: nil, at: Date()),
                           settings: engine.settings, accent: engine.accent, context: engine.snapshot(scene: Hosted.scene, diskFreeMb: nil))
    }
}
