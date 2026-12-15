import UIKit

/// keroseen for iOS: shake to report, with a masked screenshot, markup, a
/// note or a voice note, an optional masked screen recording, and the
/// device, screens, taps, network calls and logs, sent to your keroseen
/// project's board.
///
/// ```swift
/// import Keroseen
///
/// @main
/// struct MyApp: App {
///     init() { Keroseen.start(projectKey: "YOUR_PROJECT_KEY") }
///     var body: some Scene { WindowGroup { ContentView() } }
/// }
/// ```
@MainActor
public enum Keroseen {
    /// The SDK's version.
    public nonisolated static let sdkVersion = SDKInfo.version

    // MARK: Start

    /// Starts keroseen. Call it once, as early as you like (`App.init()` or
    /// `application(_:didFinishLaunchingWithOptions:)`): it only registers a
    /// few observers on the main thread and does everything else (disk,
    /// queue, the project's settings) on a utility queue.
    ///
    /// - Parameters:
    ///   - projectKey: The project key from Settings › iOS app in keroseen.
    ///     It's public (it ships in your app); reports are accepted only from
    ///     the bundle IDs the project allows.
    ///   - options: Typed options. The defaults suit most apps.
    public static func start(projectKey: String, options: Options = Options()) {
        begin(projectKey: projectKey, options: options)?.start()
    }

