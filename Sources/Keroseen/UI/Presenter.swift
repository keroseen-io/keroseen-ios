import SwiftUI
import UIKit

/// The window the report sheet lives in, above the app. The host's view
/// hierarchy is never touched: the sheet, markup and alerts are all
/// presented from this window's own root view controller.
final class ReporterWindow: UIWindow, KeroseenWindow {
    /// With nothing presented (between a sheet going and the window being
    /// hidden, or if a dismissal was ever missed), touches go to the app:
    /// the window can never freeze it.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard rootViewController?.presentedViewController != nil else { return nil }
        return super.hitTest(point, with: event)
    }
}

/// The sheet's hosting controller. UIKit makes a new presentation
/// controller every time a view controller is presented, so the delegate
/// (which asks before a swipe discards a report) and the detents are set
/// as each presentation begins: after a recording too.
final class ReportSheetController: UIHostingController<ReportFlowView> {
    weak var dismissDelegate: UIAdaptivePresentationControllerDelegate?
    /// Called when the sheet has gone, however it went, so the presenter can
    /// clean up without depending on the presentation controller's delegate.
    var onGone: (() -> Void)?

    func prepareForPresentation() {
        modalPresentationStyle = .pageSheet
        presentationController?.delegate = dismissDelegate
        if let sheet = sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        presentationController?.delegate = dismissDelegate
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        let size = traitCollection.preferredContentSizeCategory
        if rootView.draft.textSize != size { rootView.draft.textSize = size }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { onGone?() }
    }
}

/// Shows the report sheet and runs its flow: markup, recording, sending.
@MainActor
final class ReporterPresenter: NSObject, UIAdaptivePresentationControllerDelegate {
    private unowned let engine: Engine
    private var window: ReporterWindow?
    private var root: HostDeferringViewController?
    private var sheet: ReportSheetController?
    private var draft: ReportDraft?
    private var voice: VoiceNoteRecorder?
    private var recorder: ScreenRecorder?
    private weak var previousKey: UIWindow?
    private weak var scene: UIWindowScene?
    private var sent = false

    init(engine: Engine) {
        self.engine = engine
    }

    /// True from the moment a report opens until it's sent or cancelled,
    /// including while a recording runs.
    var isBusy: Bool { draft != nil }

    // MARK: Present

    func present(_ draft: ReportDraft, in scene: UIWindowScene) {
        guard self.draft == nil else { return }
        self.draft = draft
        self.scene = scene
        sent = false
        previousKey = ScreenCapture.hostKeyWindow()
        engine.setOverlayButtonsHidden(true)

        let window = ReporterWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 30)
        window.tintColor = draft.accent
        window.backgroundColor = .clear
        let root = HostDeferringViewController()
        root.view.backgroundColor = .clear
        window.rootViewController = root
        self.window = window
        self.root = root

        let draftsDirectory = engine.paths?.drafts ?? FileManager.default.temporaryDirectory
        let voice = VoiceNoteRecorder(directory: draftsDirectory)
        voice.onFinished = { [weak draft] clip in
            if let old = draft?.voice?.url { try? FileManager.default.removeItem(at: old) }
            draft?.voice = clip
        }
        self.voice = voice

