import Foundation

// The wire types the SDK and keroseen's API agree on. They mirror
// `packages/shared/src/types/app.ts` (and `ReproStep` / `NetworkRequest`
// from `capture.ts`) in the keroseen repo, key for key. JSON keys are
// snake_case; every key is spelled out in `CodingKeys` so a rename on
// either side shows up in review and in `WireEncodingTests`.
//
// Decoding is lenient everywhere the server is the source: a missing or
// mistyped field takes its default rather than failing the whole value
// ("degrade safely on bad server data").

/// Which build of the app a report came from (`AppChannel`).
enum AppChannel: String, Codable, Sendable {
    case debug
    case testflight
    case appStore = "app_store"
    case unknown

    /// The label the API stores in `pins.environment`.
    var label: String {
        switch self {
        case .debug: return "Debug"
        case .testflight: return "TestFlight"
        case .appStore: return "App Store"
        case .unknown: return "Unknown"
        }
    }
}

// MARK: - Remote config

/// An iOS app project's settings (`AppConfig`). Absent keys take the
/// defaults in `DEFAULT_APP_CONFIG`.
struct AppConfig: Equatable, Sendable {
    var shake: Bool
    var floatingButton: Bool
    var screenshotTrigger: Bool
    var voiceNotes: Bool
    var screenRecording: Bool
    var maskTextInputs: Bool
    var networkBodies: Bool
    /// An admin paused reporting: the remote kill switch. The API also
    /// answers `enabled: false` then; either one sends the SDK quiet.
    var paused: Bool

    /// `DEFAULT_APP_CONFIG`.
    static let defaults = AppConfig(
        shake: true,
        floatingButton: false,
        screenshotTrigger: true,
        voiceNotes: true,
        screenRecording: true,
        maskTextInputs: true,
        networkBodies: false,
        paused: false
    )
}

extension AppConfig: Codable {
    enum CodingKeys: String, CodingKey {
        case shake
        case floatingButton = "floating_button"
        case screenshotTrigger = "screenshot_trigger"
        case voiceNotes = "voice_notes"
        case screenRecording = "screen_recording"
        case maskTextInputs = "mask_text_inputs"
        case networkBodies = "network_bodies"
        case paused
    }

    /// Lenient: keys the SDK doesn't know yet are ignored, and a missing or
    /// mistyped key takes its default.
    init(from decoder: Decoder) throws {
        let d = AppConfig.defaults
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            self = d
            return
        }
        func flag(_ key: CodingKeys, _ fallback: Bool) -> Bool {
            (try? c.decodeIfPresent(Bool.self, forKey: key)) ?? fallback
        }
        self.init(
            shake: flag(.shake, d.shake),
            floatingButton: flag(.floatingButton, d.floatingButton),
            screenshotTrigger: flag(.screenshotTrigger, d.screenshotTrigger),
            voiceNotes: flag(.voiceNotes, d.voiceNotes),
            screenRecording: flag(.screenRecording, d.screenRecording),
            maskTextInputs: flag(.maskTextInputs, d.maskTextInputs),
            networkBodies: flag(.networkBodies, d.networkBodies),
            paused: flag(.paused, d.paused)
        )
    }
}

/// How the floating button looks (`AppButtonStyle`): Settings › Branding's
/// button colour, size and icon, the ones the website widget draws.
struct AppButtonStyle: Equatable, Sendable {
    enum Icon: String, Sendable { case bug, pin, chat, star, logo, custom }

    /// `#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa`.
    var color: String
    var small: Bool
    var icon: Icon
    /// The uploaded icon, a PNG in base64; set only when `icon` is
    /// `.custom`. A string, not `Data`: settings are compared often, and
    /// comparing `Data` costs the SDK far more binary.
    var iconPNG: String?
    /// `preset_icon`: the org's chosen preset (never `.custom`), drawn when
    /// the uploaded icon can't be.
    var preset: Icon = .bug

