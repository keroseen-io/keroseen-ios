import UIKit

/// Where the floating button rests: its side, and how far above the lowest
/// place it can be (just above the app's bars). Kept per install.
struct ButtonPosition {
    var left = false
    var lift: CGFloat = 0

    /// As `UserDefaults` keeps it: the lift plus one, negative on the left (0 is nothing kept).
    var saved: Double { Double(lift + 1) * (left ? -1 : 1) }

    static func restore(_ saved: Double) -> ButtonPosition {
        guard saved.isFinite, saved != 0 else { return ButtonPosition() }
        return ButtonPosition(left: saved < 0, lift: max(0, CGFloat(abs(saved)) - 1))
    }

    /// Where it starts: where it was left, or, with nothing kept, the
    /// trailing side (the left in a right-to-left language).
    static func initial(saved: Double, rightToLeft: Bool) -> ButtonPosition {
        saved == 0 ? ButtonPosition(left: rightToLeft) : restore(saved)
    }
}

/// Where the floating button goes in the overlay: inside the safe area, clear
/// of the app's tab bars and toolbars and of the insets the app asks for.
struct ButtonPlacement {
    var bounds: CGRect
    var safe: CGRect
    /// `Keroseen.floatingButtonInsets`, each side 0 or more.
    let insets: UIEdgeInsets
    /// The top of the app's tab bars and toolbars along the bottom.
    var barTop: CGFloat?
    /// The top of the keyboard while it's up.
    var keyboardTop: CGFloat?

    init(bounds: CGRect, safe: CGRect, insets: UIEdgeInsets = .zero, barTop: CGFloat? = nil, keyboardTop: CGFloat? = nil) {
        func clean(_ v: CGFloat) -> CGFloat { v.isFinite ? max(0, v) : 0 }
        self.bounds = bounds
        self.safe = safe
        self.insets = UIEdgeInsets(top: clean(insets.top), left: clean(insets.left), bottom: clean(insets.bottom), right: clean(insets.right))
        self.barTop = barTop
        self.keyboardTop = keyboardTop
    }

    /// The lowest the button's shape comes: 12 pt above a bar, the app's own
    /// (its inset) or the keyboard, else 16 pt above the safe area.
    var floor: CGFloat {
        var y = safe.maxY - 16
        if insets.bottom > 0 { y = min(y, safe.maxY - insets.bottom - 12) }
        if let barTop { y = min(y, barTop - 12) }
        if let keyboardTop { y = min(y, keyboardTop - 12) }
        return y
    }

    var ceiling: CGFloat { safe.minY + insets.top + 8 }

    /// The shape's place: against its side, `lift` above the floor, never
    /// above the ceiling, and always inside the safe area, whatever the insets.
    func shape(_ size: CGSize, at position: ButtonPosition, margin: CGFloat) -> CGRect {
        var bottom = max(floor - position.lift, min(floor, ceiling + size.height))
        bottom = min(max(bottom, safe.minY + size.height), safe.maxY)
        var x = position.left ? safe.minX + insets.left + margin : safe.maxX - insets.right - margin - size.width
        x = max(safe.minX, min(x, safe.maxX - size.width))
        return CGRect(x: x, y: bottom - size.height, width: size.width, height: size.height)
    }

    /// Where a shape let go at `rect` rests: the nearer side, at its height,
    /// or on the floor when it's let go near it.
    func position(droppedAt rect: CGRect) -> ButtonPosition {
        let lift = min(floor - rect.maxY, floor - ceiling - rect.height)
        return ButtonPosition(left: rect.midX < bounds.midX, lift: lift < 24 ? 0 : lift)
    }

