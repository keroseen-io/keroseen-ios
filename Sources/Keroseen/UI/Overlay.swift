import UIKit

enum Theme {
    /// keroseen blue, `#2f7bff`.
    static let keroseenBlue = UIColor(red: 47 / 255, green: 123 / 255, blue: 1, alpha: 1)
    /// The sheet's small secondary text: quieter than body text, and at least
    /// 4.5:1 (WCAG AA for small text) on its backgrounds. `secondaryLabel` is
    /// about 3.4:1 on white, so light mode takes `#6C6C70` (4.7:1 on the
    /// grouped grey, 5.2:1 on white); dark mode's `secondaryLabel` is 5:1 or more.
    static let quietText = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .secondaryLabel : UIColor(red: 0x6C / 255, green: 0x6C / 255, blue: 0x70 / 255, alpha: 1)
    }
}

/// A root view controller for the SDK's windows that leaves the status bar
/// and rotation to the host app.
class HostDeferringViewController: UIViewController {
    private var host: UIViewController? {
        guard let window = ScreenCapture.hostKeyWindow() else { return nil }
        return ScreenTrail.topViewController(window.rootViewController)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { host?.preferredStatusBarStyle ?? .default }
    override var prefersStatusBarHidden: Bool { host?.prefersStatusBarHidden ?? false }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        host?.supportedInterfaceOrientations ?? (traitCollection.userInterfaceIdiom == .pad ? .all : .allButUpsideDown)
    }

    /// Says when the view's size or safe area changes (the overlay's).
    var onLayout: (() -> Void)?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        onLayout?()
    }

    /// Says where the keyboard is going, in the screen's coordinates, as
    /// UIKit gives it. Set it once.
    var onKeyboard: ((CGRect) -> Void)? {
        didSet { NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil) }
    }

    @objc func keyboardChanged(_ note: Notification) {
        if let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect { onKeyboard?(end) }
    }
}

/// A window above the app that lets every touch through except on its own
/// controls, and never becomes key.
final class OverlayWindow: UIWindow, KeroseenWindow {
    override var canBecomeKey: Bool { false }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit === self || hit === rootViewController?.view { return nil }
        return hit
    }
}

/// The overlay's contents, one per scene: the floating button, the
/// first-run tip, banners and the recording pill.
@MainActor
final class OverlayController {
    let window: OverlayWindow
    private let root = HostDeferringViewController()
    private(set) var button: FloatingButtonView?
    private var banner: UIView?
    private var bannerTimer: Timer?
    private var tip: UIView?
    private var maskPreview: UIView?
    private(set) var pill: RecordingPill?

    /// The banners' colour: the app's `accentColor`.
    var accent: UIColor = Theme.keroseenBlue
    /// The app's `accentColor`, if it set one: the button's icon.
    var appAccent: UIColor?
    /// The floating button's style (`triggers.floatingButton`).
    var kind: Keroseen.FloatingButton = .compact
    /// The `.branded` button's look, from Settings › Branding.
    var buttonStyle: AppButtonStyle = .defaults {
        didSet {
            button?.apply(buttonStyle)
            place(animated: false)
        }
    }
    /// What the app keeps clear (`Keroseen.floatingButtonInsets`).
    var insets: UIEdgeInsets = .zero {
        didSet { place(animated: true) }
    }
    /// Where the button rests, remembered across launches.
    var position = ButtonPosition() {
        didSet { place(animated: true) }
    }
    var onButtonTap: (() -> Void)?
    /// The reporter dragged the button to a new place.
    var onButtonMoved: ((ButtonPosition) -> Void)?