    /// `DEFAULT_APP_BUTTON_STYLE`, the widget's own defaults.
    static let defaults = AppButtonStyle(color: "#3b82f6", small: false, icon: .bug, iconPNG: nil)
    /// The API caps the PNG's data URL at 40,000 characters; the dashboard
    /// makes it 72 pixels square.
    static let maxPNGBytes = 30_000
    static let maxPNGSide: UInt32 = 256
}

extension AppButtonStyle {
    private static let pngPrefix = "data:image/png;base64,"

    /// From `button`, kept as plain strings (its own `Codable` type costs
    /// the SDK more binary). Lenient: a colour or icon it can't draw takes
    /// the default, and `custom` without a readable PNG is the org's preset
    /// (`preset_icon`), or the default icon from an API that doesn't send one.
    init(wire: [String: String?]?) {
        let d = AppButtonStyle.defaults
        func string(_ key: String) -> String? { wire?[key] ?? nil }
        color = string("color").flatMap { HexColor.parse($0) == nil ? nil : $0 } ?? d.color
        small = string("size") == "small"
        let icon = string("icon").flatMap(Icon.init(rawValue:)) ?? d.icon
        let preset = string("preset_icon").flatMap(Icon.init(rawValue:)).flatMap { $0 == .custom ? nil : $0 } ?? d.icon
        let png = icon == .custom ? string("icon_png").flatMap(Self.pngBase64(fromDataURL:)) : nil
        self.icon = icon == .custom && png == nil ? preset : icon
        iconPNG = png
        self.preset = preset
    }

    var wire: [String: String?] {
        ["color": color, "size": small ? "small" : "default", "icon": icon.rawValue,
         "icon_png": iconPNG.map { Self.pngPrefix + $0 }, "preset_icon": preset.rawValue]
    }

    /// The base64 of a PNG data URL, if it holds a PNG of at most `maxPNGBytes`
    /// and `maxPNGSide` pixels a side (a small file can unpack to a huge image).
    static func pngBase64(fromDataURL url: String) -> String? {
        guard url.hasPrefix(pngPrefix) else { return nil }
        let base64 = String(url.dropFirst(pngPrefix.count))
        guard let data = Data(base64Encoded: base64), data.count <= maxPNGBytes, data.count >= 24,
              data[0] == 0x89, data[1] == 0x50, data[2] == 0x4E, data[3] == 0x47,
              data[12] == 0x49, data[13] == 0x48, data[14] == 0x44, data[15] == 0x52 else { return nil } // IHDR
        func side(_ at: Int) -> UInt32 { data[at..<(at + 4)].reduce(0) { $0 << 8 | UInt32($1) } }
        guard (1...maxPNGSide).contains(side(16)), (1...maxPNGSide).contains(side(20)) else { return nil }
        return base64
    }
}

/// A string, or nil for any other value: one odd value in an object (a key a
/// later API adds) leaves the others standing.
private struct WireString: Decodable {
    let value: String?
    init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(String.self) }
}

/// `GET /api/app/config` (`AppRemoteConfig`).
struct AppRemoteConfig: Equatable, Sendable {
    var enabled: Bool
    var projectName: String
    var config: AppConfig
    var keroiqEnabled: Bool
    var maxRecordingSeconds: Int
    var maxUploadBytes: Int
    var button: AppButtonStyle = .defaults
    /// `accepts` lists `device_profile`: the API stores it. The API refuses a
    /// report with a key it doesn't know, so an optional field added after
    /// Release 1 goes only to an API that lists it; an older API's config
    /// has no `accepts`, and gets none of them. A Bool, not the list: the
    /// SDK knows only this one, and settings are compared often.
    var acceptsDeviceProfile = false
    /// `accepts` lists `framework` (a binding's `app_context.framework`).
    var acceptsFramework = false
    /// `voice_transcription`: keroseen sends this app's voice notes to its
    /// speech model, so the check step may say a voice note is turned into
    /// text. Only a `true` counts: an API from before it doesn't send it, and
    /// keroseen's production keeps voice notes from the model, so the app
    /// never says it of a note that won't be.
    var voiceTranscription = false
    /// `diagnostics` (`AppDiagnosticsSwitches`), which only KeroseenDiagnostics
    /// reads: bit `i` is `diagnosticsSwitches[i]`, all off unless the API says
    /// on. A bit field: settings are compared often.
    var diagnostics = 0
    /// The switches' keys in `diagnostics`, in their bits' order: cases of the
    /// config's own `CodingKeys`, as a type of their own (an enum, a struct)
    /// costs core more code.
    static let diagnosticsSwitches: [CodingKeys] = [.crashes, .hangs, .handledErrors, .exceptionMessages]

