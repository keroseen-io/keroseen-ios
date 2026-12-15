import XCTest
@testable import Keroseen

/// What core keeps for KeroseenDiagnostics, a separate product: the config's
/// `diagnostics` switches, cached with the rest, and the screen the app named.
/// Core itself never reads them; an app with core alone sends exactly what it
/// did (`WireEncodingTests.testANativeReportIsByteForByteAsBefore`).
final class DiagnosticsSeamTests: XCTestCase {
    private func decode(_ json: String) throws -> AppRemoteConfig {
        try WireJSON.decoder().decode(AppRemoteConfig.self, from: Data(json.utf8))
    }

    func testTheSwitchesAreReadAsBitsInCoresOrder() throws {
        XCTAssertEqual(AppRemoteConfig.diagnosticsSwitches.map(\.stringValue), ["crashes", "hangs", "handled_errors", "exception_messages"])
        let all = try decode(#"{"enabled":true,"diagnostics":{"crashes":true,"hangs":true,"handled_errors":true,"crash_rate":false,"logs":false,"exception_messages":true}}"#)
        XCTAssertEqual(all.diagnostics, 15)
        XCTAssertEqual(try decode(#"{"enabled":true,"diagnostics":{"handled_errors":true}}"#).diagnostics, 4)
        XCTAssertEqual(try decode(#"{"enabled":true,"diagnostics":{"crashes":true,"crash_rate":true,"logs":true,"later":true}}"#).diagnostics, 1,
                       "switches core doesn't know (step 8a's) are ignored")
        XCTAssertEqual(try decode(#"{"enabled":true,"diagnostics":{"crashes":true,"sampling":0.5,"handled_errors":true,"hangs":"yes"}}"#).diagnostics, 5,
                       "a later key of another type, or one switch of the wrong type, leaves the others as they are")
        for json in [#"{"enabled":true}"#, #"{"enabled":true,"diagnostics":null}"#, #"{"enabled":true,"diagnostics":"on"}"#,
                     #"{"enabled":true,"diagnostics":{"crashes":"yes"}}"#, #"{"enabled":true,"diagnostics":{"crashes":1}}"#,
                     #"{"enabled":true,"diagnostics":[true]}"#, #"{"enabled":true,"handled_errors":true,"crashes":true}"#] {
            let config = try decode(json)
            XCTAssertEqual(config.diagnostics, 0, "anything but booleans in `diagnostics` is off: \(json)")
            XCTAssertTrue(config.isOn, "the rest of the config stands: \(json)")
        }
        XCTAssertEqual(AppRemoteConfig.fallback.diagnostics, 0, "before the API answers, everything is off")
    }

    func testTheSwitchesAreCachedWithTheConfigAsTheirBits() throws {
        var config = try decode(#"{"enabled":true,"project_name":"P","diagnostics":{"hangs":true,"exception_messages":true}}"#)
        XCTAssertEqual(config.diagnostics, 10)
        let file = ConfigCacheFile(url: temporaryDirectory().appendingPathComponent("config.json"), projectKey: "kp_a", apiBase: URL(string: "https://api.keroseen.io")!)
        file.save(CachedConfig(fetchedAt: Date(), quiet: false, config: config))
        XCTAssertEqual(file.load()?.config?.diagnostics, 10)
        XCTAssertTrue(try String(contentsOf: file.url, encoding: .utf8).contains(#""diagnostics":10"#), "the cache keeps the bits")
        config.diagnostics = 0
        file.save(CachedConfig(fetchedAt: Date(), quiet: false, config: config))
        XCTAssertEqual(file.load()?.config?.diagnostics, 0)
        XCTAssertEqual(try decode(#"{"enabled":true,"diagnostics":999}"#).diagnostics, 999 & 15, "bits core doesn't know are dropped")
    }

    func testTheFullAnswerWithDiagnosticsDecodesAsBefore() throws {
        // GET /api/app/config today (docs/api-reference.md): config's own
        // diagnostics_* settings are the project's, ignored; the top-level
        // object is what's in effect.
        let config = try decode(##"{"enabled":true,"project_name":"Acme Shop","config":{"shake":true,"floating_button":false,"screenshot_trigger":true,"voice_notes":true,"screen_recording":true,"mask_text_inputs":true,"network_bodies":false,"paused":false,"diagnostics_crashes":true,"diagnostics_hangs":true,"diagnostics_handled_errors":true,"diagnostics_exception_messages":false},"button":{"color":"#3b82f6","size":"default","icon":"bug","icon_png":null,"preset_icon":"bug"},"keroiq_enabled":true,"max_recording_seconds":180,"max_upload_bytes":68157440,"accepts":["device_profile","framework"],"diagnostics":{"crashes":false,"hangs":false,"handled_errors":true,"crash_rate":false,"logs":false,"exception_messages":false}}"##)
        var expected = AppRemoteConfig(enabled: true, projectName: "Acme Shop", config: .defaults, keroiqEnabled: true,
                                       maxRecordingSeconds: 180, maxUploadBytes: 68_157_440, button: .defaults, acceptsDeviceProfile: true, acceptsFramework: true)
        expected.diagnostics = 4
        XCTAssertEqual(config, expected)
    }

    @MainActor
    func testTheNamedScreenIsOnlyOneTheAppNamed() {
        let trail = ScreenTrail()
        XCTAssertNil(trail.named, "nothing named yet")
        trail.track("Checkout", title: "Pay", at: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(trail.named, "Checkout")
        let id = UUID()
        trail.swiftUIAppeared(id, name: "Checkout › Payment", title: nil, at: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(trail.named, "Checkout › Payment", "the newest named")
        trail.swiftUIDisappeared(id)
        XCTAssertEqual(trail.named, "Checkout")
        let named = ScreenTrail()
        named.track("Unnamed screen", title: nil)
        XCTAssertNil(named.named, "the placeholder isn't a name")
    }

    @MainActor
    func testTheSeamWithoutAStartedEngine() {
        let saved = Engine.shared
        Engine.shared = nil
        defer { Engine.shared = saved }
        XCTAssertNil(DiagnosticsSeam.current())
        XCTAssertNil(DiagnosticsSeam.screen())
        DiagnosticsSeam.refuse() // nothing to send quiet
        var calls = 0
        DiagnosticsSeam.observe { calls += 1 }
        DiagnosticsSeam.hook?()
        XCTAssertEqual(calls, 1)
        DiagnosticsSeam.observe(nil)
        XCTAssertNil(DiagnosticsSeam.hook, "nil stops")
    }
}
