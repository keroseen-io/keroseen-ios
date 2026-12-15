import UIKit

extension Keroseen {
    /// How the SDK behaves in this app. Every field has a default, so
    /// `Keroseen.start(projectKey:)` alone is a complete setup.
    ///
    /// **Who decides what's on.** Triggers and capture paths are switched on
    /// and off for the whole project in keroseen (Settings › iOS app), without
    /// an app release. These options can only make the SDK do *less*: turn a
    /// trigger or capture path off, or mask *more*. They can never turn on
    /// something the project has off.
    public struct Options: Sendable {
        /// keroseen's API. Override it for staging or a local API
        /// (`http://localhost:8787`).
        public var apiBase: URL
        /// The colour of the report sheet's main buttons, the SDK's banners
        /// and the floating button's icon; set it to your app's accent.
        /// Without it, the sheet and banners are keroseen blue (`#2f7bff`)
        /// and the floating button takes your window's `tintColor`. The
        /// `.branded` floating button takes Settings › Branding's instead.
        public var accentColor: UIColor?
        public var triggers: Triggers
        public var privacy: Privacy
        public var network: Network
        public var queue: Queue
        public var features: Features
        /// Prints what the SDK is doing to the console, in debug builds only.
        public var debugLogging: Bool

        public init(apiBase: URL = URL(string: "https://api.keroseen.io")!,
                    accentColor: UIColor? = nil,
                    triggers: Triggers = Triggers(),
                    privacy: Privacy = Privacy(),
                    network: Network = Network(),
                    queue: Queue = Queue(),
                    features: Features = Features(),
                    debugLogging: Bool = true) {
            self.apiBase = apiBase
            self.accentColor = accentColor
            self.triggers = triggers
            self.privacy = privacy
            self.network = network
            self.queue = queue
            self.features = features
            self.debugLogging = debugLogging
        }
    }

    /// The ways a reporter can open the report sheet. `showReporter()` always
    /// works (unless the project is off).
    public struct Triggers: Sendable {
        /// Shake the phone. Set to `false` if your app uses shake itself.
        public var shake: Bool
        /// How hard a shake has to be.
        public var shakeSensitivity: ShakeSensitivity
        /// The floating button's style, shown when the project turns the
        /// button on: `.compact` (the default), `.edge`, `.branded`, or
        /// `.off`, for an app that puts `KeroseenReportButton` in its own bar.
        public var floatingButton: FloatingButton
        /// Room the floating button keeps clear, beyond the safe area and any
        /// tab bar or toolbar it finds: for your own floating bar, its height
        /// above the safe area as `bottom`. Change it later with
        /// `Keroseen.floatingButtonInsets`.
        public var floatingButtonInsets: UIEdgeInsets
        /// Taking a screenshot offers to report it. Debug and TestFlight
        /// builds only, whatever this says.
        public var screenshot: Bool
        /// A one-time tip ("Shake your phone to report a problem") the first
        /// time a trigger is active.
        public var firstRunTip: Bool

        public init(shake: Bool = true, shakeSensitivity: ShakeSensitivity = .normal, floatingButton: FloatingButton = .compact,
                    floatingButtonInsets: UIEdgeInsets = .zero, screenshot: Bool = true, firstRunTip: Bool = true) {
            self.shake = shake
            self.shakeSensitivity = shakeSensitivity
            self.floatingButton = floatingButton
            self.floatingButtonInsets = floatingButtonInsets
            self.screenshot = screenshot
            self.firstRunTip = firstRunTip
        }

        /// From before the button's styles, when `floatingButton` was on or off.
        @available(*, deprecated, message: "Pass a style: floatingButton: .compact (was true), .off (was false), .edge or .branded.")
        public init(shake: Bool = true, shakeSensitivity: ShakeSensitivity = .normal, floatingButton: Bool, screenshot: Bool = true, firstRunTip: Bool = true) {
            self.init(shake: shake, shakeSensitivity: shakeSensitivity, floatingButton: floatingButton ? .compact : .off,
                      screenshot: screenshot, firstRunTip: firstRunTip)
        }
    }