    /// `APP_MAX_RECORDING_SECONDS`.
    static let maxRecordingSecondsCap = 180
    /// Screenshot (5 MB) + video (50 MB) + audio (10 MB), the contract's caps.
    static let defaultMaxUploadBytes = 65 * 1024 * 1024
    static let uploadBytesRange = (1 * 1024 * 1024)...(1024 * 1024 * 1024)

    /// What the SDK uses before the first answer, or when the API can't be
    /// reached and nothing is cached. keroIQ is assumed on, so the
    /// check-before-send step discloses AI processing when in doubt.
    static let fallback = AppRemoteConfig(
        enabled: true,
        projectName: "",
        config: .defaults,
        keroiqEnabled: true,
        maxRecordingSeconds: maxRecordingSecondsCap,
        maxUploadBytes: defaultMaxUploadBytes
    )
}

extension AppRemoteConfig {
    /// On unless the API says `enabled: false` or the project is paused.
    var isOn: Bool { enabled && !config.paused }
}

extension AppRemoteConfig: Codable {
    enum CodingKeys: String, CodingKey {
        case enabled
        case projectName = "project_name"
        case config
        case keroiqEnabled = "keroiq_enabled"
        case maxRecordingSeconds = "max_recording_seconds"
        case maxUploadBytes = "max_upload_bytes"
        case button
        case accepts
        case diagnostics
        case voiceTranscription = "voice_transcription"
        // Keys inside the `diagnostics` object (`diagnosticsSwitches`), never
        // read or written at the top level: both coders here are written out,
        // so no property needs to match them.
        case crashes, hangs
        case handledErrors = "handled_errors"
        case exceptionMessages = "exception_messages"
    }

    /// `enabled` is the one field that must be a boolean: without it the
    /// answer isn't a config at all, and the caller falls back to the cache
    /// or the defaults. Everything else degrades to its fallback value.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let f = AppRemoteConfig.fallback
        enabled = try c.decode(Bool.self, forKey: .enabled)
        let name = (try? c.decodeIfPresent(String.self, forKey: .projectName)) ?? nil
        projectName = String((name ?? "").prefix(120))
        config = (try? c.decodeIfPresent(AppConfig.self, forKey: .config)) ?? nil ?? .defaults
        keroiqEnabled = ((try? c.decodeIfPresent(Bool.self, forKey: .keroiqEnabled)) ?? nil) ?? f.keroiqEnabled
        // Missing, or anything but `true`, is off.
        voiceTranscription = (try? c.decodeIfPresent(Bool.self, forKey: .voiceTranscription)) == true
        button = AppButtonStyle(wire: ((try? c.decodeIfPresent([String: WireString].self, forKey: .button)) ?? nil)?.mapValues(\.value))
        // Lenient: not a list is an empty one, and an entry that isn't a string is skipped.
        for name in ((try? c.decodeIfPresent([WireString].self, forKey: .accepts)) ?? nil) ?? [] {
            if name.value == AppContext.CodingKeys.deviceProfile.rawValue { acceptsDeviceProfile = true }
            if name.value == AppContext.CodingKeys.framework.rawValue { acceptsFramework = true }
        }
        // The cache's bits, or the API's object, each switch on its own: one a
        // later API adds, of any type, leaves these as they are.
        if let bits = (try? c.decodeIfPresent(Int.self, forKey: .diagnostics)) ?? nil {
            diagnostics = bits & 15
        } else if let switches = try? c.nestedContainer(keyedBy: CodingKeys.self, forKey: .diagnostics) {
            for (bit, key) in Self.diagnosticsSwitches.enumerated()
            where (try? switches.decodeIfPresent(Bool.self, forKey: key)) == true {
                diagnostics |= 1 << bit
            }
        }

