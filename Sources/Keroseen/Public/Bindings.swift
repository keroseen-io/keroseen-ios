import UIKit

// What keroseen's bindings for cross-platform frameworks (React Native and
// Flutter: docs/mobile-frameworks.md in the keroseen repo) need from the SDK,
// and an app never does. It's SPI, in the `KeroseenBindings` group, so an
// app's `import Keroseen` doesn't see it:
//
// - a binding that depends on this package (Swift Package Manager) writes
//   `@_spi(KeroseenBindings) import Keroseen`;
// - one whose podspec compiles these sources into its own module (decision 5
//   of the plan) calls it as it calls the rest of the SDK, with no import. It
//   can reach the SDK's internals too: this file is still its only contract.
//
// Like the rest of `Keroseen`, these are main-actor-only (a React Native
// module's methods, which run on its own queue, hop to the main actor first),
// except `recordNetworkCall`, which is called from any thread.
//
// A binding starts the SDK with
// `Keroseen.start(projectKey:options:framework:frameworkVersion:bindingVersion:)`
// instead of `start(projectKey:options:)`, and so:
// - says who it is: `X-Keroseen-SDK` carries its name and version after the
//   SDK's (`ios/0.1.0 react-native/1.0.0`), and each report carries the
//   framework and its version in `app_context.framework`, when the API's
//   config lists `framework` in `accepts`;
// - names the screens: the SDK never takes a screen's name from a view
//   controller, since the app is one (the framework's), so a report is about
//   the screen the binding last named with `Keroseen.trackScreen(_:title:)`
//   (React Navigation's route, Flutter's), or "Unnamed screen" before it has
//   named one.
// A framework that draws its own canvas (Flutter) also registers a capture
// hook (`setCaptureHook(_:)`), which takes the screenshots. A binding whose
// framework makes network calls outside `URLSession` (React Native's `fetch`)
// records them with `recordNetworkCall(...)`.
//
// A native app passes no binding, and sends exactly what it did before:
// `X-Keroseen-SDK: ios/<version>` and no `framework`.

extension Keroseen {
    /// Starts keroseen for a binding: as `start(projectKey:options:)`, which
    /// an app calls, plus who the binding is. Call it once, before any other
    /// call; the first `start` wins, whichever it is.
    ///
    /// - Parameters:
    ///   - framework: `react_native` (React Native, Expo included) or
    ///     `flutter`: the names the API takes in `app_context.framework.name`
    ///     (`APP_FRAMEWORKS`) that a binding over this SDK is for. Capacitor
    ///     and Cordova apps use keroseen's web widget in their web view, which
    ///     names them itself. Any other name leaves keroseen off.
    ///   - frameworkVersion: the framework's version as it gives it at run
    ///     time ("0.88.1"), or nil: sent as `app_context.framework.version`,
    ///     or as null if it's empty or over the API's 32 characters.
    ///   - bindingVersion: the binding's own version ("1.0.0"), sent in
    ///     `X-Keroseen-SDK` after the SDK's (`ios/0.1.0 react-native/1.0.0`).
    ///     A header's characters: visible ASCII, no spaces.
    @_spi(KeroseenBindings)
    public static func start(projectKey: String, options: Options = Options(), framework: String, frameworkVersion: String?, bindingVersion: String) {
        guard framework == "react_native" || framework == "flutter" else {
            DebugLog.info("Keroseen.start() was given a framework keroseen doesn't know (\(framework)); keroseen is off.")
            waitingCaptureHook = nil
            return
        }
        let hook = waitingCaptureHook
        guard let engine = begin(projectKey: projectKey, options: options) else { return }
        engine.bind(BindingInfo(framework: framework, frameworkVersion: frameworkVersion, version: bindingVersion), captureHook: hook)
        engine.start()
    }

    // MARK: The capture hook

    /// What the SDK asks a capture hook for: the screen, masked by these rules.
    @_spi(KeroseenBindings)
    public struct CaptureRequest: Sendable {
        /// The key window the SDK would draw, in points: the image's size.
        public let size: CGSize
        /// The image's scale: the screen's, at most 2 (the API's cap).
        public let scale: CGFloat
        /// Mask every text input: the project's `mask_text_inputs`, or the
        /// app's `alwaysMaskTextInputs`. Password, one-time-code and card
        /// fields are masked whatever this says.
        public let maskTextInputs: Bool
        /// Mask web views whole (the app's `maskWebViews`).
        public let maskWebViews: Bool
        /// Mask camera previews, video calls and GPU drawing whole, unless the
        /// app shows that view's content (the app's `maskMedia`). Not video
        /// players, which are `maskVideo`'s. Where a hook can't tell a video
        /// player from a camera or a call (one Flutter `Texture` is like
        /// another), it masks it if either is set, so `maskVideo` alone can't
        /// show one.
        public let maskMedia: Bool
        /// Mask video players whole, in the same way (the app's `maskVideo`,
        /// off by default).
        public let maskVideo: Bool
    }