    /// The top of the app's bars, in the overlay's coordinates, when last looked.
    private(set) var barTop: CGFloat?
    /// The keyboard's frame, in the screen's coordinates: converted when the
    /// button's placed, so a rotation can't leave it stale.
    private var keyboardFrame: CGRect?
    /// The keyboard's top while it's docked along the bottom, in the
    /// overlay's coordinates; nil while it's down or floating.
    var keyboardTop: CGFloat? {
        guard let keyboardFrame, let screen = root.view.window?.screen else { return nil }
        let frame = root.view.convert(keyboardFrame, from: screen.coordinateSpace)
        let bottom = root.view.bounds.maxY - 1
        return frame.minY < bottom && frame.maxY >= bottom ? frame.minY : nil
    }
    private var watchTimer: Timer?
    private var tintBase: UIColor?
    private var laidOutBounds = CGRect.null
    private var laidOutSafe = CGRect.null
    private var dragStart: CGPoint?
    private var placeTimer: Timer?
    private(set) var isFaded = false
    /// The view a moving finger started on, and the scroll views around it.
    private weak var touched: UIView?
    private var stillTimer: Timer?
    private var stillFor: TimeInterval = 0
    /// How long content has to be still before the button comes back.
    static var stillDelay: TimeInterval = 1
    /// Reduce Motion, which the tests set.
    static var reduceMotion = { UIAccessibility.isReduceMotionEnabled }
    /// How often to look for bars while the button shows (a second).
    static var watchInterval: TimeInterval = 1
    /// The scene's state, which the tests set.
    static var sceneState: (UIWindowScene?) -> UIScene.ActivationState = { $0?.activationState ?? .unattached }
    var isWatching: Bool { watchTimer != nil }