    /// How the floating button looks, or `.off`. The project still decides
    /// whether there is one (Settings › iOS app).
    public enum FloatingButton: Sendable, Equatable, ExpressibleByBooleanLiteral {
        /// A small frosted-glass button with the icon chosen in Settings ›
        /// Branding, in your app's accent colour (`accentColor`, else your
        /// window's `tintColor`). It sits above your tab bar or toolbar and
        /// fades while content scrolls.
        case compact
        /// A small tab on the side of the screen, out of the way of content.
        /// Drag it up or down, or to the other side; tap it to report.
        case edge
        /// The look set in Settings › Branding in keroseen: the website
        /// widget's colour, size and icon.
        case branded
        /// No floating button: for an app that puts `KeroseenReportButton`
        /// in its own bar or menu, or relies on shake.
        case off

        /// `true` was the floating button, now `.compact`; `false` is `.off`.
        @available(*, deprecated, message: "Use .compact (was true), .off (was false), .edge or .branded.")
        public init(booleanLiteral value: Bool) { self = value ? .compact : .off }
    }

    public enum ShakeSensitivity: Sendable {
        /// A firm shake (fewer accidental reports).
        case low
        case normal
        /// A gentle shake.
        case high
    }

    /// What's masked and what context is collected. Secure, one-time-code
    /// and card fields are always masked; nothing here can unmask them.
    public struct Privacy: Sendable {
        /// Mask every text input even if the project's setting allows them
        /// (the project masks them by default).
        public var alwaysMaskTextInputs: Bool
        /// Mask web views (`WKWebView`) whole, since the SDK can't see which
        /// of their fields are private. On by default.
        public var maskWebViews: Bool
        /// Mask camera previews (`AVCaptureVideoPreviewLayer`) and views drawn
        /// with Metal, OpenGL or `AVSampleBufferDisplayLayer` (games, maps,
        /// AR, most video calls) whole, since the SDK can't tell what's in
        /// their frames. On by default. Off shows every one in the app, camera
        /// previews included. To show one view's content, set `keroseenShowContent` on
        /// its UIKit view rather than turning this off (in SwiftUI, on an
        /// `MKMapView` in a representable). Video players are `maskVideo`'s.
        public var maskMedia: Bool
        /// Mask video players (`AVPlayerLayer`: your own,
        /// `AVPlayerViewController`'s and SwiftUI's `VideoPlayer`'s) whole.
        /// Off by default: what a player plays is shown, like the rest of the
        /// screen, a live stream included. Whatever `maskMedia` says: each covers its own layers. Mark
        /// one video that could hold personal data private instead
        /// (`keroseenPrivate`).
        public var maskVideo: Bool
        /// Record taps (time, position and accessibility label; never text).
        public var recordTaps: Bool
        /// Record the top view controller as a screen when the reporter taps
        /// (UIKit). SwiftUI screens use `.keroseenScreen(_:)`.
        public var trackScreensAutomatically: Bool

        public init(alwaysMaskTextInputs: Bool = false, maskWebViews: Bool = true, maskMedia: Bool = true, maskVideo: Bool = false,
                    recordTaps: Bool = true, trackScreensAutomatically: Bool = true) {
            self.alwaysMaskTextInputs = alwaysMaskTextInputs
            self.maskWebViews = maskWebViews
            self.maskMedia = maskMedia
            self.maskVideo = maskVideo
            self.recordTaps = recordTaps
            self.trackScreensAutomatically = trackScreensAutomatically
        }
    }

    /// The `URLSession` helper (`Keroseen.instrument(_:)`).
    public struct Network: Sendable {
        /// Allow request and response bodies when the project turns them on.
        public var allowBodies: Bool
        /// The most of each body kept, in bytes (the API keeps up to 4,096
        /// characters of each).
        public var maxBodyBytes: Int
        /// Calls kept for a report (the most recent).
        public var maxCalls: Int

        public init(allowBodies: Bool = true, maxBodyBytes: Int = 4096, maxCalls: Int = 50) {
            self.allowBodies = allowBodies
            self.maxBodyBytes = max(0, min(maxBodyBytes, 4096))
            self.maxCalls = max(1, min(maxCalls, 200))
        }
    }

    /// The offline queue.
    public struct Queue: Sendable {
        /// Send only on Wi-Fi or wired networks (not cellular or a personal hotspot).
        public var wifiOnly: Bool
        /// The most reports kept waiting; the oldest goes first.
        public var maxReports: Int
        /// The most bytes kept waiting.
        public var maxBytes: Int
        /// How long a report waits before it's given up.
        public var maxAge: TimeInterval

        public init(wifiOnly: Bool = false, maxReports: Int = 20, maxBytes: Int = 150 * 1024 * 1024, maxAge: TimeInterval = 7 * 24 * 60 * 60) {
            self.wifiOnly = wifiOnly
            self.maxReports = max(1, maxReports)
            self.maxBytes = max(1024 * 1024, maxBytes)
            self.maxAge = max(60 * 60, maxAge)
        }
    }

