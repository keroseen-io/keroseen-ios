import UIKit

/// Everything the SDK does once `start()` is called. One per launch.
@MainActor
final class Engine {
    static var shared: Engine?

    let projectKey: String
    let options: Keroseen.Options
    let app: AppInfo
    let accent: UIColor
    let trail = ScreenTrail()
    /// `X-Keroseen-SDK`; a binding's names it too (`bind`).
    private(set) var sdkHeader = SDKInfo.headerValue
    /// A binding's `app_context.framework`; nil in a native app.
    private(set) var framework: [String: String?]?
    /// A binding's capture, used for screenshots instead of the SDK's own.
    var captureHook: Keroseen.CaptureHook?
    /// A capture hook is drawing the screen for the report sheet. Triggers
    /// meanwhile are ignored, as while the sheet is open.
    private(set) var capturing = false

    private(set) var ready = false
    private(set) var channel: AppChannel = .unknown
    private(set) var microphoneDeclared = false
    private(set) var configState: ConfigState = .quiet
    /// Quiet because the key or bundle ID was refused (`401`), not paused or off.
    private(set) var refused = false
    private(set) var settings: EffectiveSettings
    private(set) var client: APIClient?
    private(set) var queue: ReportQueue?
    private(set) var paths: SDKPaths?
    private(set) var network = NetworkStatus.unknown
    /// When the settings last came back from the API (nil: not this launch,
    /// and nothing cached). Not private so the app-hosted tests can make
    /// them an hour or a minute old.
    var lastConfigFetch: Date?
    var lastConfigAttempt: Date?
    /// Network and quiet-mode switches reach the queue through one stream,
    /// so they arrive in the order they happened. `network(nil)` leaves the
    /// network as it is and loads again what couldn't be read (FOOTPRINT.md:
    /// cheaper than a case of its own).
    private enum QueueSwitch: Sendable { case network(Bool?), paused(Bool) }
    private var queueSwitches: AsyncStream<QueueSwitch>.Continuation?
    private var cacheFile: ConfigCacheFile?
    private var tipShown = true
    private(set) var recordingConsented = false
    /// Where the reporter left the floating button (per install).
    private(set) var buttonPosition = ButtonPosition()
    /// What the floating button keeps clear (`Keroseen.floatingButtonInsets`).
    private(set) var buttonInsets: UIEdgeInsets

    private let shake = ShakeMonitor()
    private let reachability = Reachability()
    private var overlays: [ObjectIdentifier: OverlayController] = [:]
    private let observedWindows = NSHashTable<UIWindow>.weakObjects()
    private var observers: [NSObjectProtocol] = []
    private var screenshotObserver: NSObjectProtocol?
    private var pendingShow: KeroseenTrigger?
    /// Waiting for a menu the reporter was opened from to close.
    private var waitingForMenu = false
    /// How long to wait for it, at most.
    static var menuWaitLimit: TimeInterval = 0.6
    private var waiters: [UUID: (KeroseenReportEvent) -> Void] = [:]
    lazy var presenter = ReporterPresenter(engine: self)

    init(projectKey: String, options: Keroseen.Options) {
        self.projectKey = projectKey
        self.options = options
        app = AppInfo.current()
        accent = options.accentColor ?? Theme.keroseenBlue
        buttonInsets = options.triggers.floatingButtonInsets
        settings = EffectiveSettings.resolve(state: .quiet, options: options, channel: .unknown, microphoneDeclared: false)
        trail.bundleId = app.bundleId
    }

    /// Started by a binding (Bindings.swift), before `start()`: it says who it
    /// is, names the screens, and may draw the screenshots.
    func bind(_ binding: BindingInfo, captureHook: Keroseen.CaptureHook?) {
        sdkHeader = binding.header
        framework = binding.wire
        trail.namedByBinding = true
        self.captureHook = captureHook
    }

    // MARK: Start