    init(scene: UIWindowScene) {
        window = OverlayWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 20)
        window.backgroundColor = .clear
        root.view.backgroundColor = .clear
        window.rootViewController = root
        window.isHidden = true
        root.onLayout = { [weak self] in self?.layoutChanged() }
        root.onKeyboard = { [weak self] frame in
            self?.keyboardFrame = frame
            self?.place(animated: true)
        }
    }

    private var hasContent: Bool { button != nil || banner != nil || tip != nil || maskPreview != nil || pill != nil }

    private func refreshVisibility() {
        window.isHidden = !hasContent
    }

    // MARK: Floating button

    func setButtonVisible(_ visible: Bool) {
        if let b = button, !visible || b.kind != kind {
            b.removeFromSuperview()
            button = nil
            isFaded = false
            dragStart = nil
        }
        if visible, button == nil, kind != .off {
            let b = FloatingButtonView(kind: kind, style: buttonStyle)
            b.addAction(UIAction { [weak self] _ in self?.onButtonTap?() }, for: .touchUpInside)
            b.onDrag = { [weak self] in self?.drag($0) }
            root.view.addSubview(b)
            button = b
            tintBase = nil
            refreshPlacement()
        }
        refreshVisibility()
        updateWatch()
    }

    /// Hidden while the reporter is open (a recording included).
    func setButtonHidden(_ hidden: Bool) {
        button?.isHidden = hidden
        if !hidden { refreshPlacement() }
        updateWatch()
    }

    /// About once a second while the button shows and the scene is active,
    /// a look for the app's bars: one can appear without a touch (a new root
    /// screen, a toolbar shown from code). About 0.2 ms each time.
    private func updateWatch() {
        let watch = button.map { !$0.isHidden } ?? false
        guard watch != (watchTimer != nil) else { return }
        watchTimer?.invalidate()
        watchTimer = nil
        guard watch else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: Self.watchInterval, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.watch() }
        }
        timer.tolerance = 0.25
        watchTimer = timer
    }

    /// The app's window in this scene, never one of the SDK's.
    private var host: UIWindow? {
        let scene = window.windowScene
        return ScreenCapture.hostWindow(in: scene, key: true) ?? ScreenCapture.hostWindow(in: scene, key: false)
    }

    /// In the background the timer stops (the scene coming back starts it
    /// again, through `setButtonHidden`); while inactive it only skips a look.
    private func watch() {
        switch Self.sceneState(window.windowScene) {
        case .foregroundActive:
            if dragStart == nil { refreshPlacement() }
        case .foregroundInactive:
            break
        default:
            watchTimer?.invalidate()
            watchTimer = nil
        }
    }

    private var placement: ButtonPlacement {
        ButtonPlacement(bounds: root.view.bounds, safe: root.view.safeAreaLayoutGuide.layoutFrame, insets: insets, barTop: barTop, keyboardTop: keyboardTop)
    }

    /// Looks again at the app's bars, tint and light or dark mode, and moves
    /// the button to suit.
    func refreshPlacement() {
        placeTimer?.invalidate()
        placeTimer = nil
        guard let host else { return place(animated: true) }
        barTop = ButtonPlacement.barTop(in: host).map { root.view.convert(CGPoint(x: 0, y: $0), from: host).y }
        // The app may keep itself light or dark whatever the system's mode.
        let top = ScreenTrail.topViewController(host.rootViewController)
        let style = top?.traitCollection.userInterfaceStyle ?? host.traitCollection.userInterfaceStyle
        if window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
        if let button, button.kind != .branded, tintBase != appAccent ?? host.tintColor {
            tintBase = appAccent ?? host.tintColor
            button.tintColor = FloatingButtonView.iconColor(accent: appAccent, window: host)
        }
        place(animated: true)
    }

    /// After a touch in the app: a screen may have been pushed, or a tab bar
    /// hidden, once its animation ends.
    func schedulePlacement() {
        guard button?.isHidden == false else { return }
        placeTimer?.invalidate()
        placeTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPlacement() }
        }
    }

    private func place(animated: Bool) {
        guard let b = button, dragStart == nil else { return }
        b.dockedLeft = position.left
        let shape = placement.shape(b.shapeSize, at: position, margin: b.margin)
        let bounds = root.view.bounds
        b.flush = position.left ? shape.minX <= bounds.minX + 0.5 : shape.maxX >= bounds.maxX - 0.5
        let frame = b.frame(around: shape, left: position.left)
        guard frame != b.frame else { return }
        if animated, !Self.reduceMotion(), b.frame != .zero {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { b.frame = frame }
        } else {
            b.frame = frame
        }
    }

    /// A new size or safe area (a rotation): the bars have moved too.
    private func layoutChanged() {
        let bounds = root.view.bounds, safe = root.view.safeAreaLayoutGuide.layoutFrame
        guard bounds != laidOutBounds || safe != laidOutSafe else { return }
        let resized = !laidOutBounds.isNull && laidOutBounds.size != bounds.size
        laidOutBounds = bounds
        laidOutSafe = safe
        guard resized else { return place(animated: false) }
        // Look at once, and again once the app has laid out its bars too.
        refreshPlacement()
        schedulePlacement()
    }

    /// Drag it anywhere; it settles against the nearer side, and stays there.
    private func drag(_ pan: UIPanGestureRecognizer) {
        guard let b = button else { return }
        let move = pan.translation(in: root.view)
        switch pan.state {
        case .began:
            dragStart = b.center
        case .changed:
            if let start = dragStart { b.center = CGPoint(x: start.x + move.x, y: start.y + move.y) }
        case .ended, .cancelled:
            dragStart = nil
            let moved = placement.position(droppedAt: b.convert(b.shapeRect, to: root.view))
            position = moved
            onButtonMoved?(moved)
        default:
            break
        }
    }

    // MARK: Fading while content moves

    /// A finger started moving the app's content (a scroll, a drag): the
    /// button fades to stay out of the way.
    func contentMoved(_ view: UIView?) {
        guard button != nil else { return }
        touched = view
        stillTimer?.invalidate()
        stillTimer = nil
        setFaded(true)
    }

    /// The finger lifted: once content has been still for `stillDelay`
    /// (a scroll's momentum included), the button comes back.
    func touchEnded() {
        schedulePlacement()
        guard isFaded, stillTimer == nil else { return }
        stillFor = 0
        stillTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.checkStill() }
        }
    }

    /// Any scroll view around the touch still moving: a list coasting under
    /// a carousel the finger was on counts.
    private func checkStill() {
        var moving = false
        var view = touched
        while let current = view, !moving {
            if let scroll = current as? UIScrollView { moving = scroll.isDecelerating || scroll.isDragging }
            view = current.superview
        }
        stillFor = moving ? 0 : stillFor + 0.25
        guard stillFor >= Self.stillDelay else { return }
        stillTimer?.invalidate()
        stillTimer = nil
        setFaded(false)
    }

    /// To 30%, and back; at once under Reduce Motion, and not at all under
    /// Reduce Transparency or Increase Contrast.
    private func setFaded(_ faded: Bool) {
        guard let b = button, faded != isFaded,
              !(faded && (FloatingButtonView.reduceTransparency() || FloatingButtonView.increaseContrast())) else { return }
        isFaded = faded
        let alpha: CGFloat = faded ? 0.3 : 1
        b.restingAlpha = alpha
        if Self.reduceMotion() {
            b.alpha = alpha
        } else {
            UIView.animate(withDuration: faded ? 0.2 : 0.35, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { b.alpha = alpha }
        }
    }

    // MARK: Tip

    func showTip(_ text: String) {
        // Where the app's bars are now, button or not.
        refreshPlacement()
        tip?.removeFromSuperview()
        let label = PaddedLabel(text: text)
        label.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center
        label.layer.cornerRadius = 18
        label.layer.masksToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        root.view.addSubview(label)
        let guide = root.view.safeAreaLayoutGuide
        // Above the button and the app's bars.
        root.view.layoutIfNeeded()
        let above = min(placement.floor, button?.frame.minY ?? .infinity) - 12
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 24),
            label.bottomAnchor.constraint(equalTo: root.view.topAnchor, constant: above),
        ])
        tip = label
        refreshVisibility()
        UIAccessibility.post(notification: .announcement, argument: text)
        label.alpha = 0
        UIView.animate(withDuration: 0.25) { label.alpha = 1 }
        Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self, weak label] _ in
            MainActor.assumeIsolated {
                guard let label, self?.tip === label else { return }
                UIView.animate(withDuration: 0.25, animations: { label.alpha = 0 }) { _ in
                    label.removeFromSuperview()
                    if self?.tip === label { self?.tip = nil }
                    self?.refreshVisibility()
                }
            }
        }
    }

    // MARK: Banner

    enum BannerStyle { case sent, saved, failed, prompt }

    /// A notification-style card at the top. `action` makes it tappable.
    func showBanner(style: BannerStyle, title: String, detail: String?, duration: TimeInterval = 4, action: (() -> Void)? = nil) {
        dismissBanner(animated: false)
        let card = BannerView(style: style, title: title, detail: detail, accent: accent)
        card.onTap = { [weak self] in
            self?.dismissBanner(animated: true)
            action?()
        }
        card.translatesAutoresizingMaskIntoConstraints = false
        root.view.addSubview(card)
        let guide = root.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            card.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            card.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
        ])
        banner = card
        refreshVisibility()
        card.transform = CGAffineTransform(translationX: 0, y: -40)
        card.alpha = 0
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
            card.transform = .identity
            card.alpha = 1
        }
        UIAccessibility.post(notification: .announcement, argument: [title, detail].compactMap { $0 }.joined(separator: ". "))
        bannerTimer?.invalidate()
        bannerTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissBanner(animated: true) }
        }
    }

    func dismissBanner(animated: Bool) {
        bannerTimer?.invalidate()
        guard let card = banner else { return }
        banner = nil
        guard animated else {
            card.removeFromSuperview()
            refreshVisibility()
            return
        }
        UIView.animate(withDuration: 0.25, animations: {
            card.alpha = 0
            card.transform = CGAffineTransform(translationX: 0, y: -30)
        }) { [weak self] _ in
            card.removeFromSuperview()
            self?.refreshVisibility()
        }
    }

    // MARK: Mask preview

    /// Red outlines over what a capture would mask, for three seconds.
    func showMaskPreview(_ rects: [CGRect]) {
        let layer = UIView(frame: root.view.bounds)
        layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        layer.isUserInteractionEnabled = false
        for rect in rects {
            let box = UIView(frame: rect)
            box.backgroundColor = UIColor.systemRed.withAlphaComponent(0.15)
            box.layer.borderColor = UIColor.systemRed.cgColor
            box.layer.borderWidth = 2
            layer.addSubview(box)
        }
        root.view.addSubview(layer)
        // Its own slot: a tip that arrives meanwhile (the first-run tip, just
        // after launch) used to take it down at once.
        maskPreview?.removeFromSuperview()
        maskPreview = layer
        refreshVisibility()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak layer] in
            MainActor.assumeIsolated {
                layer?.removeFromSuperview()
                if self?.maskPreview === layer { self?.maskPreview = nil }
                self?.refreshVisibility()
            }
        }
    }

    // MARK: Recording pill

    func showPill(onStop: @escaping () -> Void) -> RecordingPill {
        pill?.removeFromSuperview()
        let p = RecordingPill()
        p.onStop = onStop
        p.translatesAutoresizingMaskIntoConstraints = false
        root.view.addSubview(p)
        NSLayoutConstraint.activate([
            p.centerXAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.centerXAnchor),
            p.topAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.topAnchor, constant: 2),
        ])
        pill = p
        refreshVisibility()
        return p
    }

    func hidePill() {
        pill?.removeFromSuperview()
        pill = nil
        refreshVisibility()
    }
}