    /// The engine for `start`, an app's or a binding's (Bindings.swift), not
    /// started yet: nil if one has already started, or the key is blank.
    static func begin(projectKey: String, options: Options) -> Engine? {
        // A hook registered before start is a binding's: only its start uses it.
        waitingCaptureHook = nil
        guard Engine.shared == nil else {
            DebugLog.info("Keroseen.start() was called more than once; the first call wins.")
            return nil
        }
        let key = projectKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            DebugLog.info("Keroseen.start() needs a project key; keroseen is off.")
            return nil
        }
        let engine = Engine(projectKey: key, options: options)
        Engine.shared = engine
        return engine
    }

    /// True once `start()` has run and the project is on.
    public static var isEnabled: Bool { Engine.shared?.settings.active ?? false }

    /// Room the floating button keeps clear, beyond the safe area and any tab
    /// bar or toolbar it finds: for your own floating bar, its height above
    /// the safe area as `bottom`. It starts as
    /// `options.triggers.floatingButtonInsets`; change it when your bar comes
    /// or goes. Negative sides count as 0, and the button stays on screen
    /// however large they are. Before `start()` it's `.zero` and setting it
    /// does nothing.
    public static var floatingButtonInsets: UIEdgeInsets {
        get { Engine.shared?.buttonInsets ?? .zero }
        set { Engine.shared?.setButtonInsets(newValue) }
    }

    // MARK: Reporting

    /// Opens the report sheet, for your app's own Help menu or button.
    public static func showReporter() {
        guard let engine = Engine.shared else {
            DebugLog.info("Keroseen.showReporter() was called before Keroseen.start().")
            return
        }
        engine.beginReport(.showReporter)
    }

    /// Sends a report without showing anything: a masked screenshot of the
    /// screen now, your comment, and the usual context (never free disk
    /// space, which only goes in a report the reporter has checked). It goes
    /// without the person choosing to, at your app's instruction. On the
    /// main actor, like the rest of `Keroseen` but `log`, `identify` and
    /// `instrument`, since it draws the screen:
    /// `Task { @MainActor in Keroseen.report("Sync failed") }` from elsewhere.
    ///
    /// - Returns: The report's id (also its `Idempotency-Key`), or nil if
    ///   keroseen isn't running. Follow it with `onReportEvent`.
    @discardableResult
    public static func report(_ comment: String, severity: Severity? = nil, screenName: String? = nil, attachments: [Attachment] = []) -> UUID? {
        Engine.shared?.silentReport(comment: comment, severity: severity.flatMap { AppReportInput.Severity(rawValue: $0.rawValue) },
                                    screenName: screenName, attachments: attachments)
    }

    public enum Severity: String, Sendable {
        case critical, major, minor, trivial
    }

    /// A file sent with a silent report (up to 5, 10 MB each). keroseen
    /// takes images, MP4/MOV/WebM video, PDF and ZIP.
    public struct Attachment: Sendable {
        public var data: Data
        public var filename: String
        public var mimeType: String

        public init(data: Data, filename: String, mimeType: String) {
            self.data = data
            self.filename = filename
            self.mimeType = mimeType
        }
    }

    // MARK: Identity

    /// Ties the reporter's reports to them (a team member or a portal
    /// client, who can then follow their reports in the portal). Reports are
    /// anonymous until you call it. Kept in memory only, so call it after
    /// each launch once the user has signed in; pass nil to forget them.
    public nonisolated static func identify(email: String?, name: String? = nil) {
        IdentityStore.shared.set(email: email, name: name)
    }

    // MARK: Logs

    public enum LogLevel: String, Sendable {
        case debug, info, warning, error
    }

    /// Adds a line to the log sent with reports (the last 200 are kept,
    /// across relaunches). Safe from any thread; it never blocks.
    public nonisolated static func log(_ message: String, level: LogLevel = .info) {
        LogBuffer.shared.append(message, level: AppLogLine.Level(rawValue: level.rawValue) ?? .info)
    }

    // MARK: Screens

    /// Records that a screen was shown (UIKit; in SwiftUI use
    /// `.keroseenScreen(_:)`). Name screens as people say them, with `›`
    /// between levels: "Checkout › Payment".
    public static func trackScreen(_ name: String, title: String? = nil) {
        Engine.shared?.trail.track(name, title: title)
    }

    static func screenAppeared(_ id: UUID, name: String, title: String?) {
        Engine.shared?.trail.swiftUIAppeared(id, name: name, title: title)
    }

    static func screenDisappeared(_ id: UUID) {
        Engine.shared?.trail.swiftUIDisappeared(id)
    }

    // MARK: Network

    /// Records the method, address (without its query string), status and
    /// timing of every request made through sessions with this
    /// configuration. Headers are never recorded; bodies only if the project
    /// turns them on. Call it before creating the session:
    ///
    /// ```swift
    /// let config = URLSessionConfiguration.default
    /// Keroseen.instrument(config)
    /// let session = URLSession(configuration: config)
    /// ```
    ///
    /// Call it after setting the configuration's other properties
    /// (`httpAdditionalHeaders` included): requests are forwarded with the
    /// configuration as it was at this call. Calls through an instrumented
    /// session always pass through the helper; they're recorded only while
    /// keroseen is on. Background configurations can't be instrumented (URL
    /// loading doesn't use protocol classes for them).
    public nonisolated static func instrument(_ configuration: URLSessionConfiguration) {
        guard configuration.identifier == nil else {
            DebugLog.info("Keroseen.instrument(_:) skipped a background configuration: background sessions don't use protocol classes.")
            return
        }
        var classes = configuration.protocolClasses ?? []
        guard !classes.contains(where: { $0 == KeroseenURLProtocol.self }),
              let token = ForwardingSessions.shared.register(configuration) else { return }
        classes.insert(KeroseenURLProtocol.self, at: 0)
        configuration.protocolClasses = classes
        var headers = configuration.httpAdditionalHeaders ?? [:]
        headers[KeroseenURLProtocol.tokenHeader] = token
        configuration.httpAdditionalHeaders = headers
    }

    // MARK: Callbacks

    /// The report sheet opened.
    public static var onOpen: ((KeroseenTrigger) -> Void)?
    /// The report sheet closed; `sent` is false if the reporter cancelled.
    public static var onDismiss: ((_ sent: Bool) -> Void)?
    /// A report was queued (the reporter tapped Send, or `report(...)`).
    public static var onSubmit: ((UUID) -> Void)?
    /// What happened to a queued report: sending, sent, retrying, dropped.
    public static var onReportEvent: ((KeroseenReportEvent) -> Void)?

    // MARK: Debugging

    /// Outlines, for three seconds, what a screenshot of this screen would
    /// mask. For checking your private markers while you build.
    public static func showMaskPreview() {
        guard let engine = Engine.shared, let window = ScreenCapture.hostKeyWindow() else { return }
        let result = MaskScanner.scan(window, rules: engine.maskRules, extraRegions: PrivateRegions.shared.all)
        engine.overlay(for: window.windowScene)?.showMaskPreview(result.failClosed ? [window.bounds] : result.rects)
    }
}
