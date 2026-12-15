import UIKit
import XCTest
@testable import Keroseen

/// `GET /api/app/config`: caching for an hour, falling back to the cache or
/// `DEFAULT_APP_CONFIG`, going quiet on `401` or `enabled: false`, and never
/// failing on bad data.
final class ConfigTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    var remote: AppRemoteConfig {
        AppRemoteConfig(enabled: true, projectName: "Meridian Health", config: .defaults, keroiqEnabled: false,
                        maxRecordingSeconds: 120, maxUploadBytes: 10_000_000)
    }

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    // MARK: Caching rules

    func testNoCacheUsesDefaultsAndFetches() {
        let (state, fetch) = ConfigRules.initial(cache: nil, now: now)
        XCTAssertEqual(state, .active(.fallback))
        XCTAssertEqual(state.config?.config, AppConfig.defaults)
        XCTAssertTrue(fetch)
    }

    func testACacheIsOnlyForTheProjectAndAPIThatWroteIt() {
        let url = temporaryDirectory().appendingPathComponent("config.json")
        let production = URL(string: "https://api.keroseen.io")!
        let staging = URL(string: "https://staging-api.keroseen.io")!
        // A wrong key: the API said 401, so it went quiet for the hour.
        let wrong = ConfigCacheFile(url: url, projectKey: "kp_wrong", apiBase: production)
        wrong.save(CachedConfig(fetchedAt: now, quiet: true, config: remote))
        XCTAssertEqual(wrong.load()?.quiet, true, "the key that wrote it still reads it")
        XCTAssertNil(ConfigCacheFile(url: url, projectKey: "kp_right", apiBase: production).load(), "the corrected key starts afresh")
        XCTAssertNil(ConfigCacheFile(url: url, projectKey: "kp_wrong", apiBase: staging).load(), "so does another API")
    }

    func testACacheFromBeforeItNamedItsProjectIsIgnored() throws {
        let url = temporaryDirectory().appendingPathComponent("config.json")
        try JSONEncoder().encode(CachedConfig(fetchedAt: now, quiet: true, config: remote)).write(to: url)
        XCTAssertNil(ConfigCacheFile(url: url, projectKey: "kp_a", apiBase: URL(string: "https://api.keroseen.io")!).load())
    }

    func testFreshCacheIsUsedWithoutFetching() {
        let cache = CachedConfig(fetchedAt: now.addingTimeInterval(-59 * 60), quiet: false, config: remote)
        let (state, fetch) = ConfigRules.initial(cache: cache, now: now)
        XCTAssertEqual(state, .active(remote))
        XCTAssertFalse(fetch)
    }

    func testStaleCacheIsUsedWhileFetching() {
        let cache = CachedConfig(fetchedAt: now.addingTimeInterval(-61 * 60), quiet: false, config: remote)
        let (state, fetch) = ConfigRules.initial(cache: cache, now: now)
        XCTAssertEqual(state, .active(remote))
        XCTAssertTrue(fetch)
    }

    func testCacheFromTheFutureIsTreatedAsStale() {
        let cache = CachedConfig(fetchedAt: now.addingTimeInterval(3600), quiet: false, config: remote)
        XCTAssertTrue(ConfigRules.initial(cache: cache, now: now).shouldFetch)
    }

    func testQuietIsRememberedForTheHour() {
        let fresh = CachedConfig(fetchedAt: now.addingTimeInterval(-60), quiet: true, config: nil)
        XCTAssertEqual(ConfigRules.initial(cache: fresh, now: now).state, .quiet)
        XCTAssertFalse(ConfigRules.initial(cache: fresh, now: now).shouldFetch)
        let stale = CachedConfig(fetchedAt: now.addingTimeInterval(-7200), quiet: true, config: nil)
        XCTAssertEqual(ConfigRules.initial(cache: stale, now: now).state, .quiet, "stays quiet until the API says otherwise")
        XCTAssertTrue(ConfigRules.initial(cache: stale, now: now).shouldFetch)
    }

    func testFetchedConfigIsAppliedAndCached() {
        let (state, cache) = ConfigRules.afterFetch(.ok(remote), cache: nil, now: now)
        XCTAssertEqual(state, .active(remote))
        XCTAssertEqual(cache, CachedConfig(fetchedAt: now, quiet: false, config: remote))
    }

    func testEnabledFalseGoesQuiet() {
        var off = remote
        off.enabled = false
        let (state, cache) = ConfigRules.afterFetch(.ok(off), cache: nil, now: now)
        XCTAssertEqual(state, .quiet)
        XCTAssertEqual(cache?.quiet, true)
    }

    func testUnauthorizedGoesQuietAndIsCached() {
        let old = CachedConfig(fetchedAt: now.addingTimeInterval(-7200), quiet: false, config: remote)
        let (state, cache) = ConfigRules.afterFetch(.unauthorized, cache: old, now: now)
        XCTAssertEqual(state, .quiet)
        XCTAssertEqual(cache, CachedConfig(fetchedAt: now, quiet: true, config: remote, refused: true), "remembered as a refusal")
    }

    // MARK: A refused key at the next launch

    func testARefusedKeyIsAskedAboutAgainAtTheNextLaunch() {
        // The install prompts say to fix the key or bundle ID, then force-stop
        // and reopen the app: that launch asks, staying quiet until it's answered.
        let (_, refused) = ConfigRules.afterFetch(.unauthorized, cache: nil, now: now)
        let aMinuteLater = ConfigRules.initial(cache: refused, now: now.addingTimeInterval(60))
        XCTAssertEqual(aMinuteLater.state, .quiet, "quiet until the API answers")
        XCTAssertTrue(aMinuteLater.shouldFetch, "asked again, though the refusal is under an hour old")
    }

    func testAPausedOrSwitchedOffProjectStaysQuietForTheHourAcrossLaunches() throws {
        for json in [#"{"enabled":true,"config":{"paused":true}}"#, #"{"enabled":false}"#] {
            let (_, cache) = ConfigRules.afterFetch(.ok(try decode(json)), cache: nil, now: now)
            XCTAssertNotEqual(cache?.refused, true, json)
            let next = ConfigRules.initial(cache: cache, now: now.addingTimeInterval(60))
            XCTAssertEqual(next.state, .quiet, json)
            XCTAssertFalse(next.shouldFetch, "not asked again within the hour: \(json)")
            XCTAssertTrue(ConfigRules.initial(cache: cache, now: now.addingTimeInterval(ConfigRules.maxAge)).shouldFetch, "after it: \(json)")
        }
    }

    func testAnAnswerEndsTheRefusalAndAFailedAskKeepsIt() {
        let refused = CachedConfig(fetchedAt: now.addingTimeInterval(-60), quiet: true, config: remote, refused: true)
        let (state, cache) = ConfigRules.afterFetch(.ok(remote), cache: refused, now: now)
        XCTAssertEqual(state, .active(remote))
        XCTAssertEqual(cache, CachedConfig(fetchedAt: now, quiet: false, config: remote), "no longer refused")

        let failed = ConfigRules.afterFetch(.failed("offline"), cache: refused, now: now)
        XCTAssertEqual(failed.state, .quiet, "still quiet")
        XCTAssertNil(failed.cache, "the refusal stays cached, so the next launch asks again too")
    }

    func testACacheFromBeforeTheRefusalWasKeptReadsAsNotRefused() throws {
        // What 0.1.0's development builds wrote: no `refused`. A fresh one isn't asked about again.
        let file = ConfigCacheFile(url: temporaryDirectory().appendingPathComponent("config.json"), projectKey: "kp_a", apiBase: URL(string: "https://api.keroseen.io")!)
        file.save(CachedConfig(fetchedAt: now, quiet: true, config: nil))
        let text = try String(contentsOf: file.url, encoding: .utf8)
        XCTAssertFalse(text.contains("refused"), "nil isn't written")
        let old = try XCTUnwrap(file.load())
        XCTAssertNil(old.refused)
        XCTAssertFalse(ConfigRules.initial(cache: old, now: now.addingTimeInterval(60)).shouldFetch)

        file.save(CachedConfig(fetchedAt: now, quiet: true, config: remote, refused: true))
        XCTAssertEqual(file.load()?.refused, true, "a refusal round-trips")
    }

    func testFailureUsesTheCachedCopyOfAnyAge() {
        let old = CachedConfig(fetchedAt: now.addingTimeInterval(-30 * 86400), quiet: false, config: remote)
        let (state, cache) = ConfigRules.afterFetch(.failed("offline"), cache: old, now: now)
        XCTAssertEqual(state, .active(remote))
        XCTAssertNil(cache, "a failure never overwrites the cache")
    }

    func testFailureWithoutCacheUsesDefaults() {
        let (state, cache) = ConfigRules.afterFetch(.failed("500"), cache: nil, now: now)
        XCTAssertEqual(state, .active(.fallback))
        XCTAssertNil(cache)
    }

    func testCacheFileRoundTrip() throws {
        let file = ConfigCacheFile(url: temporaryDirectory().appendingPathComponent("config.json"), projectKey: "kp_a", apiBase: URL(string: "https://api.keroseen.io")!)
        XCTAssertNil(file.load())
        let entry = CachedConfig(fetchedAt: now, quiet: false, config: remote)
        file.save(entry)
        XCTAssertEqual(file.load(), entry)
        try Data("not json".utf8).write(to: file.url)
        XCTAssertNil(file.load(), "a corrupt cache reads as no cache")
    }

    // MARK: Decoding bad data safely

    private func decode(_ json: String) throws -> AppRemoteConfig {
        try WireJSON.decoder().decode(AppRemoteConfig.self, from: Data(json.utf8))
    }

    func testMissingKeysTakeTheirDefaults() throws {
        let config = try decode(#"{"enabled":true,"config":{"floating_button":true}}"#)
        XCTAssertTrue(config.enabled)
        XCTAssertEqual(config.projectName, "")
        XCTAssertTrue(config.config.floatingButton)
        XCTAssertEqual(config.config.shake, AppConfig.defaults.shake)
        XCTAssertEqual(config.config.maskTextInputs, true)
        XCTAssertEqual(config.maxRecordingSeconds, 180)
        XCTAssertEqual(config.maxUploadBytes, AppRemoteConfig.defaultMaxUploadBytes)
    }

    func testWrongTypesTakeTheirDefaults() throws {
        let config = try decode(#"{"enabled":true,"project_name":42,"config":"yes","keroiq_enabled":"no","max_recording_seconds":"long","max_upload_bytes":null}"#)
        XCTAssertEqual(config.config, .defaults)
        XCTAssertEqual(config.projectName, "")
        XCTAssertTrue(config.keroiqEnabled)
        XCTAssertEqual(config.maxRecordingSeconds, 180)
        let flags = try decode(#"{"enabled":true,"config":{"shake":"off","network_bodies":1,"mask_text_inputs":null}}"#)
        XCTAssertEqual(flags.config, .defaults)
    }

    func testNumbersAreClamped() throws {
        XCTAssertEqual(try decode(#"{"enabled":true,"max_recording_seconds":999}"#).maxRecordingSeconds, 180)
        XCTAssertEqual(try decode(#"{"enabled":true,"max_recording_seconds":0}"#).maxRecordingSeconds, 180)
        XCTAssertEqual(try decode(#"{"enabled":true,"max_recording_seconds":45.7}"#).maxRecordingSeconds, 45)
        XCTAssertEqual(try decode(#"{"enabled":true,"max_upload_bytes":-5}"#).maxUploadBytes, AppRemoteConfig.defaultMaxUploadBytes)
        XCTAssertEqual(try decode(#"{"enabled":true,"max_upload_bytes":10}"#).maxUploadBytes, 1024 * 1024)
        XCTAssertEqual(try decode(#"{"enabled":true,"max_upload_bytes":1e15}"#).maxUploadBytes, 1024 * 1024 * 1024)
    }

    func testAConfigWithoutEnabledIsRejected() {
        XCTAssertThrowsError(try decode(#"{"project_name":"x"}"#))
        XCTAssertThrowsError(try decode(#"{"enabled":"true"}"#))
        XCTAssertThrowsError(try decode(#"[]"#))
    }

    func testVeryLongProjectNamesAreCut() throws {
        let name = String(repeating: "a", count: 500)
        XCTAssertEqual(try decode(#"{"enabled":true,"project_name":"\#(name)"}"#).projectName.count, 120)
    }

    // MARK: The request

    private func client() -> APIClient {
        APIClient(base: URL(string: "https://api.test.keroseen")!, projectKey: "kp_test", bundleId: "com.example.app", configuration: MockURLProtocol.configuration())
    }

    func testFetchSendsTheIdentityHeaders() async throws {
        MockURLProtocol.enqueue(.json(200, ["enabled": true, "project_name": "Meridian Health"]))
        let result = await client().fetchConfig()
        guard case let .ok(config) = result else { return XCTFail("expected ok, got \(result)") }
        XCTAssertEqual(config.projectName, "Meridian Health")
        let seen = try XCTUnwrap(MockURLProtocol.seen.first)
        XCTAssertEqual(seen.request.httpMethod, "GET")
        XCTAssertEqual(seen.request.url?.absoluteString, "https://api.test.keroseen/api/app/config")
        XCTAssertEqual(seen.header("X-Keroseen-Key"), "kp_test")
        XCTAssertEqual(seen.header("X-Keroseen-Bundle-Id"), "com.example.app")
        XCTAssertEqual(seen.header("X-Keroseen-SDK"), "ios/\(Keroseen.sdkVersion)")
    }

    func testFetchAnswers() async {
        MockURLProtocol.enqueue(.json(401, ["error": "Unknown key", "code": "app_key_invalid"]))
        if case .unauthorized = await client().fetchConfig() {} else { XCTFail("a refused key is unauthorized") }
        MockURLProtocol.enqueue(.json(401, ["error": "Bundle", "code": "bundle_not_allowed"]))
        if case .unauthorized = await client().fetchConfig() {} else { XCTFail("a refused bundle ID is unauthorized") }
        MockURLProtocol.enqueue(.status(500))
        if case .failed = await client().fetchConfig() {} else { XCTFail("500 is a failure") }
        MockURLProtocol.enqueue(MockURLProtocol.Reply(status: 200, headers: ["Content-Type": "text/html"], body: Data("<html>login</html>".utf8)))
        if case .failed = await client().fetchConfig() {} else { XCTFail("HTML is a failure") }
        MockURLProtocol.enqueue(.json(200, ["project_name": "no enabled"]))
        if case .failed = await client().fetchConfig() {} else { XCTFail("missing enabled is a failure") }
        MockURLProtocol.enqueue(.offline())
        if case .failed = await client().fetchConfig() {} else { XCTFail("offline is a failure") }
        MockURLProtocol.enqueue(.json(200, ["enabled": false]))
        if case let .ok(config) = await client().fetchConfig() { XCTAssertFalse(config.enabled) } else { XCTFail() }
    }

    func testAPIBaseWithAPathIsKept() {
        let c = APIClient(base: URL(string: "http://localhost:8787/")!, projectKey: "k", bundleId: "b")
        XCTAssertEqual(c.url("api/app/config").absoluteString, "http://localhost:8787/api/app/config")
        let staged = APIClient(base: URL(string: "https://example.com/keroseen")!, projectKey: "k", bundleId: "b")
        XCTAssertEqual(staged.url("api/app/reports").absoluteString, "https://example.com/keroseen/api/app/reports")
    }

    // MARK: Local options and remote config

    func testQuietSwitchesEverythingOff() {
        let s = EffectiveSettings.resolve(state: .quiet, options: .init(), channel: .debug, microphoneDeclared: true)
        XCTAssertFalse(s.active)
        XCTAssertFalse(s.shake || s.floatingButton || s.screenshotTrigger || s.voiceNotes || s.screenRecording)
        XCTAssertTrue(s.maskTextInputs, "masking never relaxes")
    }

    /// Each style shows the project's button; only `.off` hides it. Compact
    /// is the default, and nothing is kept clear unless the app says so.
    func testTheFloatingButtonsStyles() {
        var config = remote
        config.config.floatingButton = true
        XCTAssertEqual(Keroseen.Triggers().floatingButton, .compact)
        XCTAssertEqual(Keroseen.Triggers().floatingButtonInsets, .zero)
        for style in [Keroseen.FloatingButton.compact, .edge, .branded, .off] {
            let options = Keroseen.Options(triggers: .init(floatingButton: style))
            let s = EffectiveSettings.resolve(state: .active(config), options: options, channel: .debug, microphoneDeclared: true)
            XCTAssertEqual(s.floatingButton, style != .off, "\(style)")
        }
        let insets = UIEdgeInsets(top: 0, left: 0, bottom: 64, right: 0)
        XCTAssertEqual(Keroseen.Triggers(floatingButton: .edge, floatingButtonInsets: insets).floatingButtonInsets, insets)
    }

    /// Apps written for `floatingButton: Bool` still build, with a
    /// deprecation warning: true is the compact button, false is off.
    @available(*, deprecated, message: "calls the deprecated Bool forms on purpose")
    func testTheOldOnOrOffStillBuildsAndMeansCompactOrOff() {
        let flag = true
        XCTAssertEqual(Keroseen.Triggers(floatingButton: flag).floatingButton, .compact)
        XCTAssertEqual(Keroseen.Triggers(shake: false, floatingButton: false).floatingButton, .off)
        XCTAssertFalse(Keroseen.Triggers(shake: false, floatingButton: true, screenshot: false).shake)
        var triggers = Keroseen.Triggers()
        triggers.floatingButton = false
        XCTAssertEqual(triggers.floatingButton, .off)
        triggers.floatingButton = true
        XCTAssertEqual(triggers.floatingButton, .compact)
    }

    func testRemoteSwitchesAndLocalOptionsCanOnlyTurnThingsOff() {
        var config = remote
        config.config.floatingButton = true
        config.config.shake = false
        var options = Keroseen.Options()
        options.triggers.floatingButton = .edge
        let a = EffectiveSettings.resolve(state: .active(config), options: options, channel: .debug, microphoneDeclared: true)
        XCTAssertTrue(a.floatingButton)
        XCTAssertFalse(a.shake, "the project switched shake off")

        options.triggers.floatingButton = .off
        config.config.shake = true
        options.triggers.shake = false
        let b = EffectiveSettings.resolve(state: .active(config), options: options, channel: .debug, microphoneDeclared: true)
        XCTAssertFalse(b.floatingButton, "the app switched the button off")
        XCTAssertFalse(b.shake, "the app switched shake off")

        let c = EffectiveSettings.resolve(state: .active(.fallback), options: .init(), channel: .debug, microphoneDeclared: true)
        XCTAssertFalse(c.floatingButton, "the button is off unless the project turns it on")
    }

    func testScreenshotTriggerOnlyInDebugAndTestFlight() {
        for (channel, expected) in [(AppChannel.debug, true), (.testflight, true), (.appStore, false), (.unknown, false)] {
            let s = EffectiveSettings.resolve(state: .active(.fallback), options: .init(), channel: channel, microphoneDeclared: false)
            XCTAssertEqual(s.screenshotTrigger, expected, "\(channel)")
        }
    }

    func testVoiceNotesNeedTheMicrophoneKey() {
        XCTAssertFalse(EffectiveSettings.resolve(state: .active(.fallback), options: .init(), channel: .debug, microphoneDeclared: false).voiceNotes)
        XCTAssertTrue(EffectiveSettings.resolve(state: .active(.fallback), options: .init(), channel: .debug, microphoneDeclared: true).voiceNotes)
    }

    func testMaskingIsOnIfEitherSideWantsIt() {
        var config = remote
        config.config.maskTextInputs = false
        XCTAssertFalse(EffectiveSettings.resolve(state: .active(config), options: .init(), channel: .debug, microphoneDeclared: false).maskTextInputs)
        var options = Keroseen.Options()
        options.privacy.alwaysMaskTextInputs = true
        XCTAssertTrue(EffectiveSettings.resolve(state: .active(config), options: options, channel: .debug, microphoneDeclared: false).maskTextInputs)
    }

    func testMediaIsMaskedUnlessTheAppSaysNot() {
        let byDefault = EffectiveSettings.resolve(state: .active(remote), options: .init(), channel: .debug, microphoneDeclared: false)
        XCTAssertTrue(byDefault.maskMedia)
        XCTAssertTrue(byDefault.maskRules.maskMedia, "screenshots, recordings, taps and the preview all use these rules")
        XCTAssertTrue(EffectiveSettings.resolve(state: .quiet, options: .init(), channel: .debug, microphoneDeclared: false).maskRules.maskMedia)
        var options = Keroseen.Options()
        options.privacy.maskMedia = false
        let off = EffectiveSettings.resolve(state: .active(remote), options: options, channel: .debug, microphoneDeclared: false)
        XCTAssertFalse(off.maskMedia)
        XCTAssertFalse(off.maskRules.maskMedia)
        XCTAssertTrue(off.maskRules.maskWebViews, "the other rules stay")
        XCTAssertEqual(off.maskRules.maskTextInputs, off.maskTextInputs)
    }

    func testVideoPlayersShowUnlessTheAppMasksThem() {
        let byDefault = EffectiveSettings.resolve(state: .active(remote), options: .init(), channel: .debug, microphoneDeclared: false)
        XCTAssertFalse(byDefault.maskRules.maskVideo)
        XCTAssertTrue(byDefault.maskRules.maskMedia, "camera previews, calls and Metal stay masked")
        var options = Keroseen.Options()
        options.privacy.maskVideo = true
        options.privacy.maskMedia = false
        let video = EffectiveSettings.resolve(state: .active(remote), options: options, channel: .debug, microphoneDeclared: false)
        XCTAssertTrue(video.maskRules.maskVideo, "whatever maskMedia says")
        XCTAssertFalse(video.maskRules.maskMedia)
        XCTAssertTrue(Keroseen.Privacy(maskVideo: true).maskVideo)
    }

    func testBodiesNeedBothSides() {
        var config = remote
        config.config.networkBodies = true
        XCTAssertTrue(EffectiveSettings.resolve(state: .active(config), options: .init(), channel: .debug, microphoneDeclared: false).networkBodies)
        var options = Keroseen.Options()
        options.network.allowBodies = false
        XCTAssertFalse(EffectiveSettings.resolve(state: .active(config), options: options, channel: .debug, microphoneDeclared: false).networkBodies)
        XCTAssertFalse(EffectiveSettings.resolve(state: .active(.fallback), options: .init(), channel: .debug, microphoneDeclared: false).networkBodies)
    }

    func testChannelDetection() {
        XCTAssertEqual(ChannelDetector.detect(isDebug: true, isSimulator: false, receiptName: "receipt", hasEmbeddedProfile: false), .debug)
        XCTAssertEqual(ChannelDetector.detect(isDebug: false, isSimulator: true, receiptName: nil, hasEmbeddedProfile: false), .debug)
        XCTAssertEqual(ChannelDetector.detect(isDebug: false, isSimulator: false, receiptName: "sandboxReceipt", hasEmbeddedProfile: false), .testflight)
        XCTAssertEqual(ChannelDetector.detect(isDebug: false, isSimulator: false, receiptName: "receipt", hasEmbeddedProfile: false), .appStore)
        XCTAssertEqual(ChannelDetector.detect(isDebug: false, isSimulator: false, receiptName: "receipt", hasEmbeddedProfile: true), .unknown, "ad hoc")
        XCTAssertEqual(ChannelDetector.detect(isDebug: false, isSimulator: false, receiptName: nil, hasEmbeddedProfile: false), .unknown)
    }

    func testAPausedProjectGoesQuiet() throws {
        let paused = try decode(#"{"enabled":true,"config":{"paused":true}}"#)
        XCTAssertTrue(paused.config.paused)
        XCTAssertFalse(paused.isOn)
        XCTAssertEqual(ConfigRules.afterFetch(.ok(paused), cache: nil, now: now).state, .quiet)
        let disabled = try decode(#"{"enabled":false,"config":{"paused":true}}"#)
        XCTAssertEqual(ConfigRules.afterFetch(.ok(disabled), cache: nil, now: now).state, .quiet)
    }

    func testUnknownKeysInTheConfigAreIgnored() throws {
        let config = try decode(#"{"enabled":true,"project_name":"P","future_top_level":1,"config":{"shake":false,"future_trigger":true}}"#)
        XCTAssertFalse(config.config.shake)
        XCTAssertTrue(config.isOn)
    }

    // MARK: Optional fields the API takes (`accepts`)

    func testAcceptsIsReadLeniently() throws {
        XCTAssertTrue(try decode(#"{"enabled":true,"accepts":["device_profile"]}"#).acceptsDeviceProfile)
        XCTAssertTrue(try decode(#"{"enabled":true,"accepts":["later_field","device_profile"]}"#).acceptsDeviceProfile, "fields the SDK doesn't know are ignored")
        XCTAssertTrue(try decode(#"{"enabled":true,"accepts":[42,null,"device_profile"]}"#).acceptsDeviceProfile, "an entry that isn't a string is skipped")
        for json in [#"{"enabled":true}"#, #"{"enabled":true,"accepts":[]}"#, #"{"enabled":true,"accepts":null}"#,
                     #"{"enabled":true,"accepts":"device_profile"}"#, #"{"enabled":true,"accepts":{"device_profile":true}}"#,
                     #"{"enabled":true,"accepts":["DEVICE_PROFILE"]}"#] {
            let config = try decode(json)
            XCTAssertFalse(config.acceptsDeviceProfile, json)
            XCTAssertTrue(config.isOn, "the rest of the config stands: \(json)")
        }
        XCTAssertFalse(AppRemoteConfig.fallback.acceptsDeviceProfile, "before the API answers, newer fields stay out")
    }

    // MARK: Whether keroseen transcribes voice notes (`voice_transcription`)

    func testVoiceTranscriptionIsOnOnlyWhenTheAPISaysTrue() throws {
        XCTAssertTrue(try decode(#"{"enabled":true,"voice_transcription":true}"#).voiceTranscription)
        // An API from before the field, production's false, and anything that isn't a boolean: off.
        for json in [#"{"enabled":true}"#, #"{"enabled":true,"voice_transcription":false}"#, #"{"enabled":true,"voice_transcription":null}"#,
                     #"{"enabled":true,"voice_transcription":"true"}"#, #"{"enabled":true,"voice_transcription":1}"#,
                     #"{"enabled":true,"voice_transcription":{"on":true}}"#] {
            let config = try decode(json)
            XCTAssertFalse(config.voiceTranscription, json)
            XCTAssertTrue(config.isOn, "the rest of the config stands: \(json)")
        }
        XCTAssertFalse(AppRemoteConfig.fallback.voiceTranscription, "before the API answers, a voice note isn't said to be transcribed")
    }

    func testVoiceTranscriptionIsCachedAndAnOlderCacheReadsAsOff() throws {
        var config = remote
        config.voiceTranscription = true
        let file = ConfigCacheFile(url: temporaryDirectory().appendingPathComponent("config.json"), projectKey: "kp_a", apiBase: URL(string: "https://api.keroseen.io")!)
        file.save(CachedConfig(fetchedAt: now, quiet: false, config: config))
        XCTAssertEqual(file.load()?.config?.voiceTranscription, true)
        config.voiceTranscription = false
        file.save(CachedConfig(fetchedAt: now, quiet: false, config: config))
        XCTAssertEqual(file.load()?.config?.voiceTranscription, false)
        // A cache written before the field: off.
        var older = try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(remote)) as! [String: Any]
        older["voice_transcription"] = nil
        XCTAssertFalse(try WireJSON.decoder().decode(AppRemoteConfig.self, from: JSONSerialization.data(withJSONObject: older)).voiceTranscription)
    }

    func testTheSettingsCarryWhetherVoiceNotesAreTranscribed() {
        var transcribing = remote
        transcribing.voiceTranscription = true
        func settings(_ state: ConfigState) -> EffectiveSettings {
            EffectiveSettings.resolve(state: state, options: .init(), channel: .debug, microphoneDeclared: true)
        }
        XCTAssertTrue(settings(.active(transcribing)).voiceTranscription)
        XCTAssertFalse(settings(.active(remote)).voiceTranscription)
        XCTAssertFalse(settings(.active(.fallback)).voiceTranscription, "the defaults, before an answer")
    }

    func testAcceptsIsCachedWithTheConfig() throws {
        var config = remote
        config.acceptsDeviceProfile = true
        let file = ConfigCacheFile(url: temporaryDirectory().appendingPathComponent("config.json"), projectKey: "kp_a", apiBase: URL(string: "https://api.keroseen.io")!)
        file.save(CachedConfig(fetchedAt: now, quiet: false, config: config))
        XCTAssertEqual(file.load()?.config?.acceptsDeviceProfile, true)
        config.acceptsDeviceProfile = false
        file.save(CachedConfig(fetchedAt: now, quiet: false, config: config))
        XCTAssertEqual(file.load()?.config?.acceptsDeviceProfile, false)
    }

    func testTheProfileRunsOnlyWhenTheProjectTheAppAndTheAPIAllAllowIt() {
        var accepting = remote
        accepting.acceptsDeviceProfile = true
        var off = Keroseen.Options()
        off.features.deviceProfile = false
        func profile(_ state: ConfigState, _ options: Keroseen.Options = .init()) -> Bool {
            EffectiveSettings.resolve(state: state, options: options, channel: .debug, microphoneDeclared: false).deviceProfile
        }
        XCTAssertTrue(profile(.active(accepting)))
        XCTAssertFalse(profile(.active(remote)), "an API without device_profile in accepts")
        XCTAssertFalse(profile(.active(.fallback)), "no answer yet")
        XCTAssertFalse(profile(.active(accepting), off), "features.deviceProfile: false")
        XCTAssertFalse(profile(.quiet), "the project is off")
    }

    func testTheAPIsFullAnswerDecodes() throws {
        // What GET /api/app/config sends: DEFAULT_APP_CONFIG with the project's settings over it.
        let config = try decode(##"{"enabled":true,"project_name":"Meridian Health","config":{"shake":true,"floating_button":false,"screenshot_trigger":true,"voice_notes":true,"screen_recording":true,"mask_text_inputs":true,"network_bodies":false,"paused":false},"button":{"color":"#3b82f6","size":"default","icon":"bug","icon_png":null,"preset_icon":"bug"},"keroiq_enabled":false,"max_recording_seconds":180,"max_upload_bytes":68157440,"accepts":["device_profile"]}"##)
        XCTAssertEqual(config, AppRemoteConfig(enabled: true, projectName: "Meridian Health", config: .defaults, keroiqEnabled: false,
                                               maxRecordingSeconds: 180, maxUploadBytes: 68_157_440, button: .defaults, acceptsDeviceProfile: true))
    }
}