    /// A capture hook's answer, the screen with its masks already painted in:
    /// - `image`: the request's size in points (within a point), at no more
    ///   than its scale. An image made from bytes needs `UIImage(data:scale:)`
    ///   with the request's scale, or its size is in pixels and it's refused.
    ///   Masks are painted `#8E8E93`, as the SDK paints them.
    /// - `masks`: every masked region, in the image's points. The SDK paints
    ///   them again over the image, so a mask listed here is grey even if it
    ///   wasn't painted.
    /// A tuple, not a struct, for the SDK's size; an Objective-C face (for
    /// .NET MAUI, later) will need its own type for this.
    @_spi(KeroseenBindings)
    public typealias CapturedScreen = (image: UIImage, masks: [CGRect])

    /// Draws and masks the screen in the framework, for a framework that
    /// draws its own canvas (Flutter), which the SDK's own capture can only
    /// grey whole. The SDK calls it on the main actor, for each screenshot
    /// (the report sheet's and `report(...)`'s), instead of drawing the
    /// window; again before an earlier call has answered if two silent
    /// reports overlap.
    ///
    /// Answer nil, or throw, when the screen can't be drawn and masked
    /// safely: never a partly masked image. If the hook throws, answers nil,
    /// an image that isn't the request's size or a mask that isn't a finite
    /// rectangle, or hasn't answered within `captureHookTimeout`, the
    /// screenshot is grey, as one the SDK can't mask safely is: the SDK never
    /// draws the window itself instead. An answer after the timeout is
    /// dropped. The hook's task is cancelled then: a hook that
    /// waits on a channel should end on cancellation
    /// (`withTaskCancellationHandler`), or each unanswered call keeps a
    /// suspended task.
    ///
    /// While a hook is registered the report sheet offers no screen
    /// recording: the recorder draws the window itself four times a second,
    /// and would draw the framework's canvas grey. `showMaskPreview()` still
    /// outlines what the SDK's own scan masks.
    @_spi(KeroseenBindings)
    public typealias CaptureHook = @MainActor (CaptureRequest) async throws -> CapturedScreen?

    /// How long the SDK waits for a capture hook: half a second, the plan's
    /// deadline for a capture in Dart.
    @_spi(KeroseenBindings)
    public nonisolated static let captureHookTimeout: TimeInterval = 0.5

    /// Registers the capture hook, or removes it with nil: before `start`
    /// (it's used only if a binding's `start` is the one that runs), or after
    /// it. A later call replaces an earlier one.
    @_spi(KeroseenBindings)
    public static func setCaptureHook(_ hook: CaptureHook?) {
        if let engine = Engine.shared { engine.captureHook = hook } else { waitingCaptureHook = hook }
    }

    /// A hook registered before `start`, handed to the engine a binding's
    /// `start` makes.
    static var waitingCaptureHook: CaptureHook?

    // MARK: Network calls

    /// A request's or response's body, as a binding saw it: its bytes (a
    /// string's UTF-8), its `Content-Type`, and whether it's whole (false if
    /// the binding cut it short). A tuple, as `CapturedScreen`, for the SDK's
    /// size.
    @_spi(KeroseenBindings)
    public typealias NetworkBody = (data: Data, contentType: String?, complete: Bool)