// MARK: - Views

final class PaddedLabel: UILabel {
    var insets = UIEdgeInsets(top: 9, left: 16, bottom: 9, right: 16)

    convenience init(text: String) {
        self.init(frame: .zero)
        self.text = text
    }

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }

    override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines numberOfLines: Int) -> CGRect {
        let rect = super.textRect(forBounds: bounds.inset(by: insets), limitedToNumberOfLines: numberOfLines)
        return rect.inset(by: UIEdgeInsets(top: -insets.top, left: -insets.left, bottom: -insets.bottom, right: -insets.right))
    }
}

final class BannerView: UIControl {
    var onTap: (() -> Void)?

    init(style: OverlayController.BannerStyle, title: String, detail: String?, accent: UIColor) {
        super.init(frame: .zero)
        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = 20
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.2
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 8)

        let icon = UIImageView()
        icon.tintColor = .white
        icon.contentMode = .center
        icon.layer.cornerRadius = 18
        icon.clipsToBounds = true
        let symbol: String
        switch style {
        case .sent: symbol = "checkmark"; icon.backgroundColor = .systemGreen
        case .saved: symbol = "clock"; icon.backgroundColor = .systemGray
        case .failed: symbol = "exclamationmark"; icon.backgroundColor = .systemRed
        case .prompt: symbol = "exclamationmark.bubble"; icon.backgroundColor = accent
        }
        icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold))

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        let detailLabel = UILabel()
        detailLabel.text = detail
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0
        detailLabel.isHidden = detail == nil

        let text = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        text.axis = .vertical
        text.spacing = 2
        let row = UIStackView(arrangedSubviews: [icon, text])
        row.alignment = .center
        row.spacing = 14
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 36),
            icon.heightAnchor.constraint(equalToConstant: 36),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])

        isAccessibilityElement = true
        accessibilityLabel = [title, detail].compactMap { $0 }.joined(separator: ". ")
        accessibilityTraits = style == .prompt ? .button : .staticText
        addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// The bar under the Dynamic Island while a recording runs: a red dot, the
