import SwiftUI
import UIKit
import XCTest
@testable import Keroseen

/// The floating button's styles in a real scene: their shapes and targets,
/// where they sit against real tab bars, toolbars and SwiftUI's `TabView`,
/// dragging and remembering, fading while content moves, Reduce Motion and
/// Reduce Transparency, VoiceOver, that they're never in a screenshot, and
/// `KeroseenReportButton` in an app's own bar.
@MainActor
final class FloatingButtonTests: XCTestCase {
    private var overlay: OverlayController!
    /// The app's window a test shows, with its bars.
    private var window: UIWindow?
    private var previousKey: UIWindow?
    private var root: URL!
    private var engine: Engine?
    /// Another SDK's window, above the app.
    private var foreign: UIWindow?
    private var savedPosition: Any?
    private static let positionKey = "io.keroseen.buttonPosition"

    override func setUp() async throws {
        try await super.setUp()
        previousKey = Hosted.scene.windows.first { $0.isKeyWindow }
        overlay = OverlayController(scene: Hosted.scene)
        root = Hosted.temporaryRoot(name)
        HostedAPI.reset()
        savedPosition = UserDefaults.standard.object(forKey: Self.positionKey)
        UserDefaults.standard.removeObject(forKey: Self.positionKey)
    }

    override func tearDown() async throws {
        overlay.window.isHidden = true
        overlay = nil
        window?.isHidden = true
        window = nil
        previousKey?.makeKey()
        Engine.shared = nil
        Hosted.tearDown(engine)
        engine = nil
        FloatingButtonView.reduceTransparency = { UIAccessibility.isReduceTransparencyEnabled }
        OverlayController.reduceMotion = { UIAccessibility.isReduceMotionEnabled }
        OverlayController.stillDelay = 1
        OverlayController.watchInterval = 1
        FloatingButtonView.increaseContrast = { UIAccessibility.isDarkerSystemColorsEnabled }
        Engine.menuWaitLimit = 0.6
        OverlayController.sceneState = { $0?.activationState ?? .unattached }
        foreign?.isHidden = true
        foreign = nil
        if let savedPosition { UserDefaults.standard.set(savedPosition, forKey: Self.positionKey) } else { UserDefaults.standard.removeObject(forKey: Self.positionKey) }
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private var view: UIView { overlay.window.rootViewController!.view }
    private var safe: CGRect { view.safeAreaLayoutGuide.layoutFrame }

    /// Shows `controller` as the app's key window, as an app's screen.
    private func host(_ controller: UIViewController) async {
        let w = UIWindow(windowScene: Hosted.scene)
        w.frame = Hosted.scene.coordinateSpace.bounds
        w.rootViewController = controller
        w.makeKeyAndVisible()
        window = w
        await Hosted.settle(0.6)
    }

    private func show(_ kind: Keroseen.FloatingButton) -> FloatingButtonView? {
        overlay.kind = kind
        overlay.setButtonVisible(true)
        view.layoutIfNeeded()
        return overlay.button
    }

    /// The compact button's shape: its 40 points inside the 44-point target.
    private func shape(_ button: FloatingButtonView) -> CGRect { button.convert(button.shapeRect, to: view) }

    private func frameOnScreen(_ bar: UIView) -> CGRect { bar.convert(bar.bounds, to: nil) }

    /// An iPhone's layout: a tab bar along the bottom, and the middle of a
    /// narrow screen. An iPad's tab bar is at the top.
    private func skipOnPad() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "an iPhone's layout")
    }

    private func tabBarController() -> UITabBarController {
        let tabs = UITabBarController()
        let nav = UINavigationController(rootViewController: UIViewController())
        nav.tabBarItem = UITabBarItem(title: "Shop", image: UIImage(systemName: "bag"), tag: 0)
        let other = UIViewController()
        other.tabBarItem = UITabBarItem(title: "Race days", image: UIImage(systemName: "calendar"), tag: 1)
        tabs.viewControllers = [nav, other]
        return tabs
    }

    // MARK: Styles

    func testEachStyleHasItsShapeAndA44PointTarget() async throws {
        await host(UIViewController())
        let compact = try XCTUnwrap(show(.compact))
        XCTAssertEqual(compact.frame.size, CGSize(width: 44, height: 44))
        XCTAssertEqual(compact.plate.frame.size, CGSize(width: 40, height: 40))
        XCTAssertEqual(compact.plate.layer.cornerRadius, 20)
        XCTAssertNotNil(compact.plate.effect, "frosted glass")
        XCTAssertNil(compact.backgroundColor, "not Settings › Branding's colour")
        XCTAssertNotNil(compact.glyph.image)
        XCTAssertEqual(shape(compact).maxY, safe.maxY - 16, accuracy: 0.5, "16 points above the safe area, with no bars")
        XCTAssertEqual(shape(compact).maxX, safe.maxX - 16, accuracy: 0.5, "on the right, 16 points in")

        let edge = try XCTUnwrap(show(.edge))
        XCTAssertNil(compact.superview, "a new style replaces the button")
        XCTAssertEqual(edge.frame.size, CGSize(width: 44, height: 64), "a target bigger than the tab")
        let tab = shape(edge)
        XCTAssertEqual(tab.size, CGSize(width: 26, height: 52))
        XCTAssertEqual(tab.maxX, safe.maxX, accuracy: 0.5, "on the edge")
        XCTAssertEqual(edge.frame.maxX, safe.maxX, accuracy: 0.5)
        XCTAssertGreaterThan(edge.convert(edge.plate.frame, to: view).maxX, view.bounds.maxX, "its plate runs past the edge, so only its inner corners show")

        let branded = try XCTUnwrap(show(.branded))
        XCTAssertEqual(branded.frame.size, CGSize(width: 58, height: 58), "today's look, from Settings › Branding")
        XCTAssertEqual(branded.backgroundColor, HexColor.color(AppButtonStyle.defaults.color))
        overlay.appAccent = .systemPink
        overlay.refreshPlacement()
        XCTAssertEqual(branded.tintColor, .white, "Branding's icon colour, not the app's accent")
        XCTAssertNil(branded.plate.superview)
        overlay.buttonStyle = AppButtonStyle(color: "#22C55E", small: true, icon: .chat, iconPNG: nil)
        XCTAssertEqual(branded.frame.size, CGSize(width: 44, height: 44), "a new size is placed at once")
        XCTAssertEqual(branded.frame.maxX, safe.maxX - 16, accuracy: 0.5)

        overlay.kind = .off
        overlay.setButtonVisible(true)
        XCTAssertNil(overlay.button, ".off shows none")
        XCTAssertTrue(overlay.window.isHidden)
    }

    func testReduceTransparencyGivesASolidFill() async throws {
        FloatingButtonView.reduceTransparency = { true }
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        XCTAssertNil(button.plate.effect, "no material")
        XCTAssertEqual(button.plate.contentView.backgroundColor, .tertiarySystemBackground, "a solid fill, light or dark")

        // Switched off in Settings while the app runs.
        FloatingButtonView.reduceTransparency = { false }
        NotificationCenter.default.post(name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        XCTAssertNotNil(button.plate.effect)
        XCTAssertNil(button.plate.contentView.backgroundColor)
    }

    // MARK: Placement

    func testItSitsAboveATabBarAndMovesWhenTheBarGoes() async throws {
        try skipOnPad()
        let tabs = UITabBarController()
        let nav = UINavigationController(rootViewController: UIViewController())
        nav.tabBarItem = UITabBarItem(title: "Shop", image: UIImage(systemName: "bag"), tag: 0)
        let other = UIViewController()
        other.tabBarItem = UITabBarItem(title: "Race days", image: UIImage(systemName: "calendar"), tag: 1)
        tabs.viewControllers = [nav, other]
        await host(tabs)
        let button = try XCTUnwrap(show(.compact))
        let bar = frameOnScreen(tabs.tabBar)
        XCTAssertGreaterThan(bar.minY, view.bounds.midY)
        XCTAssertEqual(shape(button).maxY, bar.minY - 12, accuracy: 0.5, "12 points above the tab bar")

        // A pushed screen hides the bar: after the touch that pushed it, the button goes down.
        let detail = UIViewController()
        detail.hidesBottomBarWhenPushed = true
        nav.pushViewController(detail, animated: true)
        overlay.touchEnded()
        await Hosted.wait("the button to move down", timeout: 3) { abs(self.shape(button).maxY - (self.safe.maxY - 16)) < 0.5 }
        // And back up when it's popped.
        nav.popViewController(animated: true)
        overlay.touchEnded()
        await Hosted.wait("the button to move up", timeout: 3) { abs(self.shape(button).maxY - (bar.minY - 12)) < 0.5 }
    }

    func testItSitsAboveSwiftUIsTabView() async throws {
        try skipOnPad()
        await host(UIHostingController(rootView: TabView {
            Text("Shop").tabItem { Label("Shop", systemImage: "bag") }
            Text("Race days").tabItem { Label("Race days", systemImage: "calendar") }
        }))
        let button = try XCTUnwrap(show(.compact))
        let bar = try XCTUnwrap(Hosted.views(UITabBar.self, in: window).first { !$0.isHidden }, "SwiftUI's TabView is a UITabBar")
        XCTAssertEqual(shape(button).maxY, frameOnScreen(bar).minY - 12, accuracy: 0.5)
    }

    /// From iOS 26 a navigation controller's toolbar isn't a `UIToolbar` in
    /// the window, so the screen's safe area says where it is.
    func testItSitsAboveAToolbar() async throws {
        let screen = UIViewController()
        screen.toolbarItems = [UIBarButtonItem(systemItem: .add)]
        let nav = UINavigationController(rootViewController: screen)
        nav.isToolbarHidden = false
        await host(nav)
        let button = try XCTUnwrap(show(.edge))
        let barTop = screen.view.bounds.maxY - screen.view.safeAreaInsets.bottom
        XCTAssertGreaterThan(screen.view.safeAreaInsets.bottom, try XCTUnwrap(window).safeAreaInsets.bottom, "the toolbar is in the screen's safe area")
        XCTAssertEqual(shape(button).maxY, barTop - 12, accuracy: 0.5)
    }

    func testItSitsAboveSwiftUIsBottomToolbar() async throws {
        await host(UIHostingController(rootView: NavigationView {
            Color.blue.toolbar { ToolbarItem(placement: .bottomBar) { Button("Share") {} } }
        }.navigationViewStyle(.stack)))
        let button = try XCTUnwrap(show(.compact))
        XCTAssertLessThan(shape(button).maxY, safe.maxY - 40, "above the bar, not on it")
        XCTAssertEqual(try XCTUnwrap(overlay.barTop) - 12, shape(button).maxY, accuracy: 0.5)
    }

    /// An app's own bar, declared in the safe area, is kept clear without
    /// `floatingButtonInsets`.
    func testItSitsAboveABarTheAppAddsToTheSafeArea() async throws {
        let screen = UIViewController()
        screen.additionalSafeAreaInsets.bottom = 70
        await host(screen)
        let button = try XCTUnwrap(show(.compact))
        XCTAssertEqual(shape(button).maxY, safe.maxY - 70 - 12, accuracy: 0.5)
    }

    func testABarInsideAListIsntABottomBar() async throws {
        let list = UITableViewController(style: .plain)
        await host(list)
        let toolbar = UIToolbar(frame: CGRect(x: 0, y: list.view.bounds.maxY - 120, width: 300, height: 44))
        list.tableView.addSubview(toolbar)
        let button = try XCTUnwrap(show(.compact))
        XCTAssertEqual(shape(button).maxY, safe.maxY - 16, accuracy: 0.5, "a list scrolls its content, so nothing in it is a bar")
    }

    func testTheAppsInsetKeepsItClearOfItsOwnFloatingBar() async throws {
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        overlay.insets = UIEdgeInsets(top: 0, left: 0, bottom: 64, right: 0)
        XCTAssertEqual(shape(button).maxY, safe.maxY - 64 - 12, accuracy: 0.5, "12 points above the app's own bar")
        overlay.insets = .zero
        XCTAssertEqual(shape(button).maxY, safe.maxY - 16, accuracy: 0.5)
    }

    func testTheTipSitsAboveTheButton() async throws {
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        overlay.showTip("Tap the button to report a problem")
        view.layoutIfNeeded()
        let tip = try XCTUnwrap(Hosted.views(PaddedLabel.self, in: view).first)
        XCTAssertEqual(tip.frame.maxY, button.frame.minY - 12, accuracy: 0.5)
    }

    // MARK: Dragging

    func testADraggedButtonSettlesOnTheNearerSideWithinTheScreen() async throws {
        try skipOnPad()
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        var moved: [ButtonPosition] = []
        overlay.onButtonMoved = { moved.append($0) }

        // Up 300 and well to the left: the left side, 300 points up.
        ScriptedPan().drive(button, "drag:", steps: [(.began, .zero), (.changed, CGPoint(x: -300, y: -300)), (.ended, CGPoint(x: -300, y: -300))])
        XCTAssertEqual(moved.map(\.saved), [ButtonPosition(left: true, lift: 300).saved])
        XCTAssertEqual(shape(button).minX, safe.minX + 16, accuracy: 0.5)
        XCTAssertEqual(shape(button).maxY, safe.maxY - 16 - 300, accuracy: 0.5)

        // Far up and off the screen: it stays inside the top, so it can't be lost.
        ScriptedPan().drive(button, "drag:", steps: [(.began, .zero), (.changed, CGPoint(x: 0, y: -3000)), (.cancelled, CGPoint(x: 0, y: -3000))])
        XCTAssertEqual(shape(button).minY, safe.minY + 8, accuracy: 0.5)
        XCTAssertTrue(view.bounds.contains(button.frame))

        // Right of the middle and near the bottom: it snaps back to its place.
        let toRight = view.bounds.midX + 30 - button.center.x
        ScriptedPan().drive(button, "drag:", steps: [(.began, .zero), (.changed, CGPoint(x: toRight, y: 4000)), (.ended, CGPoint(x: toRight, y: 4000))])
        XCTAssertEqual(moved.last?.saved, ButtonPosition(left: false, lift: 0).saved)
        XCTAssertEqual(shape(button).maxX, safe.maxX - 16, accuracy: 0.5)
        XCTAssertEqual(shape(button).maxY, safe.maxY - 16, accuracy: 0.5)
    }

    func testTheEdgeTabDocksFlushToTheSideItsLeftOn() async throws {
        try skipOnPad()
        await host(UIViewController())
        let tab = try XCTUnwrap(show(.edge))
        ScriptedPan().drive(tab, "drag:", steps: [(.began, .zero), (.changed, CGPoint(x: -300, y: -200)), (.ended, CGPoint(x: -300, y: -200))])
        tab.layoutIfNeeded()
        XCTAssertTrue(tab.dockedLeft)
        XCTAssertEqual(shape(tab).minX, safe.minX, accuracy: 0.5, "flush with the left edge")
        XCTAssertEqual(tab.frame.minX, safe.minX, accuracy: 0.5, "and its target reaches in from it")
        XCTAssertLessThan(tab.convert(tab.plate.frame, to: view).minX, view.bounds.minX)
        XCTAssertEqual(tab.glyph.convert(tab.glyph.bounds, to: view).midX, shape(tab).midX, accuracy: 0.5, "the icon is on the visible tab")
    }

    // MARK: Fading

    private final class Scroller: UIScrollView {
        var coasting = false
        override var isDecelerating: Bool { coasting }
    }

    func testItFadesWhileContentMovesAndComesBackOnceStill() async throws {
        OverlayController.stillDelay = 0.5
        OverlayController.reduceMotion = { false }
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        let scroller = Scroller(frame: view.bounds)
        let row = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 44))
        scroller.addSubview(row)
        window?.addSubview(scroller)

        overlay.contentMoved(row)
        XCTAssertTrue(overlay.isFaded)
        XCTAssertEqual(button.alpha, 0.3, accuracy: 0.01, "down to 30%")
        XCTAssertNotNil(button.layer.animation(forKey: "opacity"), "it fades rather than snaps")

        // The finger lifts while the list coasts: it stays faded.
        scroller.coasting = true
        overlay.touchEnded()
        await Hosted.settle(1)
        XCTAssertTrue(overlay.isFaded, "still faded while the content moves on its own")

        scroller.coasting = false
        await Hosted.wait("the button to come back", timeout: 3) { !self.overlay.isFaded }
        XCTAssertEqual(button.alpha, 1)

        // A tap that moves nothing leaves it as it is; it's tappable throughout.
        overlay.touchEnded()
        XCTAssertFalse(overlay.isFaded)
        overlay.contentMoved(row)
        let hit = overlay.window.hitTest(CGPoint(x: button.frame.midX, y: button.frame.midY), with: nil)
        XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true, "a faded button still takes a tap")
    }

    func testUnderReduceMotionItSnapsInsteadOfFading() async throws {
        OverlayController.stillDelay = 0.25
        OverlayController.reduceMotion = { true }
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        overlay.contentMoved(nil)
        XCTAssertEqual(button.alpha, 0.3, accuracy: 0.001)
        XCTAssertNil(button.layer.animation(forKey: "opacity"), "no fade")
        overlay.touchEnded()
        await Hosted.wait("the button to come back", timeout: 3) { !self.overlay.isFaded }
        XCTAssertEqual(button.alpha, 1)
        XCTAssertNil(button.layer.animation(forKey: "opacity"))
    }

    // MARK: Colour and VoiceOver

    func testTheIconTakesTheAppsAccentOrTintAndTheAppsLightOrDark() async throws {
        let screen = UIViewController()
        await host(screen)
        window?.tintColor = .systemPurple
        let button = try XCTUnwrap(show(.compact))
        let traits = UITraitCollection(userInterfaceStyle: .light)
        XCTAssertEqual(button.tintColor.resolvedColor(with: traits), UIColor.systemPurple.resolvedColor(with: traits), "the window's tint")
        overlay.appAccent = .systemPink
        overlay.refreshPlacement()
        XCTAssertEqual(button.tintColor.resolvedColor(with: traits), UIColor.systemPink.resolvedColor(with: traits), "the app's accentColor")
        XCTAssertEqual(button.glyph.tintColor.resolvedColor(with: traits), UIColor.systemPink.resolvedColor(with: traits))

        // An app that keeps itself dark keeps its button dark too.
        screen.overrideUserInterfaceStyle = .dark
        overlay.refreshPlacement()
        XCTAssertEqual(overlay.window.overrideUserInterfaceStyle, .dark)
        screen.overrideUserInterfaceStyle = .light
        overlay.refreshPlacement()
        XCTAssertEqual(overlay.window.overrideUserInterfaceStyle, .light)
    }

    func testEveryStyleWorksWithVoiceOverAndTheLargeContentViewer() async throws {
        await host(UIViewController())
        var taps = 0
        overlay.onButtonTap = { taps += 1 }
        for kind in [Keroseen.FloatingButton.compact, .edge, .branded] {
            let button = try XCTUnwrap(show(kind))
            // A UIButton, so a button to VoiceOver (UIKit gives it the trait
            // once VoiceOver runs).
            XCTAssertEqual(button.accessibilityLabel, "Report a problem", "\(kind)")
            XCTAssertEqual(button.accessibilityHint, "Opens a form to send the app's team a screenshot and a note.")
            XCTAssertTrue(button.showsLargeContentViewer)
            XCTAssertEqual(button.largeContentTitle, "Report a problem")
            XCTAssertNotNil(button.largeContentImage)
            XCTAssertTrue(button.interactions.contains { $0 is UILargeContentViewerInteraction })
            XCTAssertGreaterThanOrEqual(min(button.frame.width, button.frame.height), 44, "a 44-point target")
            XCTAssertTrue(view.bounds.contains(button.accessibilityFrame.offsetBy(dx: -overlay.window.frame.minX, dy: -overlay.window.frame.minY)),
                          "VoiceOver's frame is on screen")
            // VoiceOver's double tap.
            let before = taps
            XCTAssertTrue(button.accessibilityActivate())
            XCTAssertEqual(taps, before + 1, "\(kind): activate opens the reporter")
        }
        // The edge tab's target: on the tab and just inside it.
        let tab = try XCTUnwrap(show(.edge))
        for x in [tab.frame.maxX - 4, tab.frame.minX + 4] {
            let hit = overlay.window.hitTest(CGPoint(x: x, y: tab.frame.midY), with: nil)
            XCTAssertTrue(hit === tab || hit?.isDescendant(of: tab) == true, "x = \(x)")
        }
    }

    // MARK: Never in a report

    /// The overlay is its own window, which a capture never draws: whatever
    /// the style, the app's screen shows where the button is.
    func testNoStyleIsEverInAScreenshot() async throws {
        let screen = UIViewController()
        screen.view.backgroundColor = UIColor(red: 0, green: 0, blue: 1, alpha: 1)
        await host(screen)
        let w = try XCTUnwrap(window)
        for kind in [Keroseen.FloatingButton.compact, .edge, .branded] {
            let button = try XCTUnwrap(show(kind))
            await Hosted.settle(0.2)
            XCTAssertFalse(overlay.window.isHidden)
            let pixels = Pixels(ScreenCapture.capture(w, rules: .strict, scale: 2).image)
            let area = button.convert(button.bounds, to: w)
            XCTAssertGreaterThan(pixels.total(in: area), 0)
            XCTAssertEqual(pixels.count(in: area) { !Pixels.isMarkerBlue($0, $1, $2) }, 0, "\(kind): only the app's blue where the button is")
        }
    }

    /// The SwiftUI `KeroseenReportButton` in an app's navigation bar is
    /// masked: a report shows no keroseen controls.
    func testKeroseenReportButtonInANavigationBarIsMasked() async throws {
        await host(UIHostingController(rootView: NavigationView {
            Color(red: 0, green: 0, blue: 1).ignoresSafeArea()
                .navigationTitle("Race days")
                .toolbar { ToolbarItem(placement: .navigationBarLeading) { KeroseenReportButton() } }
        }.navigationViewStyle(.stack)))
        let w = try XCTUnwrap(window)
        let marker = try XCTUnwrap(Hosted.views(PrivateMarkerView.self, in: w).first, "the button carries a private marker")
        let rect = marker.convert(marker.bounds, to: w)
        XCTAssertGreaterThanOrEqual(rect.width, 44, "grown to cover the bar's glass circle: \(rect)")
        XCTAssertGreaterThanOrEqual(rect.height, 42)
        XCTAssertLessThan(rect.maxY, 160, "in the navigation bar: \(rect)")
        let frame = ScreenCapture.capture(w, rules: .strict, scale: 2)
        XCTAssertFalse(frame.failedClosed)
        XCTAssertTrue(frame.masks.contains { $0.contains(rect.insetBy(dx: 1, dy: 1)) })
        let pixels = Pixels(frame.image)
        XCTAssertEqual(pixels.count(in: rect.insetBy(dx: 2, dy: 2)) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "a grey block where it is")
        XCTAssertGreaterThan(pixels.count(Pixels.isMarkerBlue), 1000, "and the app's screen around it")
    }

    func testTheUIKitBarButtonIsTheGlyphInTheBarsTintAndMasked() async throws {
        let screen = UIViewController()
        screen.view.backgroundColor = .systemBackground
        let item = UIBarButtonItem.keroseenReport()
        screen.navigationItem.leftBarButtonItem = item
        await host(UINavigationController(rootViewController: screen))
        let w = try XCTUnwrap(window)
        let button = try XCTUnwrap(item.customView as? UIButton)
        XCTAssertEqual(button.window, w)
        XCTAssertTrue(button.keroseenPrivate)
        XCTAssertNotNil(button.image(for: .normal))
        XCTAssertEqual(button.accessibilityLabel, "Report a problem")
        XCTAssertNotNil(button.accessibilityHint)
        XCTAssertTrue(button.showsLargeContentViewer)
        XCTAssertGreaterThanOrEqual(button.bounds.width, 44, "the bar sets its height")
        let rect = button.convert(button.bounds, to: w)
        XCTAssertTrue(MaskScanner.scan(w, rules: .strict).rects.contains { $0.contains(rect) })

        let action = UIAction.keroseenReport()
        XCTAssertEqual(action.title, "Report a problem")
        XCTAssertNotNil(action.image)
    }

    // MARK: After the review

    /// A bar that appears without a touch: the root swapped for a tab bar
    /// controller, a toolbar shown from code. The button looks about once a
    /// second while it shows, and not while it's hidden.
    func testItMovesAboveABarThatAppearsWithoutATouch() async throws {
        try skipOnPad()
        OverlayController.watchInterval = 0.3
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        XCTAssertTrue(overlay.isWatching)
        XCTAssertEqual(shape(button).maxY, safe.maxY - 16, accuracy: 0.5)
        let tabs = tabBarController()
        window?.rootViewController = tabs
        await Hosted.wait("the button to rise above the new tab bar", timeout: 3) {
            abs(self.shape(button).maxY - (self.frameOnScreen(tabs.tabBar).minY - 12)) < 0.5
        }
        overlay.setButtonHidden(true)
        XCTAssertFalse(overlay.isWatching, "not while it's hidden (the reporter, a recording)")
        overlay.setButtonHidden(false)
        XCTAssertTrue(overlay.isWatching)
    }

    func testItMovesAboveAToolbarShownFromCode() async throws {
        OverlayController.watchInterval = 0.3
        let screen = UIViewController()
        screen.toolbarItems = [UIBarButtonItem(systemItem: .add)]
        let nav = UINavigationController(rootViewController: screen)
        await host(nav)
        let button = try XCTUnwrap(show(.compact))
        XCTAssertEqual(shape(button).maxY, safe.maxY - 16, accuracy: 0.5)
        nav.setToolbarHidden(false, animated: false)
        await Hosted.wait("the button to rise above the toolbar", timeout: 3) {
            abs(self.shape(button).maxY - (screen.view.bounds.maxY - screen.view.safeAreaInsets.bottom - 12)) < 0.5
        }
    }

    /// A window that becomes key is looked at at once. The app's window has
    /// a tab bar; the new one has none, so the button has to move down.
    func testANewKeyWindowIsLookedAtAtOnce() async throws {
        try skipOnPad()
        OverlayController.watchInterval = 60
        let engine = await Hosted.startEngine(key: Hosted.key(), root: root)
        self.engine = engine
        let overlay = try XCTUnwrap(engine.overlay(for: Hosted.scene))
        let button = try XCTUnwrap(overlay.button)
        let before = button.convert(button.shapeRect, to: nil).maxY
        let plain = UIViewController()
        await host(plain)
        let floor = plain.view.safeAreaLayoutGuide.layoutFrame.maxY - 16
        XCTAssertNotEqual(before, floor, accuracy: 0.5, "it starts somewhere else (above the app's tab bar)")
        await Hosted.wait("the button down to the new window's safe area", timeout: 1) {
            abs(button.convert(button.shapeRect, to: nil).maxY - floor) < 0.5
        }
    }

    /// Another SDK's window above the app that becomes key isn't the app.
    func testAnotherSDKsKeyWindowIsntTheApp() async throws {
        try skipOnPad()
        let tabs = tabBarController()
        await host(tabs)
        let button = try XCTUnwrap(show(.compact))
        let barTop = frameOnScreen(tabs.tabBar).minY
        let other = UIWindow(windowScene: Hosted.scene)
        other.windowLevel = .alert
        other.rootViewController = UIViewController()
        other.makeKeyAndVisible()
        foreign = other
        overlay.refreshPlacement()
        XCTAssertEqual(overlay.barTop ?? 0, barTop, accuracy: 0.5, "still the app's tab bar")
        XCTAssertEqual(shape(button).maxY, barTop - 12, accuracy: 0.5)
        XCTAssertNil(ScreenCapture.hostWindow(in: Hosted.scene, key: true), "no app window is key now")
        XCTAssertFalse(ScreenCapture.hostKeyWindow() === other, "and the screenshot is of the app, not the other window")
    }

    /// The edge tab runs past the screen's edge only when it's at it: where
    /// the safe area stops short (landscape with a Dynamic Island, an app's
    /// side inset), it's a rounded tab with its icon in the middle.
    func testTheEdgeTabIsRoundedWhereItIsntAtTheScreensEdge() async throws {
        await host(UIViewController())
        let tab = try XCTUnwrap(show(.edge))
        tab.layoutIfNeeded()
        XCTAssertTrue(tab.flush, "at the screen's edge")
        XCTAssertGreaterThan(tab.convert(tab.plate.frame, to: view).maxX, view.bounds.maxX)
        overlay.insets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 30)
        tab.layoutIfNeeded()
        XCTAssertFalse(tab.flush)
        let shown = tab.convert(tab.plate.frame, to: view)
        XCTAssertEqual(shown, shape(tab), "the plate is the tab, not past it")
        XCTAssertEqual(shown.maxX, view.bounds.maxX - 30, accuracy: 0.5)
        XCTAssertEqual(tab.glyph.convert(tab.glyph.bounds, to: view).midX, shown.midX, accuracy: 0.5, "the icon in the middle")
    }

    func testOnlyABarAlongTheBottomAndAcrossTheScreenCounts() async throws {
        let screen = UIViewController()
        await host(screen)
        let bounds = screen.view.bounds
        let bar = UIToolbar(frame: CGRect(x: 0, y: bounds.maxY - 100, width: bounds.width, height: 100))
        screen.view.addSubview(bar)
        let button = try XCTUnwrap(show(.compact))
        XCTAssertEqual(shape(button).maxY, bounds.maxY - 100 - 12, accuracy: 0.5, "a UIToolbar the app placed itself")
        bar.frame = CGRect(x: 0, y: bounds.maxY - 100, width: 120, height: 100)
        overlay.refreshPlacement()
        XCTAssertEqual(shape(button).maxY, safe.maxY - 16, accuracy: 0.5, "a narrow one (in a sidebar) doesn't count")
        bar.frame = CGRect(x: 0, y: bounds.maxY - 300, width: bounds.width, height: 44)
        overlay.refreshPlacement()
        XCTAssertEqual(shape(button).maxY, safe.maxY - 16, accuracy: 0.5, "nor one that stops short of the bottom")
    }

    /// A presented screen with a toolbar, over a tab bar: its toolbar counts.
    func testItLooksIntoAPresentedScreen() async throws {
        try skipOnPad()
        let tabs = tabBarController()
        await host(tabs)
        let button = try XCTUnwrap(show(.compact))
        let sheet = UIViewController()
        sheet.toolbarItems = [UIBarButtonItem(systemItem: .add)]
        let nav = UINavigationController(rootViewController: sheet)
        nav.isToolbarHidden = false
        nav.modalPresentationStyle = .fullScreen
        tabs.present(nav, animated: false)
        await Hosted.settle(0.5)
        overlay.refreshPlacement()
        let toolbarTop = sheet.view.bounds.maxY - sheet.view.safeAreaInsets.bottom
        XCTAssertNotEqual(toolbarTop, frameOnScreen(tabs.tabBar).minY, "the two bars are at different heights")
        XCTAssertEqual(shape(button).maxY, toolbarTop - 12, accuracy: 0.5)
        tabs.dismiss(animated: false)
    }

    /// After a rotation or any new size, the bars are looked at at once.
    func testANewSizeIsLookedAtAtOnce() async throws {
        try skipOnPad()
        let tabs = tabBarController()
        await host(tabs)
        _ = try XCTUnwrap(show(.compact))
        XCTAssertNotNil(overlay.barTop)
        let full = overlay.window.frame
        overlay.window.frame = CGRect(x: 0, y: 0, width: full.width, height: full.height - 40)
        view.layoutIfNeeded()
        XCTAssertNotNil(overlay.barTop, "not forgotten until the next look")
        overlay.window.frame = full
        view.layoutIfNeeded()
    }

    func testTheKeyboardLiftsTheButton() async throws {
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        let screen = view.window?.screen.bounds ?? view.bounds
        let keyboard = CGRect(x: 0, y: screen.maxY - 336, width: screen.width, height: 336)
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
                                        userInfo: [UIResponder.keyboardFrameEndUserInfoKey: keyboard])
        XCTAssertEqual(overlay.keyboardTop ?? 0, view.bounds.maxY - 336, accuracy: 0.5)
        XCTAssertEqual(shape(button).maxY, view.bounds.maxY - 336 - 12, accuracy: 0.5, "12 points above the keyboard")
        // An iPad's floating keyboard, away from the bottom, doesn't count.
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
                                        userInfo: [UIResponder.keyboardFrameEndUserInfoKey: CGRect(x: 40, y: 300, width: 320, height: 250)])
        XCTAssertNil(overlay.keyboardTop)
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
                                        userInfo: [UIResponder.keyboardFrameEndUserInfoKey: keyboard.offsetBy(dx: 0, dy: 336)])
        XCTAssertNil(overlay.keyboardTop, "the keyboard went down")
        XCTAssertEqual(shape(button).maxY, safe.maxY - 16, accuracy: 0.5)
    }

    func testInsetsCantPutItOffScreen() async throws {
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        overlay.insets = UIEdgeInsets(top: 0, left: 0, bottom: 2000, right: -100)
        XCTAssertTrue(safe.contains(shape(button)), "on screen: \(shape(button)) in \(safe)")
        XCTAssertEqual(shape(button).maxX, safe.maxX - 16, accuracy: 0.5, "a negative inset counts as none")
        overlay.insets = UIEdgeInsets(top: 0, left: 600, bottom: 0, right: 600)
        XCTAssertTrue(safe.contains(shape(button)))
    }

    func testTheTipSitsAboveTheTabBarWithNoButton() async throws {
        try skipOnPad()
        let tabs = tabBarController()
        await host(tabs)
        overlay.kind = .off
        overlay.setButtonVisible(true)
        overlay.showTip("Shake your phone to report a problem")
        view.layoutIfNeeded()
        let tip = try XCTUnwrap(Hosted.views(PaddedLabel.self, in: view).first)
        XCTAssertLessThanOrEqual(tip.frame.maxY, frameOnScreen(tabs.tabBar).minY - 12 + 0.5)
    }

    func testAButtonTakenAwayMidDragIsPlacedWhenItComesBack() async throws {
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        ScriptedPan().drive(button, "drag:", steps: [(.began, .zero), (.changed, CGPoint(x: -100, y: -100))])
        overlay.setButtonVisible(false)
        let next = try XCTUnwrap(show(.compact))
        XCTAssertEqual(shape(next).maxY, safe.maxY - 16, accuracy: 0.5, "placed, not left at zero")
    }

    private final class Coaster: UIScrollView {
        var coasting = false
        var held = false
        override var isDecelerating: Bool { coasting }
        override var isDragging: Bool { held }
    }

    /// A carousel inside a list: the finger was on the carousel, the list
    /// coasts on. Any scroll view around the touch that's moving counts, and
    /// a finger still on one (dragging) does too.
    func testItWaitsForEveryScrollViewAroundTheTouch() async throws {
        OverlayController.stillDelay = 0.25
        OverlayController.reduceMotion = { true }
        await host(UIViewController())
        _ = try XCTUnwrap(show(.compact))
        let list = Coaster(frame: view.bounds)
        let carousel = Coaster(frame: CGRect(x: 0, y: 100, width: 300, height: 100))
        let card = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        carousel.addSubview(card)
        list.addSubview(carousel)
        window?.addSubview(list)
        overlay.contentMoved(card)
        list.coasting = true
        overlay.touchEnded()
        await Hosted.settle(0.8)
        XCTAssertTrue(overlay.isFaded, "the list around the carousel is still moving")
        list.coasting = false
        carousel.held = true
        await Hosted.settle(0.8)
        XCTAssertTrue(overlay.isFaded, "a finger is still dragging the carousel")
        carousel.held = false
        await Hosted.wait("the button to come back", timeout: 3) { !self.overlay.isFaded }
    }

    func testItDoesntFadeUnderReduceTransparencyOrIncreaseContrast() async throws {
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        FloatingButtonView.increaseContrast = { true }
        overlay.contentMoved(nil)
        XCTAssertFalse(overlay.isFaded)
        XCTAssertEqual(button.alpha, 1)
        FloatingButtonView.increaseContrast = { false }
        FloatingButtonView.reduceTransparency = { true }
        overlay.contentMoved(nil)
        XCTAssertFalse(overlay.isFaded)
        FloatingButtonView.reduceTransparency = { false }
        OverlayController.reduceMotion = { true }
        overlay.contentMoved(nil)
        XCTAssertTrue(overlay.isFaded, "otherwise it does")
    }

    /// The branded button dims while pressed, from whatever it rests at.
    func testTheBrandedButtonDimsWhilePressed() async throws {
        await host(UIViewController())
        let button = try XCTUnwrap(show(.branded))
        button.isHighlighted = true
        XCTAssertEqual(button.alpha, 0.8, accuracy: 0.001)
        button.isHighlighted = false
        XCTAssertEqual(button.alpha, 1)
        OverlayController.reduceMotion = { true }
        overlay.contentMoved(nil)
        button.isHighlighted = true
        XCTAssertEqual(button.alpha, 0.24, accuracy: 0.001, "faded, then pressed")
        button.isHighlighted = false
        XCTAssertEqual(button.alpha, 0.3, accuracy: 0.001, "back to faded, not to full")
    }

    // MARK: After the re-check

    /// In the background the once-a-second look stops; inactive, it only
    /// skips; the scene coming back (`sceneActivated`, through
    /// `setButtonHidden`) starts it again.
    func testTheLookStopsInTheBackgroundAndStartsAgain() async throws {
        OverlayController.watchInterval = 0.1
        await host(UIViewController())
        _ = try XCTUnwrap(show(.compact))
        XCTAssertTrue(overlay.isWatching)
        OverlayController.sceneState = { _ in .foregroundInactive }
        await Hosted.settle(0.35)
        XCTAssertTrue(overlay.isWatching, "inactive (Control Center): it only skips a look")
        OverlayController.sceneState = { _ in .background }
        await Hosted.wait("the timer to stop", timeout: 2) { !self.overlay.isWatching }
        OverlayController.sceneState = { $0?.activationState ?? .unattached }
        overlay.setButtonHidden(false)
        XCTAssertTrue(overlay.isWatching, "back with the scene")
    }

    /// The keyboard's frame is kept as UIKit gives it, in the screen's
    /// coordinates, and converted when the button's placed: a rotation or
    /// any new geometry can't leave it stale.
    func testTheKeyboardIsPlacedForTheOverlaysGeometryNow() async throws {
        await host(UIViewController())
        _ = try XCTUnwrap(show(.compact))
        let full = overlay.window.frame
        overlay.window.frame = CGRect(x: 0, y: 100, width: full.width, height: full.height - 100)
        view.layoutIfNeeded()
        let screen = view.window?.screen.bounds ?? full
        let keyboard = CGRect(x: 0, y: screen.maxY - 336, width: screen.width, height: 336)
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
                                        userInfo: [UIResponder.keyboardFrameEndUserInfoKey: keyboard])
        XCTAssertEqual(overlay.keyboardTop ?? 0, screen.maxY - 336 - 100, accuracy: 0.5)
        overlay.window.frame = full
        view.layoutIfNeeded()
        XCTAssertEqual(overlay.keyboardTop ?? 0, screen.maxY - 336, accuracy: 0.5, "where the keyboard is now, in the new geometry")
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
                                        userInfo: [UIResponder.keyboardFrameEndUserInfoKey: keyboard.offsetBy(dx: 0, dy: 336)])
    }

    /// An overlay goes with its scene, and is made again when it's asked for.
    func testAnOverlayGoesWithItsSceneAndIsMadeAgain() async throws {
        let engine = await Hosted.startEngine(key: Hosted.key(), root: root)
        self.engine = engine
        let first = try XCTUnwrap(engine.overlay(for: Hosted.scene))
        XCTAssertTrue(engine.overlay(for: nil) === first, "with no scene, the one there is")
        NotificationCenter.default.post(name: UIScene.didDisconnectNotification, object: Hosted.scene)
        XCTAssertNil(engine.overlay(for: nil), "the scene went, and its overlay with it")
        first.window.isHidden = true
        let again = try XCTUnwrap(engine.overlay(for: Hosted.scene))
        XCTAssertFalse(again === first, "made again for the scene")
        XCTAssertNotNil(again.button)
    }

    /// The edge tab's side and edge lay it out only when they change: the
    /// once-a-second look sets them every time.
    func testTheTabIsLaidOutOnlyWhenItsSideOrEdgeChanges() async throws {
        await host(UIViewController())
        let tab = try XCTUnwrap(show(.edge))
        tab.layoutIfNeeded()
        let side = tab.dockedLeft, edge = tab.flush
        tab.dockedLeft = side
        tab.flush = edge
        XCTAssertFalse(tab.layer.needsLayout(), "nothing changed")
        tab.dockedLeft.toggle()
        XCTAssertTrue(tab.layer.needsLayout())
        tab.layoutIfNeeded()
        tab.flush.toggle()
        XCTAssertTrue(tab.layer.needsLayout())
    }

    /// A tap on keroseen's own item found through accessibility elements
    /// (SwiftUI draws many controls in one view) isn't recorded either.
    func testATapOnKeroseensOwnElementIsntRecorded() async throws {
        let screen = UIViewController()
        let host = UIView(frame: CGRect(x: 20, y: 200, width: 300, height: 100))
        screen.view.addSubview(host)
        await self.host(screen)
        let w = try XCTUnwrap(window)
        func element(_ label: String, _ rect: CGRect) -> UIAccessibilityElement {
            let e = UIAccessibilityElement(accessibilityContainer: host)
            e.accessibilityLabel = label
            e.isAccessibilityElement = true
            e.accessibilityFrame = w.convert(rect, to: w.screen.coordinateSpace)
            return e
        }
        host.accessibilityElements = [element("Report a problem", CGRect(x: 20, y: 200, width: 150, height: 44)),
                                      element("Pay", CGRect(x: 170, y: 200, width: 150, height: 44))]
        let rules = MaskRules(maskTextInputs: true, maskWebViews: true)
        XCTAssertEqual(TapLabel.decide(hit: host, at: CGPoint(x: 40, y: 220), in: w, rules: rules), .skip)
        XCTAssertEqual(TapLabel.decide(hit: host, at: CGPoint(x: 200, y: 220), in: w, rules: rules), .record(label: "Pay"))
    }

    // MARK: Settings › Branding's icon

    private func style(_ icon: AppButtonStyle.Icon, png: String? = nil) -> AppButtonStyle {
        AppButtonStyle(color: "#3b82f6", small: false, icon: icon, iconPNG: png)
    }

    /// Pixels of `color` (within a step or two) in the glyph as it's drawn on screen.
    private func pixels(of color: UIColor, in button: FloatingButtonView) -> Int {
        let view = button.glyph
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: button.traitCollection).getRed(&r, green: &g, blue: &b, alpha: &a)
        let want = (Int(r * 255), Int(g * 255), Int(b * 255))
        return Pixels(image).count { abs($0 - want.0) <= 6 && abs($1 - want.1) <= 6 && abs($2 - want.2) <= 6 }
    }

    /// Each preset is a template the icon colour tints, at 20 points (16 in
    /// the edge tab), in the same button as Branding changes.
    func testThePresetsAreTintedInTheAppsColours() async throws {
        await host(UIViewController())
        overlay.appAccent = UIColor(red: 1, green: 0.176, blue: 0.333, alpha: 1)
        let button = try XCTUnwrap(show(.compact))
        for icon in [AppButtonStyle.Icon.bug, .pin, .chat, .star] {
            overlay.buttonStyle = style(icon)
            XCTAssertTrue(overlay.button === button, "the same button, restyled")
            let image = try XCTUnwrap(button.glyph.image)
            XCTAssertEqual(image.renderingMode, .alwaysTemplate, "\(icon)")
            XCTAssertEqual(image.size, CGSize(width: 20, height: 20))
            XCTAssertEqual(image.pngData(), ButtonArt.glyph(ButtonArt.path(icon), size: 20).pngData(), "\(icon)")
            XCTAssertGreaterThan(pixels(of: button.tintColor, in: button), 20, "\(icon) in the app's pink")
            XCTAssertEqual(button.largeContentImage?.size, CGSize(width: 48, height: 48), "drawn large for the Large Content Viewer")
            XCTAssertEqual(button.largeContentImage?.pngData(), ButtonArt.glyph(ButtonArt.path(icon), size: 48).pngData())
        }
        let tab = try XCTUnwrap(show(.edge))
        XCTAssertEqual(tab.glyph.image?.size, CGSize(width: 16, height: 16))
        XCTAssertEqual(tab.glyph.image?.pngData(), ButtonArt.glyph(ButtonArt.path(.star), size: 16).pngData(), "the edge tab takes it too")
    }

    /// The logo keeps its colours, with its keyline and base block in the
    /// icon colour, and is drawn again when that colour changes.
    func testTheLogoFollowsTheIconColour() async throws {
        await host(UIViewController())
        let pink = UIColor(red: 1, green: 0.176, blue: 0.333, alpha: 1)
        let green = UIColor(red: 0.13, green: 0.55, blue: 0.13, alpha: 1)
        overlay.appAccent = pink
        overlay.buttonStyle = style(.logo)
        let button = try XCTUnwrap(show(.compact))
        XCTAssertEqual(button.glyph.image?.renderingMode, .alwaysOriginal)
        XCTAssertGreaterThan(pixels(of: pink, in: button), 20, "the keyline and base block in pink")
        overlay.appAccent = green
        overlay.refreshPlacement()
        XCTAssertGreaterThan(pixels(of: green, in: button), 20, "and in green once the colour changes")
        XCTAssertEqual(pixels(of: pink, in: button), 0)
        let size = try XCTUnwrap(button.glyph.image?.size)
        XCTAssertLessThanOrEqual(size.width, button.plate.bounds.width - 8, "it fits the plate")
        XCTAssertLessThanOrEqual(size.height, button.plate.bounds.height - 8)
        let tab = try XCTUnwrap(show(.edge))
        let tabSize = try XCTUnwrap(tab.glyph.image?.size)
        XCTAssertLessThanOrEqual(tabSize.width, tab.shapeSize.width - 6, "and the edge tab")
    }

    /// The logo is drawn in the icon colour, which can differ in light and
    /// dark: a navy accent is navy on light glass and white on dark (the 3:1
    /// rule), so the logo is drawn again when the app turns dark.
    func testTheLogoIsDrawnAgainForLightAndDark() async throws {
        func count(_ image: UIImage?, near target: (CGFloat, CGFloat, CGFloat)) -> Int {
            guard let cg = image?.cgImage else { return -1 }
            let w = cg.width, h = cg.height
            var px = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            var n = 0
            for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 240 {
                let r = CGFloat(px[i]) / 255, g = CGFloat(px[i + 1]) / 255, b = CGFloat(px[i + 2]) / 255
                if abs(r - target.0) < 0.06, abs(g - target.1) < 0.06, abs(b - target.2) < 0.06 { n += 1 }
            }
            return n
        }
        await host(UIViewController())
        let w = try XCTUnwrap(window)
        w.overrideUserInterfaceStyle = .light
        overlay.appAccent = UIColor(red: 0.08, green: 0.12, blue: 0.35, alpha: 1)
        overlay.buttonStyle = style(.logo)
        let button = try XCTUnwrap(show(.compact))
        overlay.refreshPlacement()
        await Hosted.settle(0.3)
        let navy = (CGFloat(0.08), CGFloat(0.12), CGFloat(0.35)), white = (CGFloat(1), CGFloat(1), CGFloat(1))
        let lightWhite = count(button.glyph.image, near: white)
        XCTAssertGreaterThan(count(button.glyph.image, near: navy), 10, "a navy keyline on light glass")
        w.overrideUserInterfaceStyle = .dark
        w.layoutIfNeeded()
        await Hosted.settle(0.3)
        overlay.refreshPlacement()
        await Hosted.settle(0.3)
        XCTAssertEqual(overlay.window.overrideUserInterfaceStyle, .dark)
        XCTAssertEqual(count(button.glyph.image, near: navy), 0, "no navy on dark glass")
        XCTAssertGreaterThan(count(button.glyph.image, near: white), lightWhite, "white instead")
    }

    /// An uploaded icon is drawn from its PNG, fitted and tinted as the
    /// branded button draws it; one that won't open is the org's preset.
    func testAnUploadedIconIsDrawnFromItsPNG() async throws {
        await host(UIViewController())
        let png = UIGraphicsImageRenderer(size: CGSize(width: 72, height: 36)).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 72, height: 36))
        }.pngData()!
        overlay.buttonStyle = style(.custom, png: png.base64EncodedString())
        let button = try XCTUnwrap(show(.compact))
        let image = try XCTUnwrap(button.glyph.image)
        XCTAssertEqual(image.size, CGSize(width: 20, height: 20))
        XCTAssertEqual(image.renderingMode, .alwaysTemplate)
        XCTAssertEqual(image.pngData(), ButtonArt.fitted(UIImage(data: png)!, in: 20).pngData(), "the uploaded shape, fitted")
        var unreadable = style(.custom, png: Data([1, 2, 3]).base64EncodedString())
        unreadable.preset = .pin
        overlay.buttonStyle = unreadable
        XCTAssertEqual(button.glyph.image?.pngData(), ButtonArt.glyph(ButtonArt.path(.pin), size: 20).pngData(), "the org's preset instead")
    }

    /// Before the project's settings arrive (or from an API without them),
    /// the default: the bug.
    func testTheDefaultIconIsTheBug() async throws {
        await host(UIViewController())
        let button = try XCTUnwrap(show(.compact))
        XCTAssertEqual(button.glyph.image?.pngData(), ButtonArt.glyph(ButtonArt.path(.bug), size: 20).pngData())
    }

    /// A change in Settings › Branding reaches the running button.
    func testABrandingChangeReachesTheRunningButton() async throws {
        let engine = await Hosted.startEngine(key: Hosted.key(), root: root)
        self.engine = engine
        let overlay = try XCTUnwrap(engine.overlay(for: Hosted.scene))
        let button = try XCTUnwrap(overlay.button)
        XCTAssertEqual(button.glyph.image?.pngData(), ButtonArt.glyph(ButtonArt.path(.bug), size: 20).pngData(), "an API without a button style: the bug")
        var remote = AppRemoteConfig.fallback
        remote.config.floatingButton = true
        remote.button = style(.star)
        engine.apply(.active(remote))
        XCTAssertTrue(overlay.button === button)
        XCTAssertEqual(button.glyph.image?.pngData(), ButtonArt.glyph(ButtonArt.path(.star), size: 20).pngData())
        remote.button = style(.logo)
        engine.apply(.active(remote))
        XCTAssertEqual(button.glyph.image?.renderingMode, .alwaysOriginal)
    }

    // MARK: Menus and the trail

    /// UIKit's menu, as it's laid out: a container on the window with the
    /// menu view in it (matched by name). The container stays a few seconds
    /// after the menu has faded out.
    @objc(_UIContextMenuStandInContainerView) final class FakeContextMenuContainer: UIView {}
    @objc(_UIContextMenuStandInMenuView) final class FakeContextMenuView: UIView {}
    /// An app's own view, named like UIKit's.
    final class AppContextMenuView: UIView {}

    func testOnlyUIKitsShownMenuCounts() async throws {
        await host(UIViewController())
        let w = try XCTUnwrap(window)
        let own = AppContextMenuView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        own.addSubview(AppContextMenuView(frame: own.bounds))
        w.addSubview(own)
        XCTAssertFalse(Engine.menuIsOpen(in: w), "an app's own view named like UIKit's doesn't hold up reports")
        let menu = FakeContextMenuContainer(frame: w.bounds)
        menu.addSubview(FakeContextMenuView(frame: CGRect(x: 0, y: 0, width: 200, height: 120)))
        w.addSubview(menu)
        XCTAssertTrue(Engine.menuIsOpen(in: w))
        menu.isHidden = true
        XCTAssertFalse(Engine.menuIsOpen(in: w), "nor a hidden container")
    }

    /// A menu the reporter was chosen from is still closing when its action
    /// runs: the screenshot waits for it to go (0.6 s at most).
    func testTheReporterWaitsForAMenuToClose() async throws {
        let engine = await Hosted.startEngine(key: Hosted.key(), root: root)
        self.engine = engine
        let app = try XCTUnwrap(ScreenCapture.hostKeyWindow())
        let menu = FakeContextMenuContainer(frame: CGRect(x: 100, y: 100, width: 200, height: 200))
        let list = FakeContextMenuView(frame: CGRect(x: 0, y: 0, width: 200, height: 120))
        menu.addSubview(UIView())
        menu.subviews[0].addSubview(list)
        app.addSubview(menu)
        XCTAssertTrue(Engine.menuIsOpen(in: app))
        list.alpha = 0
        XCTAssertFalse(Engine.menuIsOpen(in: app), "a container left after its menu has faded out isn't a menu")
        list.alpha = 1
        engine.beginReport(.showReporter)
        engine.beginReport(.showReporter) // once, however often it's asked
        await Hosted.settle(0.3)
        XCTAssertNil(Hosted.sheet, "not while the menu is there")
        XCTAssertFalse(engine.presenter.isBusy, "no report begun while the menu is there")
        menu.removeFromSuperview()
        await Hosted.wait("the sheet") { Hosted.sheet != nil }
        Hosted.sheet?.rootView.actions.cancel()
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }

        // A menu that never goes: it opens anyway after the limit.
        Engine.menuWaitLimit = 0.3
        app.addSubview(menu)
        defer { menu.removeFromSuperview() }
        let started = Date()
        engine.beginReport(.showReporter)
        await Hosted.wait("the report after the limit") { engine.presenter.isBusy }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.3, "begun only after the limit")
        await Hosted.wait("the sheet") { Hosted.sheet != nil }
        Hosted.sheet?.rootView.actions.cancel()
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }
    }

    /// A real UIKit menu, opened and closed as the reporter would.
    func testARealMenuIsWaitedFor() async throws {
        guard #available(iOS 17.4, *) else { throw XCTSkip("needs performPrimaryAction (iOS 17.4)") }
        let engine = await Hosted.startEngine(key: Hosted.key(), root: root)
        self.engine = engine
        let screen = UIViewController()
        screen.view.backgroundColor = .systemBackground
        let help = UIButton(type: .system)
        help.setTitle("Help", for: .normal)
        help.frame = CGRect(x: 100, y: 200, width: 100, height: 44)
        help.menu = UIMenu(children: [UIAction.keroseenReport()])
        help.showsMenuAsPrimaryAction = true
        screen.view.addSubview(help)
        await host(screen)
        let w = try XCTUnwrap(window)
        help.performPrimaryAction()
        await Hosted.wait("the menu") { Engine.menuIsOpen(in: w) }
        engine.beginReport(.showReporter)
        await Hosted.settle(0.2)
        XCTAssertNil(Hosted.sheet, "the menu is still open")
        XCTAssertFalse(engine.presenter.isBusy, "no report begun while the menu is open")
        help.contextMenuInteraction?.dismissMenu()
        await Hosted.wait("the sheet, once the menu has gone") { Hosted.sheet != nil }
        XCTAssertFalse(Engine.menuIsOpen(in: w))
        Hosted.sheet?.rootView.actions.cancel()
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }
    }

    /// A tap on keroseen's own button isn't the app's, so it isn't recorded,
    /// wherever it is (a menu, a list, a bar).
    func testATapOnKeroseensOwnButtonIsntRecorded() async throws {
        let screen = UIViewController()
        let own = UIButton(type: .system)
        own.setTitle("Report a problem", for: .normal)
        own.accessibilityLabel = "Report a problem"
        own.frame = CGRect(x: 20, y: 200, width: 200, height: 44)
        let other = UIButton(type: .system)
        other.accessibilityLabel = "Pay"
        other.frame = CGRect(x: 20, y: 300, width: 200, height: 44)
        screen.view.addSubview(own)
        screen.view.addSubview(other)
        await host(screen)
        let w = try XCTUnwrap(window)
        let rules = MaskRules(maskTextInputs: true, maskWebViews: true)
        XCTAssertEqual(TapLabel.decide(hit: own, at: CGPoint(x: 40, y: 220), in: w, rules: rules), .skip)
        XCTAssertEqual(TapLabel.decide(hit: other, at: CGPoint(x: 40, y: 320), in: w, rules: rules), .record(label: "Pay"))
    }

    // MARK: The tap observer, as UIKit drives it

    private final class FakeTouch: UITouch {
        var point = CGPoint.zero
        var under: UIView?
        override func location(in view: UIView?) -> CGPoint { point }
        override var view: UIView? { under }
    }

    private final class FakeEvent: UIEvent {
        var touches: Set<UITouch> = []
        override var allTouches: Set<UITouch>? { touches }
    }

    func testTheTapObserverSaysWhenAFingerMovesAndWhenItLifts() async throws {
        let observer = TapObserver()
        let row = UIView()
        var moved: [UIView?] = []
        var ended = 0
        var taps = 0
        observer.onMove = { moved.append($0) }
        observer.onEnd = { ended += 1 }
        observer.onTap = { _, _ in taps += 1 }
        let touch = FakeTouch()
        touch.under = row
        let event = FakeEvent()
        event.touches = [touch]

        observer.touchesBegan([touch], with: event)
        touch.point = CGPoint(x: 0, y: 8)
        observer.touchesMoved([touch], with: event)
        XCTAssertTrue(moved.isEmpty, "8 points isn't moving content")
        touch.point = CGPoint(x: 0, y: 30)
        observer.touchesMoved([touch], with: event)
        touch.point = CGPoint(x: 0, y: 60)
        observer.touchesMoved([touch], with: event)
        XCTAssertEqual(moved.count, 1, "once a touch")
        XCTAssertTrue(moved.first ?? nil === row, "with the view under the finger")
        observer.touchesEnded([touch], with: event)
        XCTAssertEqual(ended, 1)
        XCTAssertEqual(taps, 0, "a drag isn't a tap")

        // A touch the system takes over ends too.
        observer.reset()
        touch.point = .zero
        observer.touchesBegan([touch], with: event)
        observer.touchesCancelled([touch], with: event)
        XCTAssertEqual(ended, 2)
        XCTAssertEqual(moved.count, 1)
    }

    // MARK: With the engine

    func testTheEngineGivesTheButtonItsStyleAccentInsetsAndRememberedPlace() async throws {
        UserDefaults.standard.set(ButtonPosition(left: true, lift: 120).saved, forKey: Self.positionKey)
        var options = Hosted.options
        options.accentColor = .systemPink
        options.triggers.floatingButton = .edge
        options.triggers.floatingButtonInsets = UIEdgeInsets(top: 0, left: 0, bottom: 64, right: 0)
        let engine = await Hosted.startEngine(key: Hosted.key(), root: root, options: options)
        self.engine = engine
        let overlay = try XCTUnwrap(engine.overlay(for: Hosted.scene))
        XCTAssertEqual(overlay.kind, .edge)
        XCTAssertEqual(overlay.button?.kind, .edge)
        XCTAssertEqual(overlay.position.saved, ButtonPosition(left: true, lift: 120).saved, "where the reporter left it last time")
        XCTAssertEqual(overlay.insets.bottom, 64)
        XCTAssertEqual(overlay.appAccent, .systemPink)

        // Keroseen.floatingButtonInsets, while the app runs.
        Engine.shared = engine
        XCTAssertEqual(Keroseen.floatingButtonInsets.bottom, 64)
        Keroseen.floatingButtonInsets = UIEdgeInsets(top: 0, left: 0, bottom: 90, right: 0)
        XCTAssertEqual(overlay.insets.bottom, 90)
        Engine.shared = nil
        XCTAssertEqual(Keroseen.floatingButtonInsets, .zero, "before start there's none")
        Keroseen.floatingButtonInsets = UIEdgeInsets(top: 0, left: 0, bottom: 10, right: 0)
        XCTAssertEqual(overlay.insets.bottom, 90, "and setting it does nothing")

        // Dragged: remembered for the next launch.
        let tab = try XCTUnwrap(overlay.button)
        let toRight = overlay.window.bounds.maxX - 30 - tab.center.x
        ScriptedPan().drive(tab, "drag:", steps: [(.began, .zero), (.changed, CGPoint(x: toRight, y: 0)), (.ended, CGPoint(x: toRight, y: 0))])
        XCTAssertEqual(engine.buttonPosition.left, false)
        let saved = engine.buttonPosition.saved
        await Hosted.wait("the place to be saved") { UserDefaults.standard.double(forKey: Self.positionKey) == saved }
    }

    func testTouchesInTheAppFadeTheButtonThroughTheTapObserver() async throws {
        OverlayController.stillDelay = 0.25
        let engine = await Hosted.startEngine(key: Hosted.key(), root: root)
        self.engine = engine
        let overlay = try XCTUnwrap(engine.overlay(for: Hosted.scene))
        XCTAssertNotNil(overlay.button)
        let app = try XCTUnwrap(ScreenCapture.hostKeyWindow())
        let observer = try XCTUnwrap(app.gestureRecognizers?.compactMap { $0 as? TapObserver }.last, "the engine watches the app's window")
        observer.onMove?(app)
        XCTAssertTrue(overlay.isFaded)
        observer.onEnd?()
        await Hosted.wait("the button to come back", timeout: 3) { !overlay.isFaded }
    }

    func testKeroseensOwnButtonsOpenTheReporter() async throws {
        let engine = await Hosted.startEngine(key: Hosted.key(), root: root)
        self.engine = engine
        Engine.shared = engine
        var opened: [KeroseenTrigger] = []
        Keroseen.onOpen = { opened.append($0) }

        let button = try XCTUnwrap(UIBarButtonItem.keroseenReport().customView as? UIButton)
        button.sendActions(for: .touchUpInside)
        await Hosted.wait("the sheet") { Hosted.sheet != nil }
        XCTAssertEqual(opened, [.showReporter])
        Hosted.sheet?.rootView.actions.cancel()
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }

        // The menu item, as UIKit calls it.
        typealias Handler = @convention(block) (UIAction) -> Void
        let action = UIAction.keroseenReport()
        let handler = try XCTUnwrap(action.value(forKey: "handler") as AnyObject?)
        unsafeBitCast(handler, to: Handler.self)(action)
        await Hosted.wait("the sheet again") { Hosted.sheet != nil }
        XCTAssertEqual(opened, [.showReporter, .showReporter])
        Hosted.sheet?.rootView.actions.cancel()
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }
    }
}