    /// Records a network call the framework made outside `URLSession` (React
    /// Native's `fetch` and `XMLHttpRequest`, Dart's `HttpClient`), for
    /// reports, as `instrument(_:)`'s helper records a `URLSession` call (and
    /// as keroseen-android's `Keroseen.recordNetworkCall`). From any thread,
    /// before or after `start`.
    ///
    /// It keeps what the helper keeps: the method, the address without its
    /// query string, fragment, user name, password or `;` path parameters
    /// (http and https only; others are left out, as the helper steps aside
    /// for them), the status and the time. Headers never. Bodies only while
    /// the project turns `network_bodies` on and the app allows them
    /// (`network.allowBodies`), redacted as the helper redacts its: text
    /// only, values under sensitive keys replaced, and none over
    /// `network.maxBodyBytes` or cut short. Nothing while keroseen is off for
    /// the project (paused, switched off, or its key refused).
    ///
    /// Until the project's settings are known (its answer, now or saved; a
    /// failed first ask with nothing saved leaves them unknown), calls are
    /// kept without their bodies, the most recent `network.maxCalls` (50
    /// before `start`); a report made meanwhile carries them, as it does the
    /// helper's. If the first answer says keroseen is off for the project,
    /// they're dropped, with any the helper kept meanwhile. So a React Native
    /// app's first calls, made while the settings are fetched, aren't lost.
    /// (keroseen-android keeps none from before its settings arrive.)
    ///
    /// - Parameters:
    ///   - method: `GET`, `POST` and so on (upper-cased); empty is `GET`.
    ///   - url: the address as called, encoded: a `/` in a password breaks
    ///     any parser.
    ///   - status: the response's status, or nil if there was none. Anything
    ///     outside 100 to 599 is none, 0 too (keroseen-android keeps 0 to
    ///     999). A call with an `error` keeps no status, as the helper's
    ///     (keroseen-android keeps both).
    ///   - durationMs: from its start to its end, in milliseconds, as
    ///     JavaScript, Dart and Android time them.
    ///   - startedAt: when it started. One more than a day before or after now
    ///     (a time in the wrong units) is taken as now.
    ///   - error: why it failed ("Network request failed", "Timed out"), or
    ///     nil. Kept on one line, without query strings, user names and
    ///     passwords or email addresses, at most 1,000 characters.
    ///   - requestBody: the request's body, if the binding has it.
    ///   - responseBody: the response's body, if the binding has it.
    @_spi(KeroseenBindings)
    public nonisolated static func recordNetworkCall(method: String, url: String, status: Int?, durationMs: Double, startedAt: Date,
                                                     error: String? = nil, requestBody: NetworkBody? = nil, responseBody: NetworkBody? = nil) {
        let log = NetworkLog.shared
        let settings = log.settings
        guard settings.recording || !settings.known, let address = NetworkRedaction.bindingURL(url) else { return }
        var failure: String?
        if let error { failure = NetworkRedaction.errorText(error) }
        let code = failure == nil && (100...599).contains(status ?? 0) ? status : nil
        let ms = durationMs.rounded()
        let verb = method.uppercased()
        var started = startedAt
        if !(abs(started.timeIntervalSinceNow) < 86_400) {
            DebugLog.once("binding-call-start", "Keroseen.recordNetworkCall was given a start time more than a day before or after now, so it's timed from now. Is it in the wrong units?")
            started = Date()
        }
        var entry = NetworkRequest(url: address, method: verb.isEmpty ? "GET" : verb, status: code,
                                   durationMs: ms.isFinite ? Int(min(max(ms, 0), 1e12)) : 0, ok: (200...299).contains(code ?? 0),
                                   errorMessage: failure, timestamp: ISOTime.string(started))
        // None before the settings are known, as a URLSession call that started then.
        if settings.known, settings.bodies {
            entry.requestBody = NetworkRedaction.body(requestBody, cap: settings.maxBodyBytes)
            entry.responseBody = NetworkRedaction.body(responseBody, cap: settings.maxBodyBytes)
        }
        log.record(entry)
    }
}

/// Who a binding is, as `start` was told (Bindings.swift).
struct BindingInfo {
    /// `react_native` or `flutter`.
    var framework: String
    var frameworkVersion: String?
    var version: String

    /// `app_context.framework`: `{ name, version }`, version null when
    /// unknown, empty or over the API's 32 characters.
    var wire: [String: String?] {
        ["name": framework, "version": frameworkVersion.flatMap { $0.isEmpty || $0.utf16.count > 32 ? nil : $0 }]
    }

    /// `X-Keroseen-SDK`: the SDK's, then the binding's (`react-native/1.0.0`).
    var header: String {
        SDKInfo.headerValue + (framework == "flutter" ? " flutter/" : " react-native/") + version
    }
}

/// Calls a capture hook, then `done` once, on the main actor: with its
/// answer, or with nil if it threw, answered nil or ran out of time,
/// whichever comes first. The hook can't hold the caller past the timeout,
/// even if it never returns; its task is cancelled then.
enum CaptureHookCall {
    @MainActor
    static func run(_ hook: @escaping Keroseen.CaptureHook, _ request: Keroseen.CaptureRequest, timeout: TimeInterval,
                    _ done: @escaping @MainActor (Keroseen.CapturedScreen?) -> Void) {
        let answer = FirstAnswer(done)
        let call = Task { @MainActor in answer.give(try? await hook(request)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            MainActor.assumeIsolated {
                call.cancel()
                answer.give(nil)
            }
        }
    }
}

/// Passes on the first answer it's given, and drops the rest.
@MainActor
private final class FirstAnswer {
    private var done: (@MainActor (Keroseen.CapturedScreen?) -> Void)?

    init(_ done: @escaping @MainActor (Keroseen.CapturedScreen?) -> Void) { self.done = done }

    func give(_ screen: Keroseen.CapturedScreen?) {
        let first = done
        done = nil
        first?(screen)
    }
}