/// time, and Stop.
final class RecordingPill: UIView {
    var onStop: (() -> Void)?
    private let timeLabel = UILabel()
    private let dot = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.11, alpha: 1)
        layer.cornerRadius = 22
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 6)

        dot.backgroundColor = .systemRed
        dot.layer.cornerRadius = 5
        timeLabel.textColor = .white
        timeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
        timeLabel.adjustsFontForContentSizeCategory = true
        update(seconds: 0)

        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .white
        config.baseForegroundColor = .black
        config.cornerStyle = .capsule
        config.title = L10n.string("recording.stop")
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
        let stop = UIButton(configuration: config)
        stop.accessibilityLabel = L10n.string("recording.stop.label")
        stop.addAction(UIAction { [weak self] _ in self?.onStop?() }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [dot, timeLabel, stop])
        row.alignment = .center
        row.spacing = 10
        row.setCustomSpacing(12, after: timeLabel)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 10),
            dot.heightAnchor.constraint(equalToConstant: 10),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
        timeLabel.isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Called with each frame. The dot blinks in step (no endless
    /// animation, which would keep the app from ever being idle).
    func update(seconds: TimeInterval) {
        let text = L10n.format("recording.time", Duration.clock(seconds))
        timeLabel.text = text
        timeLabel.accessibilityLabel = text
        if !UIAccessibility.isReduceMotionEnabled {
            dot.alpha = Int(seconds * 1.25) % 2 == 0 ? 1 : 0.35
        }
    }
}

enum Duration {
    /// `0:42`, `3:00`.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
