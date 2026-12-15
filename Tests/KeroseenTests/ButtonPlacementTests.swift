import UIKit
import XCTest
@testable import Keroseen

/// Where the floating button goes, as rules: clear of the app's bars and the
/// insets it asks for, inside the safe area, on the side it was left on,
/// and the colour its icon takes.
@MainActor
final class ButtonPlacementTests: XCTestCase {
    /// An iPhone 17 Pro in portrait: 402 × 874, safe area 62 top, 34 bottom.
    private let bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    private let safe = CGRect(x: 0, y: 62, width: 402, height: 874 - 62 - 34)
    private let compact = CGSize(width: 40, height: 40)

    private func placement(insets: UIEdgeInsets = .zero, barTop: CGFloat? = nil) -> ButtonPlacement {
        ButtonPlacement(bounds: bounds, safe: safe, insets: insets, barTop: barTop)
    }

    func testWithNoBarsItSits16PointsAboveTheSafeArea() {
        let p = placement()
        XCTAssertEqual(p.floor, safe.maxY - 16)
        let shape = p.shape(compact, at: ButtonPosition(), margin: 16)
        XCTAssertEqual(shape.maxY, 840 - 16)
        XCTAssertEqual(shape.maxX, 402 - 16, "on the right, 16 points in")
        XCTAssertEqual(p.shape(compact, at: ButtonPosition(left: true), margin: 16).minX, 16)
    }

    func testItSits12PointsAboveATabBarOrToolbar() {
        // A tab bar from 791: the button's bottom is at 779.
        XCTAssertEqual(placement(barTop: 791).floor, 779)
        XCTAssertEqual(placement(barTop: 791).shape(compact, at: ButtonPosition(), margin: 16).maxY, 779)
        // A bar lower than the safe area's 16 points doesn't pull it down.
        XCTAssertEqual(placement(barTop: 850).floor, safe.maxY - 16)
    }

    func testTheAppsInsetKeepsItClearOfItsOwnBar() {
        // A custom floating bar 64 points tall above the safe area.
        let p = placement(insets: UIEdgeInsets(top: 0, left: 0, bottom: 64, right: 0))
        XCTAssertEqual(p.floor, safe.maxY - 64 - 12)
        // Together with a tab bar, the higher of the two wins.
        XCTAssertEqual(placement(insets: UIEdgeInsets(top: 0, left: 0, bottom: 64, right: 0), barTop: 700).floor, 688)
        // Side insets move it in from that side; the top inset lowers its ceiling.
        let sides = placement(insets: UIEdgeInsets(top: 100, left: 20, bottom: 0, right: 30))
        XCTAssertEqual(sides.shape(compact, at: ButtonPosition(), margin: 16).maxX, 402 - 30 - 16)
        XCTAssertEqual(sides.shape(compact, at: ButtonPosition(left: true), margin: 16).minX, 20 + 16)
        XCTAssertEqual(sides.ceiling, 62 + 100 + 8)
    }

    /// With nothing kept, the trailing side: the left in a right-to-left
    /// language. What was kept wins.
    func testItStartsOnTheTrailingSide() {
        XCTAssertFalse(ButtonPosition.initial(saved: 0, rightToLeft: false).left)
        XCTAssertTrue(ButtonPosition.initial(saved: 0, rightToLeft: true).left)
        let kept = ButtonPosition.initial(saved: ButtonPosition(left: false, lift: 50).saved, rightToLeft: true)
        XCTAssertFalse(kept.left)
        XCTAssertEqual(kept.lift, 50)
    }

    func testItSits12PointsAboveTheKeyboard() {
        XCTAssertEqual(ButtonPlacement(bounds: bounds, safe: safe, keyboardTop: 538).floor, 526)
        XCTAssertEqual(ButtonPlacement(bounds: bounds, safe: safe, barTop: 791, keyboardTop: 538).floor, 526, "the higher of the two")
    }

    /// Negative or not-a-number sides count as zero, and however large the
    /// insets, the button stays inside the safe area.
    func testInsetsCantPutItOffScreen() {
        let odd = placement(insets: UIEdgeInsets(top: -50, left: .nan, bottom: -10, right: -100))
        XCTAssertEqual(odd.insets, .zero)
        XCTAssertEqual(odd.shape(compact, at: ButtonPosition(), margin: 16).maxX, 402 - 16)
        for insets in [UIEdgeInsets(top: 0, left: 0, bottom: 2000, right: 0), UIEdgeInsets(top: 2000, left: 600, bottom: 0, right: 600),
                       UIEdgeInsets(top: 0, left: 0, bottom: .infinity, right: 0)] {
            for position in [ButtonPosition(), ButtonPosition(left: true, lift: 5000)] {
                let shape = placement(insets: insets).shape(compact, at: position, margin: 16)
                XCTAssertTrue(safe.contains(shape), "\(insets) \(position.saved): \(shape)")
            }
        }
    }