    /// Main thread, at launch: registers a few observers and hands
    /// everything else to a utility queue. No disk, no network here.
    ///
    /// `root` and `session` are for the app-hosted tests (their own folder,
    /// and a session that answers from a mock); the SDK uses the defaults.
    func start(root: URL? = nil, session: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }) {
        DebugLog.setEnabled(options.debugLogging)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] note in
            let scene = note.object as? UIWindowScene
            MainActor.assumeIsolated {
                if let scene { self?.sceneActivated(scene) }
            }
        })
        observers.append(center.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { [weak self] note in
            let scene = note.object as? UIScene
            MainActor.assumeIsolated {
                if let scene { self?.overlays.removeValue(forKey: ObjectIdentifier(scene)) }
            }
        })
        observers.append(center.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            let window = note.object as? UIWindow
            MainActor.assumeIsolated {
                guard let window else { return }
                self?.observeTaps(in: window)
                // A new key window (a new screen, another scene's): its bars may differ.
                if Self.isHostAppWindow(window) { self?.existingOverlay(window)?.refreshPlacement() }
            }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshConfigIfStale() }
        })
        shake.onShake = { [weak self] in self?.beginReport(.shake) }

        let projectKey = projectKey
        let bundleId = app.bundleId
        let sdk = sdkHeader
        let apiBase = options.apiBase
        let limits = ReportQueue.Limits(maxReports: options.queue.maxReports, maxBytes: options.queue.maxBytes, maxAge: options.queue.maxAge)
        Task.detached(priority: .utility) { [weak self] in
            let paths = root.map(SDKPaths.init(root:)) ?? (try? SDKPaths.standard())
            do { try paths?.prepare() } catch { DebugLog.info("Couldn't create the SDK's folder, or leave it out of backups: \(error.localizedDescription)") }
            // No report is open at launch, so any draft media is left from one
            // the app was closed during: it was never sent, so it goes.
            if let drafts = paths?.drafts {
                for file in (try? FileManager.default.contentsOfDirectory(at: drafts, includingPropertiesForKeys: nil)) ?? [] {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            let channel = ChannelDetector.current()
            let microphone = VoiceNoteRecorder.isDeclared()
            let defaults = UserDefaults.standard
            let tipShown = defaults.bool(forKey: Keys.tipShown)
            let consented = defaults.bool(forKey: Keys.recordingConsent)
            let position = defaults.double(forKey: Keys.buttonPosition)
            if let paths { LogBuffer.shared.attach(file: paths.logFile) }
            let client = APIClient(base: apiBase, projectKey: projectKey, bundleId: bundleId, sdk: sdk, configuration: session())
            let cacheFile = paths.map { ConfigCacheFile(url: $0.configCache, projectKey: projectKey, apiBase: apiBase) }
            let cache = cacheFile?.load()
            let (state, shouldFetch) = ConfigRules.initial(cache: cache, now: Date())
            let queue = paths.map { ReportQueue(directory: $0.queue, client: client, limits: limits, background: UIKitBackgroundTasks()) }
            await queue?.load()
            // A refused key is asked about at this launch (ConfigRules), and
            // again when the network or the app comes back if that ask fails.
            // With nothing cached, the defaults stand in until the API answers.
            await self?.becomeReady(paths: paths, channel: channel, microphone: microphone, tipShown: tipShown, consented: consented,
                                    position: position, client: client, queue: queue, cacheFile: cacheFile, state: state,
                                    known: cache != nil, fetchedAt: cache?.refused == true ? nil : cache?.fetchedAt)
            if shouldFetch { await self?.fetchConfig(cache: cache) }
        }
    }

    private enum Keys {
        static let tipShown = "io.keroseen.tipShown"
        static let recordingConsent = "io.keroseen.recordingConsent"
        static let buttonPosition = "io.keroseen.buttonPosition"
    }

    private func becomeReady(paths: SDKPaths?, channel: AppChannel, microphone: Bool, tipShown: Bool, consented: Bool,
                             position: Double, client: APIClient, queue: ReportQueue?, cacheFile: ConfigCacheFile?, state: ConfigState, known: Bool,
                             fetchedAt: Date?) {
        self.paths = paths
        self.channel = channel
        self.microphoneDeclared = microphone
        self.tipShown = tipShown
        self.recordingConsented = consented
        // Nothing kept: the trailing side, which is the left in a right-to-left language.
        self.buttonPosition = ButtonPosition.initial(saved: position, rightToLeft: UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft)
        self.client = client
        self.queue = queue
        self.cacheFile = cacheFile
        self.lastConfigFetch = fetchedAt
        // Quiet with no time is a refused cache's (`start`): a paused one keeps its time.
        refused = state.isQuiet && fetchedAt == nil
        ready = true

        if let queue {
            Task { [weak self] in
                for await event in queue.events { self?.handle(event) }
            }
            let (switches, continuation) = AsyncStream.makeStream(of: QueueSwitch.self)
            queueSwitches = continuation
            Task {
                for await change in switches {
                    switch change {
                    case let .network(allowed): await queue.setNetworkAllowed(allowed)
                    case let .paused(paused): await queue.setPaused(paused)
                    }
                }
            }
        }
        let wifiOnly = options.queue.wifiOnly
        let switches = queueSwitches
        let engine = WeakEngine(self)
        reachability.start { status in
            switches?.yield(.network(status.allows(wifiOnly: wifiOnly)))
            DispatchQueue.main.async {
                MainActor.assumeIsolated { engine.value?.networkChanged(status) }
            }
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows { observeTaps(in: window) }
            if scene.activationState == .foregroundActive { sceneActivated(scene) }
        }
        apply(state, known: known)
        if let trigger = pendingShow {
            pendingShow = nil
            beginReport(trigger)
        }
    }

    // MARK: Config

    private func fetchConfig(cache: CachedConfig?) async {
        guard let client else { return }
        lastConfigAttempt = Date()
        let result = await client.fetchConfig()
        let (state, newCache) = ConfigRules.afterFetch(result, cache: cache, now: Date())
        if let newCache {
            let file = cacheFile
            Task.detached(priority: .utility) { file?.save(newCache) }
            lastConfigFetch = newCache.fetchedAt
            refused = newCache.refused == true
        }
        var known = true
        if case let .failed(reason) = result {
            DebugLog.info("Couldn't fetch the project's settings (\(reason)); using \(cache == nil ? "the defaults" : "the saved copy").")
            // Nothing saved and no answer this run: the defaults still stand in, and the next answer decides.
            known = cache != nil || lastConfigFetch != nil
        }
        apply(state, known: known)
    }

    /// From the network monitor. Not private so the app-hosted tests can
    /// take the network away and bring it back.
    func networkChanged(_ status: NetworkStatus) {
        let cameBack = status.connected && !network.connected
        network = status
        if cameBack { refreshConfigIfStale() }
    }

    /// Asks again when the app comes back or the network returns, if the
    /// settings are over an hour old or never arrived (an offline first
    /// launch), at most once a minute.
    private func refreshConfigIfStale() {
        guard ready else { return }
        // The queue then loads any report a launch before the device's first
        // unlock couldn't read, and KeroseenDiagnostics reads what it keeps.
        queueSwitches?.yield(.network(nil))
        DiagnosticsSeam.hook?()
        let now = Date()
        let stale = lastConfigFetch.map { now.timeIntervalSince($0) >= ConfigRules.maxAge } ?? true
        let recentlyTried = lastConfigAttempt.map { now.timeIntervalSince($0) < 60 } ?? false
        guard stale, !recentlyTried else { return }
        lastConfigAttempt = now
        let file = cacheFile
        Task { [weak self] in
            let cache = await Task.detached(priority: .utility) { file?.load() }.value
            await self?.fetchConfig(cache: cache)
        }
    }

    /// Applies the project's settings to every trigger and capture path.
    /// `known`: they're the project's (its answer, now or saved), not the
    /// defaults standing in until it answers. Until they're known the
    /// network log keeps a binding's calls, and drops what it kept if they
    /// then say keroseen is off.
    func apply(_ state: ConfigState, known: Bool = true) {
        configState = state
        settings = EffectiveSettings.resolve(state: state, options: options, channel: channel, microphoneDeclared: microphoneDeclared)
        if state.isQuiet {
            DebugLog.once("quiet", "keroseen is off for this app: the project is off, or its key or bundle ID (\(app.bundleId)) isn't allowed. Check Settings › iOS app in keroseen.")
        }
        NetworkLog.shared.settings = NetworkLog.Settings(recording: settings.active, bodies: settings.networkBodies && NetworkRequest.bodiesOnTheWire,
                                                         known: known, maxBodyBytes: options.network.maxBodyBytes, maxCalls: options.network.maxCalls)
        trail.trackAutomatically = settings.trackScreens
        trail.recordTaps = settings.recordTaps && settings.active
        shake.setEnabled(settings.shake && !presenter.isBusy, sensitivity: settings.shakeSensitivity)
        for overlay in overlays.values {
            overlay.buttonStyle = settings.buttonStyle
            overlay.setButtonVisible(settings.floatingButton)
        }
        updateScreenshotTrigger()
        // Only while the project is on and the API takes it. iOS suspends the timer with the app.
        if settings.deviceProfile { DeviceProfile.shared.start() } else { DeviceProfile.shared.stop() }
        queueSwitches?.yield(.paused(state.isQuiet))
        showTipIfNeeded()
        DiagnosticsSeam.hook?()
    }

    /// A `401` to a report, or to KeroseenDiagnostics' post: the key or bundle
    /// ID was refused. Quiet for the hour in this run, from now; the next
    /// launch asks again.
    func goQuiet() {
        refused = true
        apply(.quiet)
        lastConfigFetch = Date()
        let file = cacheFile
        Task.detached(priority: .utility) {
            let old = file?.load()
            file?.save(CachedConfig(fetchedAt: Date(), quiet: true, config: old?.config, refused: true))
        }
    }

    /// What KeroseenDiagnostics sees of this engine (`DiagnosticsSeam.View`),
    /// or nil until it's ready and has settings: the defaults (no answer yet,
    /// none cached) have no project name, and every project has one.
    var forDiagnostics: DiagnosticsSeam.View? {
        guard ready else { return nil }
        var switches = 0
        if case let .active(config) = configState {
            if config.projectName.isEmpty { return nil }
            switches = config.diagnostics
        }
        return (options.apiBase.absoluteString, projectKey, sdkHeader, options.queue.wifiOnly, options.debugLogging, switches, refused,
                channel.rawValue)
    }

    // MARK: Scenes, overlays, taps

    private func sceneActivated(_ scene: UIWindowScene) {
        guard ready else { return }
        let key = ObjectIdentifier(scene)
        let overlay = overlays[key] ?? {
            let o = OverlayController(scene: scene)
            o.accent = accent
            o.appAccent = options.accentColor
            o.kind = options.triggers.floatingButton
            o.insets = buttonInsets
            o.position = buttonPosition
            o.onButtonTap = { [weak self] in self?.beginReport(.floatingButton) }
            o.onButtonMoved = { [weak self] in self?.buttonMoved($0) }
            overlays[key] = o
            return o
        }()
        overlay.buttonStyle = settings.buttonStyle
        overlay.setButtonVisible(settings.floatingButton)
        overlay.setButtonHidden(presenter.isBusy)
        for window in scene.windows { observeTaps(in: window) }
    }

    private func existingOverlay(_ window: UIWindow?) -> OverlayController? {
        window?.windowScene.flatMap { overlays[ObjectIdentifier($0)] }
    }

    func overlay(for scene: UIWindowScene?) -> OverlayController? {
        if let scene, let o = overlays[ObjectIdentifier(scene)] { return o }
        if let scene {
            sceneActivated(scene)
            return overlays[ObjectIdentifier(scene)]
        }
        return overlays.values.first
    }

    /// Remembered for the next launch, and in every scene.
    private func buttonMoved(_ position: ButtonPosition) {
        buttonPosition = position
        for overlay in overlays.values { overlay.position = position }
        let saved = position.saved
        Task.detached(priority: .utility) { UserDefaults.standard.set(saved, forKey: Keys.buttonPosition) }
    }

    func setButtonInsets(_ insets: UIEdgeInsets) {
        buttonInsets = insets
        for overlay in overlays.values { overlay.insets = insets }
    }

    func setOverlayButtonsHidden(_ hidden: Bool) {
        overlays.values.forEach { $0.setButtonHidden(hidden) }
        shake.setEnabled(settings.shake && !hidden, sensitivity: settings.shakeSensitivity)
    }

    /// Taps are watched on the app's own normal-level windows only: never
    /// the SDK's, and never the keyboard's or other system windows.
    static func isHostAppWindow(_ window: UIWindow) -> Bool {
        guard !(window is KeroseenWindow), window.windowLevel == .normal else { return false }
        let name = NSStringFromClass(type(of: window))
        return !(name.contains("Keyboard") || name.contains("TextEffects") || name.hasPrefix("_UI") || name.contains("Remote"))
    }

    private func observeTaps(in window: UIWindow) {
        guard ready, Self.isHostAppWindow(window), !observedWindows.contains(window) else { return }
        observedWindows.add(window)
        let observer = TapObserver()
        observer.onTap = { [weak self, weak window] point, view in
            MainActor.assumeIsolated {
                guard let self, let window, self.trail.recordTaps else { return }
                if case let .record(label) = TapLabel.decide(hit: view, at: point, in: window, rules: self.maskRules) {
                    self.trail.recordTap(at: point, label: label, in: window)
                }
            }
        }
        // The floating button fades while content moves, and finds the
        // app's bars again after each touch.
        observer.onMove = { [weak self, weak window] view in
            MainActor.assumeIsolated { self?.existingOverlay(window)?.contentMoved(view) }
        }
        observer.onEnd = { [weak self, weak window] in
            MainActor.assumeIsolated { self?.existingOverlay(window)?.touchEnded() }
        }
        window.addGestureRecognizer(observer)
    }

    private func updateScreenshotTrigger() {
        if settings.screenshotTrigger, screenshotObserver == nil {
            screenshotObserver = NotificationCenter.default.addObserver(forName: UIApplication.userDidTakeScreenshotNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.screenshotTaken() }
            }
        } else if !settings.screenshotTrigger, let observer = screenshotObserver {
            NotificationCenter.default.removeObserver(observer)
            screenshotObserver = nil
        }
    }

    private func screenshotTaken() {
        guard settings.screenshotTrigger, !presenter.isBusy else { return }
        let scene = ScreenCapture.hostKeyWindow()?.windowScene
        overlay(for: scene)?.showBanner(style: .prompt, title: L10n.string("banner.screenshot"), detail: L10n.string("banner.screenshot.detail"), duration: 5) { [weak self] in
            self?.beginReport(.screenshot)
        }
    }

    private func showTipIfNeeded() {
        guard !tipShown, settings.firstRunTip, settings.shake || settings.floatingButton else { return }
        guard let scene = ScreenCapture.hostKeyWindow()?.windowScene, let overlay = overlay(for: scene) else { return }
        tipShown = true
        Task.detached(priority: .utility) { UserDefaults.standard.set(true, forKey: Keys.tipShown) }
        let text = L10n.string(settings.shake && !BuildFlags.isSimulator ? "tip.shake" : "tip.button")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak overlay] in
            MainActor.assumeIsolated { overlay?.showTip(text) }
        }
    }

    func rememberRecordingConsent() {
        recordingConsented = true
        Task.detached(priority: .utility) { UserDefaults.standard.set(true, forKey: Keys.recordingConsent) }
    }

    // MARK: Reports

    /// Opens the report sheet: captures the masked screenshot first, then
    /// shows the sheet in its own window.
    func beginReport(_ trigger: KeroseenTrigger, menuClosed: Bool = false) {
        guard ready else {
            pendingShow = trigger
            return
        }
        guard settings.active else {
            DebugLog.once("quiet-show", "keroseen is off for this app, so the reporter won't open.")
            return
        }
        guard !presenter.isBusy, !capturing, !waitingForMenu, let window = ScreenCapture.hostKeyWindow(), let scene = window.windowScene else { return }
        // Chosen from a menu (keroseen's item, or the app's calling
        // showReporter()), which is still closing: wait for it to go, so it
        // isn't in the screenshot.
        if !menuClosed, Self.menuIsOpen(in: window) {
            waitingForMenu = true
            waitForMenu(trigger, since: Date())
            return
        }
        trail.noteTopViewController(in: window)
        let screen = trail.current(in: window)
        capturing = true
        // At once, unless a binding's capture hook draws it.
        captureScreen(window) { [self] frame in
            capturing = false
            // The project may have gone quiet, or the scene away, while a hook drew.
            guard settings.active, !presenter.isBusy,
                  scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else { return }
            // No recording while a hook takes the screenshots (Bindings.swift).
            var offered = settings
            offered.screenRecording = offered.screenRecording && captureHook == nil
            let draft = ReportDraft(trigger: trigger, capture: frame, screen: screen, settings: offered, accent: accent,
                                    context: snapshot(scene: scene, diskFreeMb: nil))
            presenter.present(draft, in: scene)
            Keroseen.onOpen?(trigger)
        }
    }

    /// A menu is on screen, open or fading out: a context-menu container on
    /// the window with its menu view still shown. The container stays a few
    /// seconds after the menu has gone, so it alone doesn't count. Matched
    /// by name: if UIKit renames them, the reporter only opens at once, as
    /// it did before.
    static func menuIsOpen(in window: UIWindow) -> Bool {
        func uikit(_ view: UIView) -> String? {
            let name = NSStringFromClass(type(of: view))
            return name.hasPrefix("_UIContextMenu") ? name : nil
        }
        // UIKit's own container, not a view of the app's that's named like it.
        for container in window.subviews where !container.isHidden && uikit(container) != nil {
            var stack = container.subviews
            while let view = stack.popLast() {
                guard uikit(view)?.hasSuffix("MenuView") == true else {
                    stack += view.subviews
                    continue
                }
                if MaskScanner.isShown(view.layer) { return true }
            }
        }
        return false
    }

    private func waitForMenu(_ trigger: KeroseenTrigger, since start: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let window = ScreenCapture.hostKeyWindow(), Self.menuIsOpen(in: window), Date().timeIntervalSince(start) < Self.menuWaitLimit {
                    return self.waitForMenu(trigger, since: start)
                }
                self.waitingForMenu = false
                self.beginReport(trigger, menuClosed: true)
            }
        }
    }

    func capture(_ window: UIWindow) -> ScreenCapture.Frame {
        let scale = min(window.screen.scale, 2)
        let frame = ScreenCapture.capture(window, rules: maskRules, scale: scale)
        if frame.failedClosed { DebugLog.info("The screenshot couldn't be masked safely, so it's all grey.") }
        return frame
    }

    /// A screenshot, to `done` on the main actor: the SDK's own, at once, or
    /// the binding's capture hook's when one is registered. If the hook
    /// throws, answers nil or something that can't be used, or takes over
    /// `captureHookTimeout`, the screenshot is grey, as one that can't be
    /// masked safely is: never the window drawn without the hook's masks.
    func captureScreen(_ window: UIWindow, _ done: @escaping @MainActor (ScreenCapture.Frame) -> Void) {
        guard let hook = captureHook else { return done(capture(window)) }
        let rules = maskRules
        let request = Keroseen.CaptureRequest(size: window.bounds.size, scale: min(window.screen.scale, 2), maskTextInputs: rules.maskTextInputs,
                                              maskWebViews: rules.maskWebViews, maskMedia: rules.maskMedia, maskVideo: rules.maskVideo)
        CaptureHookCall.run(hook, request, timeout: Keroseen.captureHookTimeout) { answer in
            let frame = ScreenCapture.frame(from: answer, request: request)
            if frame.failedClosed { DebugLog.info("The binding's capture didn't answer in time, or couldn't be used, so the screenshot is all grey.") }
            done(frame)
        }
    }

    var maskRules: MaskRules { settings.maskRules }

    func snapshot(scene: UIWindowScene?, diskFreeMb: Int?) -> ContextSnapshot {
        var context = DeviceSnapshot.context(app: app, channel: channel, scene: scene, networkType: network.type, diskFreeMb: diskFreeMb)
        // Readings kept from before the project went quiet, or from a config
        // that took them, don't go to an API that doesn't.
        context.deviceProfile = settings.deviceProfile ? DeviceProfile.shared.samples() : nil
        // A binding's framework, only to an API that takes it (`accepts`).
        context.framework = settings.framework ? framework : nil
        return ContextSnapshot(appContext: context, trail: trail.steps, network: NetworkLog.shared.snapshot(),
                               logs: LogBuffer.shared.snapshot(), diskFreeMb: diskFreeMb,
                               reporter: IdentityStore.shared.current, networkBodies: settings.networkBodies)
    }

    // Not inlined: each inlined copy (two callers) costs about 250 bytes.
    @inline(never)
    private var guestTokenPath: String? { paths?.guestToken }

    /// Turns a draft into files and queues it. The JPEG, the reporter id's
    /// read and the file moves happen off the main thread.
    func submit(_ draft: ReportDraft) async -> UUID? {
        guard let queue, let idPath = guestTokenPath else { return nil }
        // Switched off, the screenshot isn't sent at all (the part is optional).
        let image: UIImage? = draft.include.screenshot ? draft.image : nil
        let include = draft.include
        let voice = draft.voice
        let recording = draft.recording
        let limit = settings.maxUploadBytes
        let id = draft.id
        let partsWithoutToken = draft.parts(guestToken: nil)
        let prepared: PreparedReport? = await Task.detached(priority: .userInitiated) {
            var jpeg: Data?
            if let image {
                guard let data = ScreenCapture.jpeg(image) else { return nil }
                jpeg = data
            }
            let shot = jpeg?.count ?? 0
            var parts = partsWithoutToken
            parts.guestToken = GuestToken.get(idPath)
            var inc = include
            func size(_ url: URL?) -> Int { url.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0 }
            // Keep within the API's upload limit: the recording goes first, then the voice note.
            if inc.recording, shot + size(recording?.url) + (inc.voice ? size(voice?.url) : 0) > limit { inc.recording = false }
            if inc.voice, shot + size(voice?.url) > limit { inc.voice = false }
            var input = ReportBuilder.input(parts, include: inc)
            // The API takes an empty note only with a voice note.
            if input.comment.isEmpty, !inc.voice, voice != nil { input.comment = L10n.string("report.voice.toolarge") }
            let videoURL = inc.recording ? recording?.url : nil
            let audioURL = inc.voice ? voice?.url : nil
            if !inc.recording, let url = recording?.url { try? FileManager.default.removeItem(at: url) }
            if !inc.voice, let url = voice?.url { try? FileManager.default.removeItem(at: url) }
            return PreparedReport(id: id, input: input, screenshotJPEG: jpeg, videoURL: videoURL, audioURL: audioURL)
        }.value
        guard let prepared else { return nil }
        do {
            try await queue.enqueue(prepared)
            Keroseen.onSubmit?(id)
            return id
        } catch {
            DebugLog.info("Couldn't save the report: \(error.localizedDescription)")
            return nil
        }
    }

    /// `Keroseen.report(...)`: no sheet, a masked screenshot of now.
    func silentReport(comment: String, severity: AppReportInput.Severity?, screenName: String?, attachments: [Keroseen.Attachment]) -> UUID? {
        guard !WireLimits.stripTags(comment).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            DebugLog.info("Keroseen.report() needs a comment; nothing was sent.")
            return nil
        }
        guard ready, settings.active, let queue, let idPath = guestTokenPath, let window = ScreenCapture.hostKeyWindow() else {
            DebugLog.info("Keroseen.report() was called before keroseen was ready, or while it's off; nothing was sent.")
            return nil
        }
        trail.noteTopViewController(in: window)
        let screen = trail.current(in: window)
        let id = UUID()
        let files = attachments.filter { attachment in
            guard attachment.data.count <= 10 * 1024 * 1024, Self.attachmentTypes.contains(attachment.mimeType.lowercased()) else {
                DebugLog.info("Keroseen.report() left out \(attachment.filename): keroseen takes images, MP4/MOV/WebM video, PDF and ZIP, up to 10 MB each.")
                return false
            }
            return true
        }.prefix(5)
            .map { PreparedReport.Attachment(data: $0.data, filename: $0.filename, contentType: $0.mimeType) }
        // At once, unless a binding's capture hook draws it.
        captureScreen(window) { [self] frame in
            let parts = ReportBuilder.Parts(note: comment, severity: severity, screenName: screenName ?? screen.name,
                                            screenTitle: screenName == nil ? screen.title : nil, context: snapshot(scene: window.windowScene, diskFreeMb: nil),
                                            guestToken: nil, voice: nil, recording: nil)
            let image = frame.image
            Task {
                let prepared: PreparedReport? = await Task.detached(priority: .utility) {
                    guard let jpeg = ScreenCapture.jpeg(image) else { return nil }
                    var withToken = parts
                    withToken.guestToken = GuestToken.get(idPath)
                    return PreparedReport(id: id, input: ReportBuilder.input(withToken, include: Inclusions()), screenshotJPEG: jpeg, attachments: Array(files))
                }.value
                guard let prepared else { return }
                do {
                    try await queue.enqueue(prepared)
                    Keroseen.onSubmit?(id)
                } catch {
                    DebugLog.info("Couldn't save the report: \(error.localizedDescription)")
                }
            }
        }
        return id
    }

    /// What the API takes as an attachment (the widget's list).
    static let attachmentTypes: Set<String> = [
        "image/png", "image/jpeg", "image/gif", "image/webp", "image/avif",
        "video/webm", "video/mp4", "video/quicktime", "application/pdf", "application/zip",
    ]

    // MARK: Queue events

    private func handle(_ event: KeroseenReportEvent) {
        switch event {
        case .paused:
            goQuiet()
        case let .dropped(_, reason):
            if case let .invalid(code) = reason { DebugLog.info("keroseen refused a report as invalid (\(code ?? "no code")).") }
        default:
            break
        }
        if let waiter = waiters[event.reportID] {
            switch event {
            case .sent, .dropped, .willRetry, .paused:
                waiters.removeValue(forKey: event.reportID)
                waiter(event)
            default:
                break
            }
        }
        Keroseen.onReportEvent?(event)
    }

    func cancelOutcome(for id: UUID) {
        waiters.removeValue(forKey: id)
    }

    /// Calls back with the first answer for a report, or nil after `timeout`.
    func firstOutcome(for id: UUID, timeout: TimeInterval, _ done: @escaping (KeroseenReportEvent?) -> Void) {
        waiters[id] = { done($0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            MainActor.assumeIsolated {
                guard self?.waiters.removeValue(forKey: id) != nil else { return }
                done(nil)
            }
        }
    }
}

