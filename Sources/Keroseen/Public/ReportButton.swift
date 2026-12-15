import SwiftUI
import UIKit

/// keroseen's report button for your own toolbar, navigation bar or menu: a
/// system glyph in your app's tint that opens the reporter
/// (`Keroseen.showReporter()`). Its title, "Report a problem", shows in a
/// menu and is what VoiceOver reads. Turn the floating button off when you
/// use it: `triggers: .init(floatingButton: .off)`.
///
/// ```swift
/// .toolbar {
///     ToolbarItem(placement: .navigationBarLeading) { KeroseenReportButton() }
/// }
/// ```
///
/// In a bar, it's a grey block in screenshots and recordings, as anything
/// private is (checked on iOS 26), so a report doesn't show keroseen's own
/// controls. In a menu, the reporter waits for the menu to close before it
/// takes the screenshot. A tap on it isn't recorded in the trail.
public struct KeroseenReportButton: View {
    public init() {}

    public var body: some View {
        Button {
            Keroseen.showReporter()
        } label: {
            Label(L10n.string("button.report"), systemImage: reportGlyph)
        }
        // A style makes SwiftUI draw it in a bar as a view, which its marker
        // can mask, rather than as a bar item, which nothing can reach.
        .buttonStyle(.borderless)
        .accessibilityHint(Text(L10n.string("button.report.hint")))
        .accessibilityShowsLargeContentViewer()
        // Grown to cover a bar's glass circle around it.
        .keroseenMarker(grow: 8)
    }
}

let reportGlyph = "exclamationmark.bubble"

extension UIButton {
    /// "Report a problem" for VoiceOver and the Large Content Viewer.
    func keroseenReportLabels() {
        accessibilityLabel = L10n.string("button.report")
        accessibilityHint = L10n.string("button.report.hint")
        largeContentTitle = accessibilityLabel
        showsLargeContentViewer = true
        addInteraction(UILargeContentViewerInteraction())
    }
}

extension UIBarButtonItem {
    /// keroseen's report button for a UIKit navigation bar or toolbar: a
    /// system glyph in the bar's tint that opens the reporter. Turn the
    /// floating button off when you use it. It's a grey block in screenshots
    /// and recordings, and a tap on it isn't recorded in the trail.
    ///
    /// ```swift
    /// navigationItem.leftBarButtonItem = .keroseenReport()
    /// ```
    @MainActor
    public static func keroseenReport() -> UIBarButtonItem {
        let image = UIImage(systemName: reportGlyph, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular, scale: .large))
        let button = UIButton(type: .system)
        button.setImage(image, for: .normal)
        button.keroseenReportLabels()
        button.keroseenPrivate = true
        button.isPointerInteractionEnabled = true
        button.addAction(UIAction { _ in Keroseen.showReporter() }, for: .touchUpInside)
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        return UIBarButtonItem(customView: button)
    }
}

extension UIAction {
    /// "Report a problem", with keroseen's glyph, for a UIKit menu. The
    /// reporter waits for the menu to close before it takes the screenshot.
    ///
    /// ```swift
    /// UIMenu(children: [UIAction.keroseenReport(), …])
    /// ```
    @MainActor
    public static func keroseenReport() -> UIAction {
        UIAction(title: L10n.string("button.report"), image: UIImage(systemName: reportGlyph)) { _ in Keroseen.showReporter() }
    }
}