        let actions = ReportActions(
            cancel: { [weak self] in self?.cancelTapped() },
            markUp: { [weak self] in self?.presentMarkup() },
            record: { [weak self] in self?.recordTapped() },
            removeRecording: { [weak self] in self?.removeRecording() },
            removeVoice: { [weak self] in self?.removeVoice() },
            review: { [weak self] in
                // A voice note still recording is finished, not lost.
                if self?.voice?.isRecording == true { self?.voice?.stop() }
                self?.voice?.stopPlayback()
                self?.refreshContext()
            },
            send: { [weak self] in self?.send() }
        )
        let host = ReportSheetController(rootView: ReportFlowView(draft: draft, voice: voice, actions: actions))
        host.dismissDelegate = self
        host.onGone = { [weak self] in self?.sheetGone() }
        sheet = host
        window.makeKeyAndVisible()
        presentSheet(from: root)
    }

    /// Each presentation gets a new presentation controller, so its delegate
    /// and detents are set every time (after a recording too), or a swipe
    /// could dismiss a report with content and leave the window up.
    private func presentSheet(from root: UIViewController) {
        guard let host = sheet else { return }
        host.prepareForPresentation()
        root.present(host, animated: true)
    }

    private func refreshContext() {
        guard let draft else { return }
        draft.context = engine.snapshot(scene: scene, diskFreeMb: draft.context.diskFreeMb)
        Task {
            let disk = await Task.detached(priority: .userInitiated) { DeviceSnapshot.diskFreeMb() }.value
            draft.context.diskFreeMb = disk
        }
    }

    // MARK: Cancel

    private func cancelTapped() {
        guard let draft, let sheet else { return }
        guard draft.hasContent else {
            close(animated: true)
            return
        }
        let alert = UIAlertController(title: L10n.string("sheet.discard.title"), message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: L10n.string("sheet.discard.confirm"), style: .destructive) { [weak self] _ in self?.close(animated: true) })
        alert.addAction(UIAlertAction(title: L10n.string("sheet.discard.keep"), style: .cancel))
        alert.popoverPresentationController?.sourceView = sheet.view
        alert.popoverPresentationController?.sourceRect = CGRect(x: 40, y: 40, width: 1, height: 1)
        sheet.present(alert, animated: true)
    }

    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        !(draft?.hasContent ?? false)
    }

    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        cancelTapped()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        sheetGone()
    }

    /// The sheet went away: for a recording (it comes back), or for good.
    private func sheetGone() {
        if recorder == nil { cleanUp() }
    }

    private func close(animated: Bool) {
        guard let sheet, sheet.presentingViewController != nil else {
            cleanUp()
            return
        }
        sheet.dismiss(animated: animated) { [weak self] in self?.cleanUp() }
    }

    private func cleanUp() {
        guard let draft else { return }
        voice?.reset()
        recorder?.cancel()
        recorder = nil
        if !sent {
            for url in [draft.voice?.url, draft.recording?.url].compactMap({ $0 }) { try? FileManager.default.removeItem(at: url) }
        }
        window?.isHidden = true
        window = nil
        root = nil
        sheet = nil
        self.voice = nil
        self.draft = nil
        if let previousKey, !previousKey.isHidden { previousKey.makeKey() }
        engine.setOverlayButtonsHidden(false)
        Keroseen.onDismiss?(sent)
    }

    // MARK: Markup

    private func presentMarkup() {
        guard let draft, let sheet else { return }
        let editor = MarkupViewController(image: draft.capture.image, document: draft.markup, accent: draft.accent)
        editor.onDone = { [weak draft] image, document in
            draft?.markup = document
            draft?.annotated = document.isEmpty ? nil : image
        }
        sheet.present(editor, animated: true)
    }

    // MARK: Recording

    private func recordTapped() {
        guard let sheet else { return }
        if engine.recordingConsented {
            startRecording()
            return
        }
        let limit = L10n.span(seconds: engine.settings.maxRecordingSeconds)
        let alert = UIAlertController(title: L10n.string("consent.title"), message: L10n.format("consent.message", limit), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.string("consent.cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.string("consent.start"), style: .default) { [weak self] _ in
            self?.engine.rememberRecordingConsent()
            self?.startRecording()
        })
        sheet.present(alert, animated: true)
    }

    private func startRecording() {
        // No recording while a binding's capture hook takes the screenshots
        // (Bindings.swift): the sheet doesn't offer it, and for a hook registered
        // since the sheet opened, which a binding shouldn't do, the button does
        // nothing rather than record the framework's canvas grey.
        guard let sheet, let draft, engine.captureHook == nil, let host = ScreenCapture.hostKeyWindow() ?? previousKey else { return }
        let directory = engine.paths?.drafts ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("recording-\(UUID().uuidString).mp4")
        let recorder: ScreenRecorder
        do {
            recorder = try ScreenRecorder(window: host, rules: engine.maskRules, maxSeconds: draft.settings.maxRecordingSeconds, outputURL: url)
        } catch {
            UIAccessibility.post(notification: .announcement, argument: L10n.string("recording.failed"))
            return
        }
        self.recorder = recorder
        sheet.dismiss(animated: true) { [weak self] in
            guard let self, let window = self.window else { return }
            window.isHidden = true
            if let previousKey = self.previousKey, !previousKey.isHidden { previousKey.makeKey() }
            guard let overlay = self.engine.overlay(for: self.scene) else { return }
            let pill = overlay.showPill { [weak recorder] in recorder?.stop() }
            recorder.onTick = { [weak pill] seconds in pill?.update(seconds: seconds) }
            recorder.onFinish = { [weak self] result in self?.recordingFinished(result) }
            recorder.start()
            UIAccessibility.post(notification: .announcement, argument: L10n.string("recording.started"))
        }
    }

    private func recordingFinished(_ result: Result<MediaClip, Error>) {
        engine.overlay(for: scene)?.hidePill()
        recorder = nil
        guard let draft, let window, let root, let sheet else { return }
        switch result {
        case let .success(clip):
            if let old = draft.recording?.url { try? FileManager.default.removeItem(at: old) }
            draft.recording = clip
            UIAccessibility.post(notification: .announcement, argument: L10n.string("recording.stopped"))
        case .failure:
            UIAccessibility.post(notification: .announcement, argument: L10n.string("recording.failed"))
        }
        previousKey = ScreenCapture.hostKeyWindow() ?? previousKey
        window.makeKeyAndVisible()
        _ = sheet
        presentSheet(from: root)
    }

    private func removeVoice() {
        guard let draft, let url = draft.voice?.url else { return }
        voice?.stopPlayback()
        try? FileManager.default.removeItem(at: url)
        draft.voice = nil
    }

    private func removeRecording() {
        guard let draft, let url = draft.recording?.url else { return }
        try? FileManager.default.removeItem(at: url)
        draft.recording = nil
    }

    // MARK: Send

    private func send() {
        guard let draft, !draft.sending, draft.canSend else { return }
        draft.sending = true
        let offline = !engine.network.connected
        let scene = self.scene
        let projectName = engine.settings.projectName
        // Listen before queueing: on a fast network the answer can arrive
        // before `submit` returns.
        if !offline {
            engine.firstOutcome(for: draft.id, timeout: 8) { [weak self] event in
                self?.showOutcome(event, scene: scene, projectName: projectName)
            }
        }
        Task { [weak self] in
            guard let self else { return }
            let id = await self.engine.submit(draft)
            self.sent = id != nil
            draft.sending = false
            self.close(animated: true)
            guard id != nil else {
                self.engine.cancelOutcome(for: draft.id)
                self.engine.overlay(for: scene)?.showBanner(style: .failed, title: L10n.string("banner.failed"), detail: L10n.string("banner.failed.other"))
                return
            }
            if offline {
                self.engine.overlay(for: scene)?.showBanner(style: .saved, title: L10n.string("banner.saved"), detail: L10n.string("banner.saved.detail"))
            }
        }
    }

    private func showOutcome(_ event: KeroseenReportEvent?, scene: UIWindowScene?, projectName: String) {
        guard let overlay = engine.overlay(for: scene) else { return }
        switch event {
        case .sent:
            let detail = projectName.isEmpty ? L10n.string("banner.sent.detail.unnamed") : L10n.format("banner.sent.detail", projectName)
            overlay.showBanner(style: .sent, title: L10n.string("banner.sent"), detail: detail)
        case let .dropped(_, reason):
            let detail: String
            switch reason {
            case .planLimit: detail = L10n.string("banner.failed.limit")
            case .storageLimit: detail = L10n.string("banner.failed.storage")
            default: detail = L10n.string("banner.failed.other")
            }
            overlay.showBanner(style: .failed, title: L10n.string("banner.failed"), detail: detail)
        case .paused:
            overlay.showBanner(style: .failed, title: L10n.string("banner.failed"), detail: L10n.string("banner.failed.other"))
        case .willRetry:
            let offline = !engine.network.connected
            overlay.showBanner(style: .saved, title: L10n.string("banner.saved"), detail: L10n.string(offline ? "banner.saved.detail" : "banner.sending.detail"))
        default:
            overlay.showBanner(style: .saved, title: L10n.string("banner.saved"), detail: L10n.string("banner.sending.detail"))
        }
    }
}