        let seconds = Self.number(c, .maxRecordingSeconds)
        if let seconds, seconds >= 1 {
            maxRecordingSeconds = Int(min(seconds, Double(Self.maxRecordingSecondsCap)))
        } else {
            maxRecordingSeconds = Self.maxRecordingSecondsCap
        }

        if let bytes = Self.number(c, .maxUploadBytes), bytes >= 1, bytes.isFinite {
            let clamped = min(max(bytes, Double(Self.uploadBytesRange.lowerBound)), Double(Self.uploadBytesRange.upperBound))
            maxUploadBytes = Int(clamped)
        } else {
            maxUploadBytes = f.maxUploadBytes
        }
    }

    private static func number(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        if let i = (try? c.decodeIfPresent(Int.self, forKey: key)) ?? nil { return Double(i) }
        if let d = (try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil, d.isFinite { return d }
        return nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(projectName, forKey: .projectName)
        try c.encode(config, forKey: .config)
        try c.encode(keroiqEnabled, forKey: .keroiqEnabled)
        try c.encode(maxRecordingSeconds, forKey: .maxRecordingSeconds)
        try c.encode(maxUploadBytes, forKey: .maxUploadBytes)
        try c.encode(button.wire, forKey: .button)
        var accepts: [String] = []
        if acceptsDeviceProfile { accepts.append(AppContext.CodingKeys.deviceProfile.rawValue) }
        if acceptsFramework { accepts.append(AppContext.CodingKeys.framework.rawValue) }
        try c.encode(accepts, forKey: .accepts)
        try c.encode(diagnostics, forKey: .diagnostics) // the cache's form: the bits
        try c.encode(voiceTranscription, forKey: .voiceTranscription)
    }
}

// MARK: - Report

/// Device and app state when a report was sent (`AppContext`). Every key is
/// always present; the nullable ones are sent as JSON `null`.
struct AppContext: Equatable, Sendable {
    enum Orientation: String, Codable, Sendable { case portrait, landscape }
    enum NetworkType: String, Codable, Sendable { case wifi, cellular, wired, none, unknown }

    var bundleId: String
    var appName: String?
    var appVersion: String
    var appBuild: String
    var channel: AppChannel
    var deviceModel: String
    var osName: String
    var osVersion: String
    var locale: String?
    var screenWidth: Double
    var screenHeight: Double
    var screenScale: Double
    var orientation: Orientation?
    var networkType: NetworkType?
    var batteryLevel: Double?
    var lowPowerMode: Bool?
    var memoryFreeMb: Int?
    var diskFreeMb: Int?
    var sdkVersion: String
    /// The last minute of readings; not sent when there are none.
    var deviceProfile: [AppDeviceSample]? = nil
    /// A binding's framework (`AppFramework`): `name` and `version` (null
    /// when unknown). Left out for a native app, and unless the API's config
    /// accepts it. Plain strings, as the button's style: its own `Codable`
    /// type costs the SDK more binary.
    var framework: [String: String?]? = nil
}