    func testALiftedButtonStaysBetweenItsFloorAndCeiling() {
        let p = placement(barTop: 791)
        XCTAssertEqual(p.shape(compact, at: ButtonPosition(lift: 200), margin: 16).maxY, 579, "200 points above its floor")
        let top = p.shape(compact, at: ButtonPosition(lift: 5000), margin: 16)
        XCTAssertEqual(top.minY, p.ceiling, "never above the ceiling")
        // On a screen too short for both, it keeps to its floor.
        let short = ButtonPlacement(bounds: CGRect(x: 0, y: 0, width: 400, height: 60), safe: CGRect(x: 0, y: 0, width: 400, height: 60))
        XCTAssertEqual(short.shape(compact, at: ButtonPosition(lift: 100), margin: 16).maxY, short.floor)
    }

    func testAButtonLetGoSettlesOnTheNearerSideAtItsHeight() {
        let p = placement(barTop: 791)
        // Let go left of the middle, 300 points above the floor.
        let left = p.position(droppedAt: CGRect(x: 150, y: 439, width: 40, height: 40))
        XCTAssertEqual(left.saved, ButtonPosition(left: true, lift: 300).saved)
        // Right of the middle, near the floor: it snaps down to it.
        XCTAssertEqual(p.position(droppedAt: CGRect(x: 250, y: 720, width: 40, height: 40)).saved, ButtonPosition(left: false, lift: 0).saved)
        // Below the floor, or above the ceiling, it comes back within them.
        XCTAssertEqual(p.position(droppedAt: CGRect(x: 300, y: 860, width: 40, height: 40)).lift, 0)
        XCTAssertEqual(p.position(droppedAt: CGRect(x: 300, y: -500, width: 40, height: 40)).lift, p.floor - p.ceiling - 40)
    }

    /// One number: the lift plus one, negative on the left; 0 is nothing kept.
    func testThePositionIsKeptAsOneNumber() {
        for position in [ButtonPosition(left: true, lift: 123.5), ButtonPosition(left: false, lift: 0), ButtonPosition(left: true, lift: 0), ButtonPosition(left: false, lift: 40)] {
            let back = ButtonPosition.restore(position.saved)
            XCTAssertEqual(back.left, position.left)
            XCTAssertEqual(back.lift, position.lift)
            XCTAssertNotEqual(position.saved, 0, "never the same as nothing kept")
        }
        XCTAssertEqual(ButtonPosition(left: true, lift: 10).saved, -11)
        XCTAssertEqual(ButtonPosition.restore(0).saved, ButtonPosition().saved, "nothing kept: the default")
        XCTAssertEqual(ButtonPosition.restore(0.5).lift, 0, "never below the floor")
        XCTAssertEqual(ButtonPosition.restore(.infinity).saved, ButtonPosition().saved)
        XCTAssertEqual(ButtonPosition.restore(.nan).saved, ButtonPosition().saved)
    }

    // MARK: The icon's colour

    private let light = UITraitCollection(userInterfaceStyle: .light)
    private let dark = UITraitCollection(userInterfaceStyle: .dark)

    func testTheIconTakesTheAccentThenTheWindowsTintThenKeroseenBlue() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.tintColor = .systemPurple
        let accent = FloatingButtonView.iconColor(accent: .systemPink, window: window)
        XCTAssertEqual(accent.resolvedColor(with: light), UIColor.systemPink.resolvedColor(with: light), "the app's accentColor first")
        let tint = FloatingButtonView.iconColor(accent: nil, window: window)
        XCTAssertEqual(tint.resolvedColor(with: light), UIColor.systemPurple.resolvedColor(with: light), "then the window's tint")
        XCTAssertEqual(tint.resolvedColor(with: dark), UIColor.systemPurple.resolvedColor(with: dark), "in each mode's own shade")
        let none = FloatingButtonView.iconColor(accent: nil, window: nil)
        XCTAssertEqual(none.resolvedColor(with: light), Theme.keroseenBlue, "then keroseen blue")
    }

    func testAnAccentThatWouldVanishOnThePlateTakesTheLabelColour() {
        // A navy accent, like a racing club's: fine on a light plate, lost on a dark one.
        let navy = UIColor(red: 0.12, green: 0.1, blue: 0.3, alpha: 1)
        let icon = FloatingButtonView.iconColor(accent: navy, window: nil)
        XCTAssertEqual(icon.resolvedColor(with: light), navy)
        XCTAssertEqual(icon.resolvedColor(with: dark), .white)
        // A pale yellow is the reverse.
        let pale = UIColor(red: 1, green: 0.95, blue: 0.6, alpha: 1)
        let paleIcon = FloatingButtonView.iconColor(accent: pale, window: nil)
        XCTAssertEqual(paleIcon.resolvedColor(with: light), .black)
        XCTAssertEqual(paleIcon.resolvedColor(with: dark), pale)
    }

    func testLuminanceFromComponentsMatchesTheHexRule() {
        XCTAssertEqual(Contrast.luminance(1, 1, 1), 1, accuracy: 0.0001)
        XCTAssertEqual(Contrast.luminance(0, 0, 0), 0, accuracy: 0.0001)
        XCTAssertEqual(Contrast.luminance(47 / 255, 123 / 255, 1), Contrast.luminance("#2f7bff")!, accuracy: 0.0001)
        XCTAssertEqual(Contrast.luminance(1.2, -0.1, 0.5), Contrast.luminance(1, 0, 0.5), accuracy: 0.0001, "extended range is clamped")
    }
}
