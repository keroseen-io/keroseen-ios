import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The screens a reporter visited and the taps they made, oldest first.
///
/// Screens come from `.keroseenScreen(_:)` (SwiftUI) and
/// `Keroseen.trackScreen(_:)` (UIKit, and a binding's screens), and, without
/// any hook, from the top view controller whenever the reporter taps and when
/// a report starts, except in an app a binding started (`namedByBinding`).
@MainActor
final class ScreenTrail {
    struct Screen: Equatable {
        var name: String
        var title: String?
        var at: Date
    }

    static let capacity = 60
    static let unnamed = "Unnamed screen"

    var bundleId: String = Bundle.main.bundleIdentifier ?? "unknown"
    var trackAutomatically = true
    /// A binding (React Native, Flutter) names every screen (`track`): its
    /// app is one view controller, the framework's, so no view controller is
    /// ever a screen, and before the binding names one it's "Unnamed screen".
    var namedByBinding = false
    var recordTaps = true
    private(set) var steps: [ReproStep] = []
    private var visibleSwiftUI: [(id: UUID, screen: Screen)] = []
    private var lastTracked: Screen?
    private var lastAutomatic: Screen?
    /// Set when the app names a screen; the next top view controller seen
    /// is taken to be that screen, so its class name doesn't replace the
    /// app's name for it.
    private var awaitingTrackedController = false

    // MARK: Screens

    func track(_ name: String, title: String?, at date: Date = Date()) {
        let screen = Screen(name: Self.clean(name), title: title.map(Self.clean), at: date)
        guard !screen.name.isEmpty else { return }
        lastTracked = screen
        awaitingTrackedController = true
        appendNavigate(screen)
    }

    func swiftUIAppeared(_ id: UUID, name: String, title: String?, at date: Date = Date()) {
        let screen = Screen(name: Self.clean(name), title: title.map(Self.clean), at: date)
        guard !screen.name.isEmpty else { return }
        visibleSwiftUI.removeAll { $0.id == id }
        visibleSwiftUI.append((id, screen))
        appendNavigate(screen)
    }

    func swiftUIDisappeared(_ id: UUID) {
        visibleSwiftUI.removeAll { $0.id == id }
    }

    /// The screen a report is about: the newest explicit screen still on
    /// screen, else the top view controller, else "Unnamed screen".
    /// `named`: only the screens the app named.
    func current(in window: UIWindow?, named: Bool = false) -> Screen {
        let candidates = [visibleSwiftUI.last?.screen, lastTracked, named ? nil : lastAutomatic].compactMap { $0 }
        if let newest = candidates.max(by: { $0.at < $1.at }) { return newest }
        if !namedByBinding, let window, let name = Self.topScreenName(in: window) { return Screen(name: name, title: nil, at: Date()) }
        return Screen(name: Self.unnamed, title: nil, at: Date())
    }

    /// Records the top view controller as a screen if it changed.
    func noteTopViewController(in window: UIWindow) {
        guard trackAutomatically, !namedByBinding, let name = Self.topScreenName(in: window) else { return }
        if awaitingTrackedController, let tracked = lastTracked {
            awaitingTrackedController = false
            lastAutomatic = Screen(name: name, title: nil, at: tracked.at) // the same screen, no newer
            return
        }
        guard name != lastAutomatic?.name else { return }
        let screen = Screen(name: name, title: nil, at: Date())
        lastAutomatic = screen
        if steps.last(where: { $0.type == .navigate })?.url == appScreenURL(bundleId: bundleId, screenName: name) { return }
        appendNavigate(screen)
    }

    // MARK: Taps

    func recordTap(at point: CGPoint, label: String?, in window: UIWindow, at date: Date = Date()) {
        guard recordTaps else { return }
        noteTopViewController(in: window)
        let screen = current(in: window)
        let position = "(\(Int(point.x.rounded())), \(Int(point.y.rounded())))"
        let description: String
        let target: String
        if let label {
            description = "Tapped \u{201C}\(label)\u{201D}"
            target = "\u{201C}\(label)\u{201D} at \(position)"
        } else {
            description = "Tapped at \(position)"
            target = position
        }
        append(ReproStep(type: .click, description: description, target: target,
                         url: appScreenURL(bundleId: bundleId, screenName: screen.name), timestamp: ISOTime.string(date)))
    }

    /// The screen the app named (`.keroseenScreen`, `trackScreen`) while it's
    /// the newest seen, for KeroseenDiagnostics: never a view controller's
    /// title, which can hold what's on screen.
    var named: String? {
        let name = current(in: nil, named: true).name
        return name == Self.unnamed ? nil : name
    }

    var screenCount: Int { steps.filter { $0.type == .navigate }.count }
    var tapCount: Int { steps.filter { $0.type == .click }.count }

    // MARK: Helpers

    private func appendNavigate(_ screen: Screen) {
        let url = appScreenURL(bundleId: bundleId, screenName: screen.name)
        if let last = steps.last, last.type == .navigate, last.url == url { return }
        append(ReproStep(type: .navigate, description: "Opened \(screen.name)", target: nil, url: url, timestamp: ISOTime.string(screen.at)))
    }

    private func append(_ step: ReproStep) {
        steps.append(step)
        if steps.count > Self.capacity { steps.removeFirst(steps.count - Self.capacity) }
    }

    private static func clean(_ s: String) -> String {
        String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
    }