/// A weak reference to the engine that can cross to the network queue.
private final class WeakEngine: @unchecked Sendable {
    weak var value: Engine?
    init(_ value: Engine) { self.value = value }
}

/// What KeroseenDiagnostics, a separate product in this package, sees of
/// core: plain values, so core's own types stay internal (a `package` type
/// costs core code). Core never sets the hook.
package enum DiagnosticsSeam {
    /// The engine's settings and identity, on the main actor:
    /// - `base`, `key`, `sdk`: the API (`apiBase`), the project key and
    ///   `X-Keroseen-SDK` (the bundle ID is `Bundle.main`'s, as core's);
    /// - `wifiOnly`, `debugLogging`: the app's options;
    /// - `switches`: the settings' `diagnostics` bits (`AppRemoteConfig`, in
    ///   `diagnosticsSwitches`' order), 0
    ///   while the project is quiet; `refused`: quiet because the key or
    ///   bundle ID was refused, not paused or off;
    /// - `channel`: the build's (`AppChannel`).
    package typealias View = (base: String, key: String, sdk: String, wifiOnly: Bool, debugLogging: Bool, switches: Int, refused: Bool,
                              channel: String)

    /// Calls `hook` each time the engine applies its settings (read them with
    /// `current()`), and when the app comes to the foreground or the network
    /// returns, where the library reads again what a launch before the
    /// device's first unlock couldn't; nil stops.
    @MainActor package static func observe(_ hook: (@MainActor () -> Void)?) { self.hook = hook }
    @MainActor static var hook: (@MainActor () -> Void)?

    /// The started engine's view now, or nil before it's ready and has settings.
    @MainActor package static func current() -> View? { Engine.shared?.forDiagnostics }

    /// The screen the app named (`ScreenTrail.named`), for a handled error.
    @MainActor package static func screen() -> String? { Engine.shared?.trail.named }

    /// A `401` to the library's post: core goes quiet too, as for a report's.
    @MainActor package static func refuse() { Engine.shared?.goQuiet() }
}
