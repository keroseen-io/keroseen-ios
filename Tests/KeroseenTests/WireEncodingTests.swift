import XCTest
@testable import Keroseen

/// The JSON the SDK sends must match `packages/shared/src/types/app.ts`
/// (and `ReproStep` / `NetworkRequest` in `capture.ts`) key for key. These
/// lists are copied from those interfaces; if either side changes, this
/// file is where it shows.
final class WireEncodingTests: XCTestCase {
    // interface AppReportInput
    static let reportInputKeys: Set<String> = [
        "comment", "severity", "screen_name", "screen_title", "author_name", "author_email", "guest_token",
        "app_context", "screen_trail", "network_log", "app_logs", "recording_seconds", "voice_seconds",
    ]
    static let reportInputRequired: Set<String> = ["comment", "screen_name", "app_context"]

    // interface AppContext (every key required; some nullable)
    static let appContextKeys: Set<String> = [
        "bundle_id", "app_name", "app_version", "app_build", "channel", "device_model", "os_name", "os_version",
        "locale", "screen_width", "screen_height", "screen_scale", "orientation", "network_type", "battery_level",
        "low_power_mode", "memory_free_mb", "disk_free_mb", "sdk_version",
    ]
    // (device_profile is optional, and not sent when empty: DeviceProfileTests.)
    static let appContextNullable: Set<String> = [
        "app_name", "locale", "orientation", "network_type", "battery_level", "low_power_mode", "memory_free_mb", "disk_free_mb",
    ]

    // interface AppConfig, AppRemoteConfig, AppLogLine, AppReportCreated, ReproStep, NetworkRequest
    static let appConfigKeys: Set<String> = ["shake", "floating_button", "screenshot_trigger", "voice_notes", "screen_recording", "mask_text_inputs", "network_bodies", "paused"]
    /// `AppRemoteConfig`'s keys (the cache writes `diagnostics` as its bits: KeroseenDiagnostics reads them).
    static let remoteConfigKeys: Set<String> = ["enabled", "project_name", "config", "button", "keroiq_enabled", "max_recording_seconds", "max_upload_bytes", "accepts",
                                                "diagnostics", "voice_transcription"]
    static let buttonKeys: Set<String> = ["color", "size", "icon", "icon_png", "preset_icon"]
    static let logLineKeys: Set<String> = ["level", "message", "timestamp"]
    static let createdKeys: Set<String> = ["id", "public_number", "created_at"]
    static let reproStepKeys: Set<String> = ["type", "description", "target", "url", "timestamp"]
    static let networkRequestKeys: Set<String> = ["url", "method", "status", "duration_ms", "ok", "error_message", "timestamp"]
    /// Optional on NetworkRequest; sent only when the project has network_bodies on.
    static let networkBodyKeys: Set<String> = ["request_body", "response_body"]

    static func context(nulls: Bool = false) -> AppContext {
        AppContext(bundleId: "com.example.app", appName: nulls ? nil : "Example", appVersion: "2.4", appBuild: "118",
                   channel: .testflight, deviceModel: "iPhone 15 Pro", osName: "iOS", osVersion: "27.1",
                   locale: nulls ? nil : "en-AU", screenWidth: 393, screenHeight: 852, screenScale: 3,
                   orientation: nulls ? nil : .portrait, networkType: nulls ? nil : .wifi,
                   batteryLevel: nulls ? nil : 0.8, lowPowerMode: nulls ? nil : false,
                   memoryFreeMb: nulls ? nil : 1200, diskFreeMb: nulls ? nil : 38000, sdkVersion: "0.1.0")
    }

    static func fullInput() -> AppReportInput {
        AppReportInput(
            comment: "The Pay button stays grey", severity: .major, screenName: "Checkout › Payment", screenTitle: "Payment",
            authorName: "Jo", authorEmail: "jo@example.com", guestToken: "g-1", appContext: context(),
            screenTrail: [ReproStep(type: .navigate, description: "Opened Checkout", target: nil, url: "ios-app://com.example.app/Checkout", timestamp: "2026-10-30T00:00:00.000Z")],
            networkLog: [NetworkRequest(url: "https://api.example.com/pay", method: "POST", status: 500, durationMs: 120, ok: false, errorMessage: nil, timestamp: "2026-10-30T00:00:01.000Z")],
            appLogs: [AppLogLine(level: .warning, message: "Card declined", timestamp: "2026-10-30T00:00:02.000Z")],
            recordingSeconds: 42, voiceSeconds: 18
        )
    }

    private func encode<T: Encodable>(_ value: T) throws -> [String: Any] {
        try jsonObject(WireJSON.encoder().encode(value))
    }