extension AppContext: Codable {
    enum CodingKeys: String, CodingKey {
        case bundleId = "bundle_id"
        case appName = "app_name"
        case appVersion = "app_version"
        case appBuild = "app_build"
        case channel
        case deviceModel = "device_model"
        case osName = "os_name"
        case osVersion = "os_version"
        case locale
        case screenWidth = "screen_width"
        case screenHeight = "screen_height"
        case screenScale = "screen_scale"
        case orientation
        case networkType = "network_type"
        case batteryLevel = "battery_level"
        case lowPowerMode = "low_power_mode"
        case memoryFreeMb = "memory_free_mb"
        case diskFreeMb = "disk_free_mb"
        case sdkVersion = "sdk_version"
        case deviceProfile = "device_profile"
        case framework
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bundleId, forKey: .bundleId)
        try c.encode(appName, forKey: .appName) // explicit null
        try c.encode(appVersion, forKey: .appVersion)
        try c.encode(appBuild, forKey: .appBuild)
        try c.encode(channel, forKey: .channel)
        try c.encode(deviceModel, forKey: .deviceModel)
        try c.encode(osName, forKey: .osName)
        try c.encode(osVersion, forKey: .osVersion)
        try c.encode(locale, forKey: .locale)
        try c.encode(screenWidth, forKey: .screenWidth)
        try c.encode(screenHeight, forKey: .screenHeight)
        try c.encode(screenScale, forKey: .screenScale)
        try c.encode(orientation, forKey: .orientation)
        try c.encode(networkType, forKey: .networkType)
        try c.encode(batteryLevel, forKey: .batteryLevel)
        try c.encode(lowPowerMode, forKey: .lowPowerMode)
        try c.encode(memoryFreeMb, forKey: .memoryFreeMb)
        try c.encode(diskFreeMb, forKey: .diskFreeMb)
        try c.encode(sdkVersion, forKey: .sdkVersion)
        if let deviceProfile, !deviceProfile.isEmpty { try c.encode(deviceProfile, forKey: .deviceProfile) }
        try c.encodeIfPresent(framework, forKey: .framework)
    }
}

/// A log line the app sent with a report (`AppLogLine`).
struct AppLogLine: Equatable, Sendable, Codable {
    enum Level: String, Codable, Sendable { case debug, info, warning, error }
    var level: Level
    var message: String
    var timestamp: String
}

/// A screen visited or a tap (`ReproStep`). The SDK sends `navigate` for
/// screens and `click` for taps.
struct ReproStep: Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case click, navigate, input, scroll, keypress }
    var type: Kind
    var description: String
    var target: String?
    var url: String
    var timestamp: String
}

extension ReproStep: Codable {
    enum CodingKeys: String, CodingKey {
        case type, description, target, url, timestamp
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encode(description, forKey: .description)
        try c.encodeIfPresent(target, forKey: .target) // optional key: omitted when nil
        try c.encode(url, forKey: .url)
        try c.encode(timestamp, forKey: .timestamp)
    }
}

/// A network call's metadata (`NetworkRequest`). `status` and
/// `error_message` are always present (null when absent). `request_body`
/// and `response_body` (redacted, at most 4,096 characters) are sent only
/// when the project turns `network_bodies` on; otherwise they're left out.
struct NetworkRequest: Equatable, Sendable {
    /// The contract takes bodies (when the project's `network_bodies` is on).
    static let bodiesOnTheWire = true

    var url: String
    var method: String
    var status: Int?
    var durationMs: Int
    var ok: Bool
    var errorMessage: String?
    var timestamp: String
    var requestBody: String?
    var responseBody: String?
}

extension NetworkRequest: Codable {
    enum CodingKeys: String, CodingKey {
        case url, method, status
        case durationMs = "duration_ms"
        case ok
        case errorMessage = "error_message"
        case timestamp
        case requestBody = "request_body"
        case responseBody = "response_body"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encode(method, forKey: .method)
        try c.encode(status, forKey: .status)
        try c.encode(durationMs, forKey: .durationMs)
        try c.encode(ok, forKey: .ok)
        try c.encode(errorMessage, forKey: .errorMessage)
        try c.encode(timestamp, forKey: .timestamp)
        try c.encodeIfPresent(requestBody, forKey: .requestBody) // optional keys: left out when nil
        try c.encodeIfPresent(responseBody, forKey: .responseBody)
    }
}

