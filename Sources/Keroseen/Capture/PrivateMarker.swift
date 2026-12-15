import SwiftUI
import UIKit

/// The UIKit views marked private. A weak table, so marking a view never
/// keeps it alive and needs no runtime hook.
@MainActor private let privateViews = NSHashTable<UIView>.weakObjects()
/// The views whose camera, video or Metal content is shown, likewise.
@MainActor private let contentShownViews = NSHashTable<UIView>.weakObjects()

extension UIView {
    /// Mark a view private: it's a solid grey block in every screenshot and
    /// every frame of a recording, along with everything inside it, and its
    /// accessibility label is never recorded with a tap.
    ///
    /// ```swift
    /// balanceLabel.keroseenPrivate = true
    /// ```
    public var keroseenPrivate: Bool {
        get { privateViews.contains(self) }
        set {
            if newValue { privateViews.add(self) } else { privateViews.remove(self) }
        }
    }

    /// Show this view's camera, video or Metal content, and that of the views
    /// inside it, in screenshots and recordings. keroseen masks those whole
    /// by default, since it can't tell what's in their frames (a video player
    /// only with `privacy.maskVideo`); set this on one whose content is safe
    /// to show, such as a game, a chart or a map.
    ///
    /// It shows only that content: views marked private, secure, password,
    /// one-time-code and card fields, and the text inputs and web views
    /// keroseen masks stay masked, inside this view too.
    ///
    /// ```swift
    /// gameView.keroseenShowContent = true
    /// ```
    ///
    /// SwiftUI's `Map` doesn't give you its view: use an `MKMapView` in a
    /// representable and set it there (and for a video player that
    /// `privacy.maskVideo` masks, an `AVPlayerViewController`'s view).
    public var keroseenShowContent: Bool {
        get { contentShownViews.contains(self) }
        set {
            if newValue { contentShownViews.add(self) } else { contentShownViews.remove(self) }
        }
    }

    /// True if this view or any superview shows its content.
    var keroseenContentShown: Bool {
        var view: UIView? = self
        while let current = view {
            if current.keroseenShowContent { return true }
            view = current.superview
        }
        return false
    }

    /// True if any superview is marked private.
    var keroseenIsInsidePrivate: Bool {
        var view = superview
        while let current = view {
            if current.keroseenPrivate { return true }
            view = current.superview
        }
        return false
    }
}

/// Where SwiftUI's private regions are on screen, in window coordinates.
/// Each `.keroseenPrivate()` view reports its frame as it moves; a capture
/// masks every region here as well as the marker views it finds, so a
/// region is covered even if its marker view isn't in the hierarchy.
@MainActor
final class PrivateRegions {
    static let shared = PrivateRegions()
    private(set) var frames: [UUID: CGRect] = [:]

    func set(_ id: UUID, _ frame: CGRect) { frames[id] = frame }
    func remove(_ id: UUID) { frames.removeValue(forKey: id) }
    func removeAll() { frames.removeAll() }

    var all: [CGRect] { Array(frames.values) }

    func contains(_ point: CGPoint) -> Bool {
        frames.values.contains { $0.isFiniteRect && $0.contains(point) }
    }
}

/// The UIKit view behind a SwiftUI private region.
final class PrivateMarkerView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        keroseenPrivate = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

struct PrivateMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> PrivateMarkerView { PrivateMarkerView(frame: .zero) }
    func updateUIView(_ uiView: PrivateMarkerView, context: Context) {}
}

extension View {
    /// The marker over a view, `grow` points past each side.
    func keroseenMarker(grow: CGFloat = 0) -> some View {
        overlay(PrivateMarker().padding(-grow).allowsHitTesting(false).accessibilityHidden(true))
    }
}

private struct KeroseenPrivateModifier: ViewModifier {
    let isPrivate: Bool
    @State private var id = UUID()

    func body(content: Content) -> some View {
        if isPrivate {
            content
                .keroseenMarker()
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { PrivateRegions.shared.set(id, proxy.frame(in: .global)) }
                            .onChange(of: proxy.frame(in: .global)) { PrivateRegions.shared.set(id, $0) }
                            .onDisappear { PrivateRegions.shared.remove(id) }
                    }
                )
        } else {
            content
        }
    }
}

private struct KeroseenScreenModifier: ViewModifier {
    let name: String
    let title: String?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { Keroseen.screenAppeared(id, name: name, title: title) }
            .onDisappear { Keroseen.screenDisappeared(id) }
    }
}

extension View {
    /// Mark a view private: a solid grey block in every screenshot and frame
    /// of a recording, and left out of tap labels.
    ///
    /// ```swift
    /// Text(balance).keroseenPrivate()
    /// ```
    public func keroseenPrivate(_ isPrivate: Bool = true) -> some View {
        modifier(KeroseenPrivateModifier(isPrivate: isPrivate))
    }

    /// Name the screen this view is, for the report's screen trail and its
    /// address (`ios-app://<bundle id>/Checkout/Payment`).
    ///
    /// ```swift
    /// PaymentView().keroseenScreen("Checkout › Payment")
    /// ```
    public func keroseenScreen(_ name: String, title: String? = nil) -> some View {
        modifier(KeroseenScreenModifier(name: name, title: title))
    }
}

/// A container whose content is always masked.
///
/// ```swift
/// KeroseenPrivate { AccountNumberView() }
/// ```
public struct KeroseenPrivate<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View { content.keroseenPrivate() }
}

extension CGRect {
    var isFiniteRect: Bool {
        !isNull && !isInfinite && origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite
    }
}