    func testReportInputHasExactlyTheContractKeys() throws {
        let json = try encode(Self.fullInput())
        XCTAssertEqual(Set(json.keys), Self.reportInputKeys)
        XCTAssertEqual(json["severity"] as? String, "major")
        XCTAssertEqual(json["screen_name"] as? String, "Checkout › Payment")
        XCTAssertEqual(json["recording_seconds"] as? Double, 42)
    }

    func testOptionalReportKeysAreLeftOutWhenEmpty() throws {
        let input = AppReportInput(comment: "", severity: nil, screenName: "Home", screenTitle: nil, authorName: nil, authorEmail: nil,
                                   guestToken: nil, appContext: Self.context(), screenTrail: nil, networkLog: nil, appLogs: nil,
                                   recordingSeconds: nil, voiceSeconds: nil)
        let json = try encode(input)
        XCTAssertEqual(Set(json.keys), Self.reportInputRequired)
        XCTAssertFalse(json.values.contains { $0 is NSNull }, "optional keys are omitted, never null (severity can't be null)")
    }

    func testAppContextSendsEveryKeyWithNullsExplicit() throws {
        let full = try encode(Self.context())
        XCTAssertEqual(Set(full.keys), Self.appContextKeys)
        XCTAssertEqual(full["channel"] as? String, "testflight")
        XCTAssertEqual(full["orientation"] as? String, "portrait")
        XCTAssertEqual(full["network_type"] as? String, "wifi")

        let nulls = try encode(Self.context(nulls: true))
        XCTAssertEqual(Set(nulls.keys), Self.appContextKeys, "nullable keys are still present")
        for key in Self.appContextNullable {
            XCTAssertTrue(nulls[key] is NSNull, "\(key) should be JSON null")
        }
        for key in Self.appContextKeys.subtracting(Self.appContextNullable) {
            XCTAssertFalse(nulls[key] is NSNull, "\(key) is required and non-null")
        }
    }

    func testChannelValuesMatchAppChannel() {
        XCTAssertEqual(([.debug, .testflight, .appStore, .unknown] as [AppChannel]).map(\.rawValue), ["debug", "testflight", "app_store", "unknown"])
        XCTAssertEqual(AppChannel.appStore.label, "App Store")
        XCTAssertEqual(AppChannel.testflight.label, "TestFlight")
        XCTAssertEqual(AppChannel.debug.label, "Debug")
    }

    func testReproStepAndNetworkRequestKeys() throws {
        let step = try encode(ReproStep(type: .click, description: "Tapped", target: "(1, 2)", url: "ios-app://a/b", timestamp: "t"))
        XCTAssertEqual(Set(step.keys), Self.reproStepKeys)
        let noTarget = try encode(ReproStep(type: .navigate, description: "Opened", target: nil, url: "ios-app://a/b", timestamp: "t"))
        XCTAssertEqual(Set(noTarget.keys), Self.reproStepKeys.subtracting(["target"]))

        let failed = try encode(NetworkRequest(url: "https://a.b/c", method: "GET", status: nil, durationMs: 3, ok: false, errorMessage: "offline", timestamp: "t"))
        XCTAssertEqual(Set(failed.keys), Self.networkRequestKeys, "no body keys unless bodies are on")
        XCTAssertTrue(failed["status"] is NSNull)
        let ok = try encode(NetworkRequest(url: "https://a.b/c", method: "GET", status: 200, durationMs: 3, ok: true, errorMessage: nil, timestamp: "t"))
        XCTAssertTrue(ok["error_message"] is NSNull)
    }