    /// The visible view controller's title, or its class name without the
    /// module and generic parameters. SwiftUI hosting controllers have no
    /// useful name, so they're skipped (use `.keroseenScreen`).
    static func topScreenName(in window: UIWindow) -> String? {
        guard let top = topViewController(window.rootViewController) else { return nil }
        if let title = top.navigationItem.title ?? top.title, !title.isEmpty { return title }
        let type = String(describing: Swift.type(of: top))
        let base = type.split(separator: "<").first.map(String.init) ?? type
        if base.contains("HostingController") || base.hasPrefix("_") || base.hasPrefix("UI") { return nil }
        return base.replacingOccurrences(of: "ViewController", with: "").replacingOccurrences(of: "Controller", with: "").nonEmpty ?? base
    }

    static func topViewController(_ root: UIViewController?) -> UIViewController? {
        var current = root
        var depth = 0
        while let vc = current, depth < 32 {
            depth += 1
            if let presented = vc.presentedViewController, !presented.isBeingDismissed {
                current = presented
            } else if let nav = vc as? UINavigationController, let visible = nav.visibleViewController {
                current = visible
            } else if let tab = vc as? UITabBarController, let selected = tab.selectedViewController {
                current = selected
            } else if let split = vc as? UISplitViewController, let last = split.viewControllers.last, last !== vc {
                current = last
            } else {
                return vc
            }
        }
        return current
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Taps

/// Watches touches on a host window without taking part: it never
/// recognises, never cancels or delays touches, and never blocks another
/// recogniser. It reports where a tap ended and what was under it, when a
/// finger starts moving content (once a touch), and when a touch ends.
final class TapObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onTap: ((CGPoint, UIView?) -> Void)?
    var onMove: ((UIView?) -> Void)?
    var onEnd: (() -> Void)?
    private var start: CGPoint?
    private var moved = false

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let touch = touches.first, event.allTouches?.count == 1 else {
            start = nil
            return
        }
        start = touch.location(in: view)
        moved = false
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        if let start, !moved, let touch = touches.first {
            let p = touch.location(in: view)
            if hypot(p.x - start.x, p.y - start.y) > 12 {
                moved = true
                onMove?(touch.view)
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        if start != nil, !moved, let touch = touches.first {
            onTap?(touch.location(in: view), touch.view)
        }
        start = nil
        state = .failed
        onEnd?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        start = nil
        state = .failed
        onEnd?()
    }

    override func reset() {
        super.reset()
        start = nil
        moved = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { true }
}

/// What to record for a tap.
enum TapDecision: Equatable {
    /// Nothing: it was on something private, so not even its position is kept.
    case skip
    case record(label: String?)
}

/// Decides what a tap records, without ever reading typed text, and
/// without a label or position that could give away something masked.
@MainActor
enum TapLabel {
    static func decide(hit: UIView?, at point: CGPoint, in window: UIWindow, rules: MaskRules) -> TapDecision {
        if let hit, hit.keroseenPrivate || hit.keroseenIsInsidePrivate { return .skip }
        // The same scan a screenshot uses, in window coordinates.
        let scan = MaskScanner.scan(window, rules: rules, extraRegions: PrivateRegions.shared.all)
        if scan.failClosed || scan.privateRects.contains(where: { $0.contains(point) }) { return .skip }
        func touchesMask(_ frame: CGRect) -> Bool {
            let inner = frame.insetBy(dx: 1, dy: 1)
            return scan.rects.contains { $0.intersects(inner) }
        }

        var view = hit
        var depth = 0
        while let current = view, current !== window, depth < 40 {
            depth += 1
            if current is UITextField || current is UITextView { return .record(label: "Text field") }
            // Any view with a label counts: without VoiceOver running, UIKit
            // may not report its controls as accessibility elements.
            if let label = current.accessibilityLabel, !label.isEmpty {
                // keroseen's own button, in a menu where it isn't masked.
                if label == ownLabel { return .skip }
                // A cell's label joins its subviews' labels: if anything in it
                // is masked, the label could carry it.
                return .record(label: touchesMask(current.convert(current.bounds, to: window)) ? nil : trimmed(label))
            }
            view = current.superview
        }
        // SwiftUI draws many controls inside one view: ask its accessibility
        // elements, looking only a little way down.
        let screen = window.screen.coordinateSpace
        if let hit, let found = accessibilityElement(in: hit, at: window.convert(point, to: screen), budget: 300) {
            if found.label == ownLabel { return .skip }
            let frame = window.convert(found.frame, from: screen)
            return .record(label: touchesMask(frame) ? nil : trimmed(found.label))
        }
        return .record(label: nil)
    }

    /// "Report a problem": a tap on keroseen's own button isn't the app's.
    private static var ownLabel: String { L10n.string("button.report") }

    private static func trimmed(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > 80 ? String(t.prefix(80)) + "…" : t
    }

    private static func accessibilityElement(in root: NSObject, at screenPoint: CGPoint, budget: Int) -> (label: String, frame: CGRect)? {
        var remaining = budget
        var best: (label: String, frame: CGRect, area: CGFloat)?
        var stack: [(NSObject, Int)] = [(root, 0)]
        while let (node, depth) = stack.popLast(), remaining > 0 {
            remaining -= 1
            if node !== root, node.isAccessibilityElement {
                let frame = node.accessibilityFrame
                if frame.contains(screenPoint), let label = node.accessibilityLabel, !label.isEmpty,
                   !node.accessibilityTraits.contains(.keyboardKey) {
                    let area = frame.width * frame.height
                    if best == nil || area < best!.area { best = (label, frame, area) }
                }
                continue
            }
            guard depth < 12, let elements = node.accessibilityElements else { continue }
            for case let element as NSObject in elements { stack.append((element, depth + 1)) }
        }
        return best.map { ($0.label, $0.frame) }
    }
}