    /// Optional parts of the report sheet.
    public struct Features: Sendable {
        /// Voice notes, when the project allows them and your Info.plist has
        /// `NSMicrophoneUsageDescription`.
        public var voiceNotes: Bool
        /// The in-app, masked screen recorder.
        public var screenRecording: Bool
        /// Free memory and heat (iOS's thermal state) over the last minute,
        /// read every five seconds, with each report the reporter leaves
        /// "Device and app" on for. Battery and Low Power Mode are read once,
        /// when the report is made, whatever this says. Sent only to an API
        /// that takes it (`accepts` in the project's settings).
        public var deviceProfile: Bool

        public init(voiceNotes: Bool = true, screenRecording: Bool = true, deviceProfile: Bool = true) {
            self.voiceNotes = voiceNotes
            self.screenRecording = screenRecording
            self.deviceProfile = deviceProfile
        }
    }
}

/// The local options and the project's remote config, resolved.
struct EffectiveSettings: Equatable, Sendable {
    var active: Bool
    var shake: Bool
    var shakeSensitivity: Keroseen.ShakeSensitivity
    var floatingButton: Bool
    var screenshotTrigger: Bool
    var firstRunTip: Bool
    var voiceNotes: Bool
    var screenRecording: Bool
    var maskTextInputs: Bool
    var maskWebViews: Bool
    var maskMedia: Bool
    var maskVideo: Bool
    var recordTaps: Bool
    var trackScreens: Bool
    var networkBodies: Bool
    var maxRecordingSeconds: Int
    var maxUploadBytes: Int
    var projectName: String
    var keroiqEnabled: Bool
    /// keroseen transcribes this app's voice notes (`voice_transcription`): only
    /// then does the check step say a voice note is turned into text.
    var voiceTranscription: Bool
    var buttonStyle: AppButtonStyle
    /// The rolling device profile runs and goes with reports: the project is
    /// on, the app allows it, and the API takes it (`accepts`).
    var deviceProfile: Bool
    /// A binding's `app_context.framework` goes with reports: the API takes it.
    var framework: Bool

    /// What screenshots, recording frames, tap labels and the mask preview mask.
    var maskRules: MaskRules { MaskRules(maskTextInputs: maskTextInputs, maskWebViews: maskWebViews, maskMedia: maskMedia, maskVideo: maskVideo) }

    static func resolve(state: ConfigState, options: Keroseen.Options, channel: AppChannel, microphoneDeclared: Bool) -> EffectiveSettings {
        let remote = state.config ?? .fallback
        let on = !state.isQuiet
        let config = remote.config
        let preRelease = channel == .debug || channel == .testflight
        return EffectiveSettings(
            active: on,
            shake: on && config.shake && options.triggers.shake,
            shakeSensitivity: options.triggers.shakeSensitivity,
            floatingButton: on && config.floatingButton && options.triggers.floatingButton != .off,
            screenshotTrigger: on && config.screenshotTrigger && options.triggers.screenshot && preRelease,
            firstRunTip: options.triggers.firstRunTip,
            voiceNotes: on && config.voiceNotes && options.features.voiceNotes && microphoneDeclared,
            screenRecording: on && config.screenRecording && options.features.screenRecording,
            // Either side can turn masking on; it's off only when both allow it.
            maskTextInputs: config.maskTextInputs || options.privacy.alwaysMaskTextInputs,
            maskWebViews: options.privacy.maskWebViews,
            maskMedia: options.privacy.maskMedia,
            maskVideo: options.privacy.maskVideo,
            recordTaps: options.privacy.recordTaps,
            trackScreens: options.privacy.trackScreensAutomatically,
            // Both sides have to allow bodies.
            networkBodies: config.networkBodies && options.network.allowBodies,
            maxRecordingSeconds: min(remote.maxRecordingSeconds, AppRemoteConfig.maxRecordingSecondsCap),
            maxUploadBytes: remote.maxUploadBytes,
            projectName: remote.projectName,
            keroiqEnabled: remote.keroiqEnabled,
            voiceTranscription: remote.voiceTranscription,
            buttonStyle: remote.button,
            deviceProfile: on && options.features.deviceProfile && remote.acceptsDeviceProfile,
            framework: remote.acceptsFramework
        )
    }
}

extension Keroseen.ShakeSensitivity: Equatable {}