    func testLogLineAndCreatedKeys() throws {
        XCTAssertEqual(Set(try encode(AppLogLine(level: .error, message: "m", timestamp: "t")).keys), Self.logLineKeys)
        XCTAssertEqual(([.debug, .info, .warning, .error] as [AppLogLine.Level]).map(\.rawValue), ["debug", "info", "warning", "error"])
        let created = try WireJSON.decoder().decode(AppReportCreated.self, from: Data(#"{"id":"p1","public_number":42,"created_at":"2026-10-30T00:00:00.000Z"}"#.utf8))
        XCTAssertEqual(created, AppReportCreated(id: "p1", publicNumber: 42, createdAt: "2026-10-30T00:00:00.000Z"))
    }

    func testConfigKeysMatchTheContract() throws {
        XCTAssertEqual(Set(try encode(AppConfig.defaults).keys), Self.appConfigKeys)
        XCTAssertEqual(Set(try encode(AppRemoteConfig.fallback).keys), Self.remoteConfigKeys)
        let button = try XCTUnwrap(try encode(AppRemoteConfig.fallback)["button"] as? [String: Any])
        XCTAssertEqual(Set(button.keys), Self.buttonKeys)
        XCTAssertTrue(button["icon_png"] is NSNull)
    }

    func testDefaultsMatchDefaultAppConfig() {
        // DEFAULT_APP_CONFIG in app.ts
        XCTAssertEqual(AppConfig.defaults, AppConfig(shake: true, floatingButton: false, screenshotTrigger: true, voiceNotes: true,
                                                     screenRecording: true, maskTextInputs: true, networkBodies: false, paused: false))
        XCTAssertEqual(AppRemoteConfig.maxRecordingSecondsCap, 180) // APP_MAX_RECORDING_SECONDS
    }

    func testAppScreenURLMatchesTheSharedFunction() {
        XCTAssertEqual(appScreenURL(bundleId: "com.example.app", screenName: "Checkout › Payment"), "ios-app://com.example.app/Checkout/Payment")
        XCTAssertEqual(appScreenURL(bundleId: "b", screenName: "Café & Co › Menu"), "ios-app://b/Caf%C3%A9%20%26%20Co/Menu")
        XCTAssertEqual(appScreenURL(bundleId: "b", screenName: " › Home ›  "), "ios-app://b/Home")
        XCTAssertEqual(appScreenURL(bundleId: "b", screenName: "it's (new)!*~"), "ios-app://b/it's%20(new)!*~")
        XCTAssertEqual(appScreenURL(bundleId: "b", screenName: "a/b?c=d"), "ios-app://b/a%2Fb%3Fc%3Dd")
    }

    func testTimestampsAreJavaScriptISOStrings() {
        let s = ISOTime.string(Date(timeIntervalSince1970: 1_800_000_000.5))
        XCTAssertEqual(s, "2027-01-15T08:00:00.500Z")
        XCTAssertNotNil(s.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$"#, options: .regularExpression))
    }

    // MARK: The API's limits (strict validation: over a limit is a 400)

    func testNetworkBodiesAreSentOnlyWhenThere() throws {
        var call = NetworkRequest(url: "https://a.b/c", method: "POST", status: 200, durationMs: 3, ok: true, errorMessage: nil, timestamp: "t")
        XCTAssertEqual(Set(try encode(call).keys), Self.networkRequestKeys, "no body keys when there are no bodies")
        call.requestBody = #"{"email":"jo@example.com"}"#
        call.responseBody = String(repeating: "r", count: 9000)
        let json = try encode(call.fitted())
        XCTAssertEqual(Set(json.keys), Self.networkRequestKeys.union(Self.networkBodyKeys))
        XCTAssertEqual((json["response_body"] as? String)?.count, 4096, "each body is cut to the API's 4,096 characters")
        XCTAssertTrue(NetworkRequest.bodiesOnTheWire)
    }

    func testReportsAreFittedToTheAPIsLimits() throws {
        var input = Self.fullInput()
        input.comment = String(repeating: "a", count: 5000)
        input.screenName = "   "
        input.screenTitle = String(repeating: "t", count: 300)
        input.authorEmail = "not an email"
        input.authorName = String(repeating: "n", count: 300)
        input.appContext.batteryLevel = 1.7
        input.appContext.screenScale = 0
        input.appContext.locale = String(repeating: "l", count: 80)
        input.screenTrail = (0..<150).map { ReproStep(type: .click, description: String(repeating: "d", count: 900) + "\($0)", target: String(repeating: "x", count: 900), url: "ios-app://b/" + String(repeating: "u", count: 3000), timestamp: "t") }
        input.networkLog = (0..<250).map { NetworkRequest(url: "https://a.b/" + String(repeating: "p", count: 3000), method: "PROPFINDPROPFINDPROPFIND", status: 1234, durationMs: -5, ok: false, errorMessage: String(repeating: "e", count: 2000), timestamp: "t\($0)") }
        input.appLogs = (0..<250).map { AppLogLine(level: .info, message: String(repeating: "m", count: 3000), timestamp: "t\($0)") }
        input.recordingSeconds = 500
        input.voiceSeconds = 9000

        let fitted = input.fitted()
        XCTAssertEqual(fitted.comment.count, 2000)
        XCTAssertEqual(fitted.screenName, "Unnamed screen")
        XCTAssertEqual(fitted.screenTitle?.count, 200)
        XCTAssertNil(fitted.authorEmail, "an email the API would refuse is left out")
        XCTAssertEqual(fitted.authorName?.count, 200)
        XCTAssertEqual(fitted.appContext.batteryLevel, 1)
        XCTAssertEqual(fitted.appContext.screenScale, 1)
        XCTAssertEqual(fitted.appContext.locale?.count, 35)
        XCTAssertLessThanOrEqual(fitted.screenTrail!.count, 100)
        XCTAssertTrue(fitted.screenTrail!.allSatisfy { $0.description.count <= 500 && ($0.target?.count ?? 0) <= 500 && $0.url.count <= 2000 })
        XCTAssertLessThanOrEqual(fitted.networkLog!.count, 200)
        XCTAssertTrue(fitted.networkLog!.allSatisfy { $0.url.count <= 2000 && $0.method.count <= 16 && $0.status == nil && $0.durationMs == 0 && ($0.errorMessage?.count ?? 0) <= 1000 })
        XCTAssertLessThanOrEqual(fitted.appLogs!.count, 200)
        XCTAssertTrue(fitted.appLogs!.allSatisfy { $0.message.count <= 2000 })
        XCTAssertEqual(fitted.recordingSeconds, 190)
        XCTAssertEqual(fitted.voiceSeconds, 600)
        XCTAssertEqual(fitted.networkLog!.last?.timestamp, "t249", "the most recent are kept")
        XCTAssertLessThanOrEqual(try WireJSON.encoder().encode(fitted).count, 1024 * 1024, "the data part fits in 1 MB")
    }

    func testEmailsAreCheckedAsTheAPIChecksThem() {
        for ok in ["jo@example.com", "jo.bloggs+qa@mail.example.co.uk", "o'neil@example.ie"] { XCTAssertTrue(WireLimits.isEmail(ok), ok) }
        for bad in ["jo", "jo@", "@example.com", "jo@example", "jo bloggs@example.com", ".jo@example.com"] { XCTAssertFalse(WireLimits.isEmail(bad), bad) }
    }

    func testAFittedReportIsUnchangedWhenWithinLimits() {
        XCTAssertEqual(try WireJSON.encoder().encode(Self.fullInput().fitted()), try WireJSON.encoder().encode(Self.fullInput()))
    }

    // MARK: A native app's report, byte for byte

    /// What a native app (no binding) sends, frozen from main at 88bfab2,
    /// before the bindings' hooks: the data part and the SDK header. A binding
    /// adds `app_context.framework` and a second token to the header; a native
    /// app's report must stay exactly this.
    static let nativeReportJSON = #"{"app_context":{"app_build":"118","app_name":"Example","app_version":"2.4","battery_level":0.8,"bundle_id":"com.example.app","channel":"testflight","device_model":"iPhone 15 Pro","disk_free_mb":38000,"locale":"en-AU","low_power_mode":false,"memory_free_mb":1200,"network_type":"wifi","orientation":"portrait","os_name":"iOS","os_version":"27.1","screen_height":852,"screen_scale":3,"screen_width":393,"sdk_version":"0.1.0"},"app_logs":[{"level":"warning","message":"Card declined","timestamp":"2026-10-30T00:00:02.000Z"}],"author_email":"jo@example.com","author_name":"Jo","comment":"The Pay button stays grey","guest_token":"g-1","network_log":[{"duration_ms":120,"error_message":null,"method":"POST","ok":false,"status":500,"timestamp":"2026-10-30T00:00:01.000Z","url":"https://api.example.com/pay"}],"recording_seconds":42,"screen_name":"Checkout › Payment","screen_title":"Payment","screen_trail":[{"description":"Opened Checkout","timestamp":"2026-10-30T00:00:00.000Z","type":"navigate","url":"ios-app://com.example.app/Checkout"}],"severity":"major","voice_seconds":18}"#
    static let nativeMinimalJSON = #"{"app_context":{"app_build":"118","app_name":null,"app_version":"2.4","battery_level":null,"bundle_id":"com.example.app","channel":"testflight","device_model":"iPhone","disk_free_mb":null,"locale":null,"low_power_mode":null,"memory_free_mb":null,"network_type":null,"orientation":null,"os_name":"iOS","os_version":"27.1","screen_height":852,"screen_scale":3,"screen_width":393,"sdk_version":"0.1.0"},"comment":"Home","screen_name":"Home"}"#

    func testANativeReportIsByteForByteAsBefore() throws {
        XCTAssertEqual(String(decoding: try WireJSON.encoder().encode(Self.fullInput().fitted()), as: UTF8.self), Self.nativeReportJSON)
        // Device and app switched off, nothing optional: the fewest keys a report has.
        let parts = ReportBuilder.Parts(note: " Home ", severity: nil, screenName: "Home", screenTitle: nil,
                                        context: ContextSnapshot(appContext: Self.context(nulls: true), trail: [], network: [], logs: [], diskFreeMb: nil,
                                                                 reporter: .init(), networkBodies: false),
                                        guestToken: nil, voice: nil, recording: nil)
        var include = Inclusions()
        include.device = false
        XCTAssertEqual(String(decoding: try WireJSON.encoder().encode(ReportBuilder.input(parts, include: include)), as: UTF8.self), Self.nativeMinimalJSON)
        XCTAssertEqual(SDKInfo.headerValue, "ios/0.1.0")
        let request = APIClient(base: URL(string: "https://api.test.keroseen")!, projectKey: "k", bundleId: "b").request("api/app/config", method: "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Keroseen-SDK"), "ios/0.1.0")
    }
}