    /// The top of the app's bars along the bottom of `window`, in its
    /// coordinates: tab bars and toolbars (UIKit's and SwiftUI's, which from
    /// iOS 26 aren't all `UIToolbar`s), and bars the app declares with
    /// `additionalSafeAreaInsets`, as the innermost screen's safe area takes
    /// them in; and any other `UITabBar` or `UIToolbar` along the bottom and
    /// across most of the width (not one in a sidebar or the middle of a screen).
    @MainActor
    static func barTop(in window: UIWindow) -> CGFloat? {
        let bounds = window.bounds
        let none = bounds.maxY - 1
        var top = none
        var screen = window.rootViewController
        var depth = 0
        while let c = screen, depth < 32 {
            depth += 1
            var next: UIViewController?
            // A sheet that ends above the bottom (an iPad's form sheet) leaves
            // the bars under it in view.
            if let p = c.presentedViewController, !p.isBeingDismissed, reachesBottom(p, window) {
                next = p
            } else {
                let children = c.children
                var i = children.count
                while i > 0 {
                    i -= 1
                    if reachesBottom(children[i], window) {
                        next = children[i]
                        break
                    }
                }
            }
            if let next {
                screen = next
                continue
            }
            if let view = c.viewIfLoaded, view.safeAreaInsets.bottom > window.safeAreaInsets.bottom + 1 {
                let y = view.convert(CGPoint(x: 0, y: view.bounds.maxY - view.safeAreaInsets.bottom), to: window).y
                if y > bounds.midY, y < top { top = y }
            }
            break
        }
        // A bounded walk that skips lists, which hold no bars.
        var stack: [UIView] = [window]
        var budget = 4000
        while let view = stack.popLast(), budget > 0 {
            budget -= 1
            if view.isHidden || view.alpha < 0.01 || view is UITableView || view is UICollectionView { continue }
            if view is UITabBar || view is UIToolbar {
                let frame = view.convert(view.bounds, to: window)
                if frame.minY > bounds.midY, frame.minY < top, frame.width >= bounds.width / 2,
                   frame.maxY >= bounds.maxY - window.safeAreaInsets.bottom - 1 { top = frame.minY }
                continue
            }
            stack += view.subviews
        }
        return top < none ? top : nil
    }

    @MainActor
    private static func reachesBottom(_ c: UIViewController, _ window: UIWindow) -> Bool {
        guard let view = c.viewIfLoaded, view.window === window, !view.isHidden else { return false }
        return view.convert(view.bounds, to: window).maxY >= window.bounds.maxY - 1
    }
}

/// The floating button in one of its looks. Its frame is the hit area, 44
/// points or more; what shows is the plate (`.compact`, `.edge`) or the
/// button itself (`.branded`).
final class FloatingButtonView: UIButton {
    let kind: Keroseen.FloatingButton
    let plate = UIVisualEffectView()
    let glyph = UIImageView()
    private(set) var appliedStyle: AppButtonStyle?
    private(set) var side: CGFloat = 40
    var onDrag: ((UIPanGestureRecognizer) -> Void)?
    /// The side the edge tab is on.
    var dockedLeft = false {
        didSet { if dockedLeft != oldValue { setNeedsLayout() } }
    }
    /// The edge tab is at the screen's edge, so its plate runs past it. Not
    /// where the safe area stops short of the edge (landscape on an iPhone
    /// with a notch or Dynamic Island): there it's a rounded tab.
    var flush = true {
        didSet { if flush != oldValue { setNeedsLayout() } }
    }
    /// The alpha it rests at (faded or not), which a press dims for `.branded`.
    var restingAlpha: CGFloat = 1

    /// Reduce Transparency and Increase Contrast, which the tests set.
    static var reduceTransparency = { UIAccessibility.isReduceTransparencyEnabled }
    static var increaseContrast = { UIAccessibility.isDarkerSystemColorsEnabled }