/// The `data` part of `POST /api/app/reports` (`AppReportInput`). Optional
/// keys are left out when there's nothing to send.
struct AppReportInput: Sendable {
    enum Severity: String, Codable, Sendable { case critical, major, minor, trivial }

    var comment: String
    var severity: Severity?
    var screenName: String
    var screenTitle: String?
    var authorName: String?
    var authorEmail: String?
    var guestToken: String?
    var appContext: AppContext
    var screenTrail: [ReproStep]?
    var networkLog: [NetworkRequest]?
    var appLogs: [AppLogLine]?
    var recordingSeconds: Double?
    var voiceSeconds: Double?
}

extension AppReportInput: Codable {
    enum CodingKeys: String, CodingKey {
        case comment, severity
        case screenName = "screen_name"
        case screenTitle = "screen_title"
        case authorName = "author_name"
        case authorEmail = "author_email"
        case guestToken = "guest_token"
        case appContext = "app_context"
        case screenTrail = "screen_trail"
        case networkLog = "network_log"
        case appLogs = "app_logs"
        case recordingSeconds = "recording_seconds"
        case voiceSeconds = "voice_seconds"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(comment, forKey: .comment)
        try c.encodeIfPresent(severity, forKey: .severity)
        try c.encode(screenName, forKey: .screenName)
        try c.encodeIfPresent(screenTitle, forKey: .screenTitle)
        try c.encodeIfPresent(authorName, forKey: .authorName)
        try c.encodeIfPresent(authorEmail, forKey: .authorEmail)
        try c.encodeIfPresent(guestToken, forKey: .guestToken)
        try c.encode(appContext, forKey: .appContext)
        try c.encodeIfPresent(screenTrail, forKey: .screenTrail)
        try c.encodeIfPresent(networkLog, forKey: .networkLog)
        try c.encodeIfPresent(appLogs, forKey: .appLogs)
        try c.encodeIfPresent(recordingSeconds, forKey: .recordingSeconds)
        try c.encodeIfPresent(voiceSeconds, forKey: .voiceSeconds)
    }
}

/// `201` from `POST /api/app/reports` (`AppReportCreated`).
struct AppReportCreated: Equatable, Sendable, Decodable {
    var id: String
    var publicNumber: Int
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case publicNumber = "public_number"
        case createdAt = "created_at"
    }
}

/// `{ error, code?, issues? }`, the body of a refused request.
struct APIErrorBody: Decodable, Sendable {
    var code: String?
    var message: String?

    enum CodingKeys: String, CodingKey { case error, code, issues }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = (try? c.decodeIfPresent(String.self, forKey: .code)) ?? nil
        message = (try? c.decodeIfPresent(String.self, forKey: .error)) ?? nil
    }
}

// MARK: - Encoding

enum WireJSON {
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    static func decoder() -> JSONDecoder { JSONDecoder() }
}

/// `appScreenUrl(bundleId, screenName)` from app.ts: the screen name split on
/// `›`, each part trimmed and percent-encoded as `encodeURIComponent` does,
/// empty parts dropped.
func appScreenURL(bundleId: String, screenName: String) -> String {
    let path = screenName
        .components(separatedBy: "›")
        .map { encodeURIComponent($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        .filter { !$0.isEmpty }
        .joined(separator: "/")
    return "ios-app://\(bundleId)/\(path)"
}

/// JavaScript's `encodeURIComponent`: everything but `A–Z a–z 0–9 - _ . ! ~ * ' ( )`
/// is percent-encoded as UTF-8.
func encodeURIComponent(_ s: String) -> String {
    var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
    allowed.insert(charactersIn: "-_.!~*'()")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
}