    init(kind: Keroseen.FloatingButton, style: AppButtonStyle) {
        self.kind = kind
        super.init(frame: .zero)
        keroseenReportLabels()
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag(_:))))
        layer.shadowColor = UIColor.black.cgColor
        if kind == .branded {
            layer.shadowOpacity = 0.25
            layer.shadowRadius = 10
            layer.shadowOffset = CGSize(width: 0, height: 6)
            apply(style)
            return
        }
        layer.shadowOpacity = 0.14
        layer.shadowRadius = 5
        layer.shadowOffset = CGSize(width: 0, height: 2)
        plate.isUserInteractionEnabled = false
        plate.clipsToBounds = true
        addSubview(plate)
        glyph.contentMode = .center
        plate.contentView.addSubview(glyph)
        restyle()
        apply(style)
        NotificationCenter.default.addObserver(self, selector: #selector(restyle), name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The material, or a solid fill under Reduce Transparency.
    @objc func restyle() {
        let solid = Self.reduceTransparency()
        plate.effect = solid ? nil : Self.material
        plate.contentView.backgroundColor = solid ? .tertiarySystemBackground : nil
    }

    /// Liquid Glass from iOS 26, the thick system material before it.
    private static var material: UIVisualEffect {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return UIGlassEffect() }
        #endif
        return UIBlurEffect(style: .systemThickMaterial)
    }

    /// Settings › Branding: `.branded` takes its colour, size and icon;
    /// `.compact` and `.edge` its icon, in the app's colours. Not inlined:
    /// it's rare, and each copy costs the SDK binary.
    @inline(never)
    func apply(_ style: AppButtonStyle) {
        guard style != appliedStyle else { return }
        appliedStyle = style
        guard kind == .branded else { return drawIcon() }
        backgroundColor = ButtonArt.background(style)
        tintColor = ButtonArt.foreground(style)
        setImage(ButtonArt.icon(for: style), for: .normal)
        largeContentImage = ButtonArt.icon(for: style, size: Self.largeContentSize)
        side = ButtonArt.side(style)
        layer.cornerRadius = side / 2
    }

    /// The visible shape.
    var shapeSize: CGSize { kind == .edge ? CGSize(width: 26, height: 52) : CGSize(width: side, height: side) }
    /// From the side of the safe area: the tab sits on it.
    var margin: CGFloat { kind == .edge ? 0 : 16 }

    /// The hit area around the shape: the tab's reaches in from the edge.
    func frame(around shape: CGRect, left: Bool) -> CGRect {
        if kind == .edge { return CGRect(x: left ? shape.minX : shape.maxX - 44, y: shape.minY - 6, width: 44, height: shape.height + 12) }
        let pad = max(0, (44 - shape.width) / 2)
        return shape.insetBy(dx: -pad, dy: -pad)
    }

    /// The shape, in the button's own coordinates.
    var shapeRect: CGRect {
        let size = shapeSize
        let x = kind != .edge ? (bounds.width - size.width) / 2 : dockedLeft ? 0 : bounds.width - size.width
        return CGRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard kind != .branded else { return }
        let shape = shapeRect
        // The tab's plate runs past the screen's edge, so only its inner
        // corners show (Liquid Glass ignores `maskedCorners`).
        let past: CGFloat = kind == .edge && flush ? 14 : 0
        plate.frame = CGRect(x: shape.minX - (dockedLeft ? past : 0), y: shape.minY, width: shape.width + past, height: shape.height)
        glyph.frame = CGRect(x: dockedLeft ? past : 0, y: 0, width: shape.width, height: shape.height)
        plate.layer.cornerRadius = kind == .edge ? 12 : shape.width / 2
        layer.shadowPath = UIBezierPath(roundedRect: plate.frame, cornerRadius: plate.layer.cornerRadius).cgPath
    }

    /// Settings › Branding's icon on the plate, about 20 points (16 in the
    /// edge tab): a preset or an uploaded icon as a template the icon colour
    /// tints, or the keroseen mark with its keyline and base block in it.
    private func drawIcon() {
        let style = appliedStyle ?? .defaults
        let ink = tintColor.resolvedColor(with: traitCollection)
        glyph.image = ButtonArt.icon(for: style, size: kind == .edge ? 16 : 20, ink: ink)
        largeContentImage = ButtonArt.icon(for: style, size: Self.largeContentSize, ink: ink)
    }

    /// The icon drawn again for the Large Content Viewer, which shows it
    /// large: the presets and the logo are drawn, not scaled up.
    static let largeContentSize: CGFloat = 48

    /// The logo is drawn in the icon colour, so it's drawn again when that
    /// colour, or light and dark, changes. (A template is just tinted again.)
    /// On iOS 26 UIKit calls `tintColorDidChange` when a dynamic tint's
    /// appearance changes, which covers light and dark (FloatingButtonTests);
    /// `traitCollectionDidChange` is for earlier versions, not yet checked.
    override func tintColorDidChange() {
        super.tintColorDidChange()
        if kind != .branded, glyph.image?.renderingMode == .alwaysOriginal { drawIcon() }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if kind != .branded, glyph.image?.renderingMode == .alwaysOriginal,
           previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { drawIcon() }
    }

    override var isHighlighted: Bool {
        didSet {
            glyph.alpha = isHighlighted ? 0.45 : 1
            if kind == .branded { alpha = isHighlighted ? restingAlpha * 0.8 : restingAlpha }
        }
    }

    /// VoiceOver's activate opens the reporter, wherever the tab's centre is.
    override func accessibilityActivate() -> Bool {
        sendActions(for: .touchUpInside)
        return true
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) { onDrag?(pan) }

    /// The icon's colour: the app's accent, else its window's tint, else
    /// keroseen blue; the label colour where that wouldn't stand out from
    /// the plate (under 3:1, WCAG 1.4.11), as a navy accent in dark mode.
    static func iconColor(accent: UIColor?, window: UIWindow?) -> UIColor {
        let tint = accent ?? window?.tintColor ?? Theme.keroseenBlue
        return UIColor { traits in
            let dark = traits.userInterfaceStyle == .dark
            let color = tint.resolvedColor(with: traits)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            return Contrast.ratio(Contrast.luminance(r, g, b), dark ? 0.03 : 0.9) < 3 ? (dark ? .white : .black) : color
        }
    }
}
