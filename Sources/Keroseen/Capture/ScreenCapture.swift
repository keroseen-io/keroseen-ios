import UIKit

/// What a capture masks, beyond what's always masked.
struct MaskRules: Equatable, Sendable {
    /// Mask every text input (the project's `mask_text_inputs`).
    var maskTextInputs: Bool
    var maskWebViews: Bool
    /// Mask camera previews, sample-buffer video, and Metal and OpenGL drawing
    /// whole, except in views the app shows (`keroseenShowContent`).
    var maskMedia = true
    /// Mask video players (`AVPlayerLayer`) in the same way.
    var maskVideo = false

    static let strict = MaskRules(maskTextInputs: true, maskWebViews: true, maskMedia: true, maskVideo: true)
}

enum MaskReason: Equatable {
    case secureEntry
    case sensitiveContentType
    case textInput
    case privateMarker
    case webView
    /// A view drawn by another process (`SFSafariViewController`, some
    /// system pickers), which the SDK can't see into, like a web view.
    case remoteView
    /// A `snapshotView` copy: a plain picture of views, so what's in it can't
    /// be told apart.
    case snapshot
    /// A camera preview, sample-buffer video, or Metal or OpenGL drawing (a
    /// game, a map, AR, a call), whose frames the SDK can't see into; or a
    /// video player, when the app masks those.
    case media
}

/// Finds what to mask in a window. Secure text entry, one-time-code and
/// card content types are always masked; other text inputs when the rules
/// say; anything marked private, with everything inside it; web views
/// (whose fields the SDK can't see) when the rules say; camera previews,
/// sample-buffer video and GPU drawing, and video players, when the rules say
/// (`maskMedia`, `maskVideo`), unless the app shows them.
///
/// It fails closed: if a region's position can't be worked out, the result
/// says so and the whole capture is masked.
@MainActor
enum MaskScanner {
    struct Result: Equatable {
        var rects: [CGRect] = []
        /// The private ones (marked views and SwiftUI regions), for taps.
        var privateRects: [CGRect] = []
        var failClosed = false
    }

    static let alwaysMaskedContentTypes: Set<UITextContentType> = {
        var types: Set<UITextContentType> = [.password, .newPassword, .oneTimeCode, .creditCardNumber]
        if #available(iOS 17.0, *) {
            types.formUnion([
                .creditCardSecurityCode, .creditCardExpiration, .creditCardExpirationMonth, .creditCardExpirationYear,
                .creditCardType, .creditCardName, .creditCardGivenName, .creditCardMiddleName, .creditCardFamilyName,
            ])
        }
        return types
    }()

    static func reason(for view: UIView, rules: MaskRules) -> MaskReason? {
        if view.keroseenPrivate { return .privateMarker }
        // Matched by name, like the remote view: if the name changes, this
        // only stops masking these views.
        if NSStringFromClass(type(of: view)).contains("Replicant") { return .snapshot }
        if rules.maskWebViews {
            if let webView = webViewClass, view.isKind(of: webView) { return .webView }
            // Matched by name: if the name changes, this only stops masking
            // these views; nothing else depends on it.
            if NSStringFromClass(type(of: view)).contains("RemoteView") { return .remoteView }
        }
        // Before the text checks, which return: a text input drawn with Metal
        // is still media. `keroseenShowContent` skips only this check: the
        // checks above come first, and the text checks below still run.
        if holdsMedia(view, rules), !view.keroseenContentShown { return .media }
        if let field = view as? UITextField {
            if field.isSecureTextEntry { return .secureEntry }
            if let type = field.textContentType, alwaysMaskedContentTypes.contains(type) { return .sensitiveContentType }
            return rules.maskTextInputs ? .textInput : nil
        }
        if let textView = view as? UITextView {
            if textView.isSecureTextEntry { return .secureEntry }
            if let type = textView.textContentType, alwaysMaskedContentTypes.contains(type) { return .sensitiveContentType }
            return rules.maskTextInputs && textView.isEditable ? .textInput : nil
        }
        if let input = view as? UITextInput {
            if input.isSecureTextEntry == true { return .secureEntry }
            if let type = input.textContentType ?? nil, alwaysMaskedContentTypes.contains(type) { return .sensitiveContentType }
            return rules.maskTextInputs ? .textInput : nil
        }
        return nil
    }

    /// Looked up by name so the SDK doesn't link WebKit.
    private static let webViewClass: AnyClass? = NSClassFromString("WKWebView")

    /// The layers camera previews, video drawn frame by frame, and Metal and
    /// OpenGL drawing come in: a video call is masked when it's drawn in one. Whether `drawHierarchy` draws their frames isn't documented,
    /// so they're masked whole. Looked up by name, like the web view, so the
    /// SDK links nothing new for them.
    private static let mediaLayerClasses: [AnyClass] = [
        "AVCaptureVideoPreviewLayer", "AVSampleBufferDisplayLayer", "CAMetalLayer", "CAEAGLLayer",
    ].compactMap { NSClassFromString($0) }
    /// A video player's layer: the app's own, `AVPlayerViewController`'s and
    /// SwiftUI's `VideoPlayer`'s. Masked only when the app says (`maskVideo`);
    /// whatever is in it, under it or beside it is judged by its own rules.
    private static let playerLayerClass: AnyClass? = NSClassFromString("AVPlayerLayer")
    /// MetalKit's view, by name too. Its layer is a `CAMetalLayer`, so this
    /// is a second net, not the only one.
    private static let metalViewClass: AnyClass? = NSClassFromString("MTKView")

    /// The view is an `MTKView`, or its layer, or a layer under it that isn't
    /// a view's own (at any depth), is a camera, video or GPU layer the rules
    /// mask. Another view's own layer is that view's to answer for: the scan
    /// reaches it.
    static func holdsMedia(_ view: UIView, _ rules: MaskRules) -> Bool {
        guard rules.maskMedia || rules.maskVideo else { return false }
        if drawsMedia(view, rules) { return true }
        // Most views have no layers but their subviews', so there's nothing to
        // walk. (Not known by counting subviews: UIKit lists a layer's
        // delegate view among them.)
        var stack = looseSublayers(of: view.layer)
        while let layer = stack.popLast() {
            guard isShown(layer) else { continue }
            if isMediaLayer(layer, rules) { return true }
            stack += looseSublayers(of: layer)
        }
        return false
    }

    /// The sublayers that aren't a view's own.
    private static func looseSublayers(of layer: CALayer) -> [CALayer] {
        var out: [CALayer] = []
        for sublayer in layer.sublayers ?? [] where owner(of: sublayer) == nil { out.append(sublayer) }
        return out
    }

    /// The view itself is an `MTKView`, or its own layer is a media layer.
    private static func drawsMedia(_ view: UIView, _ rules: MaskRules) -> Bool {
        if rules.maskMedia, let metalView = metalViewClass, view.isKind(of: metalView) { return true }
        return isMediaLayer(view.layer, rules)
    }

    // Not inlined: inlined into its two callers it's about 150 bytes more.
    @inline(never)
    private static func isMediaLayer(_ layer: CALayer, _ rules: MaskRules) -> Bool {
        if let playerLayer = playerLayerClass, layer.isKind(of: playerLayer) { return rules.maskVideo }
        return rules.maskMedia && mediaLayerClasses.contains { layer.isKind(of: $0) }
    }

    /// The view whose own layer this is, which goes with its view. A layer
    /// whose delegate is some other view isn't that view's: an app can set one.
    private static func owner(of layer: CALayer) -> UIView? {
        guard let view = layer.delegate as? UIView, view.layer === layer else { return nil }
        return view
    }

    /// Scans `root` and everything in it. Rects are in `root`'s coordinates.
    static func scan(_ root: UIView, rules: MaskRules, extraRegions: [CGRect] = []) -> Result {
        var result = Result()
        func mask(_ rects: [CGRect?], isPrivate: Bool) {
            for rect in rects {
                guard let rect else {
                    result.failClosed = true
                    continue
                }
                if !rect.isEmpty {
                    result.rects.append(rect)
                    if isPrivate { result.privateRects.append(rect) }
                }
            }
        }
        var stack: [UIView] = [root]
        let seen = NSHashTable<UIView>(options: .objectPointerPersonality)
        seen.add(root)
        while let view = stack.popLast() {
            guard isVisible(view) else { continue }
            if view !== root, let why = reason(for: view, rules: rules) {
                // A masked view hides its whole subtree, including subviews
                // and layers that draw outside its bounds.
                for covered in [view] + descendants(of: view) {
                    mask((covered === view || !covered.bounds.isEmpty ? [rect(of: covered, in: root)] : [])
                        + (covered.layer.masksToBounds ? [] : looseLayerRects(of: covered, in: root)), isPrivate: why == .privateMarker)
                }
                continue
            }
            push(subviewsOf: view, onto: &stack, seen: seen)
        }
        // The root (the window) isn't asked `reason(for:)`, so media on its
        // own layer is masked here: that layer whole, or else the layers on it
        // that aren't a subview's, whether or not the root clips.
        if holdsMedia(root, rules), !root.keroseenContentShown {
            mask(drawsMedia(root, rules) ? [rect(of: root, in: root)] : looseLayerRects(of: root, in: root), isPrivate: false)
        }
        for region in extraRegions {
            guard region.isFiniteRect else {
                result.failClosed = true
                continue
            }
            if !region.isEmpty {
                result.rects.append(region.insetBy(dx: -1, dy: -1))
                result.privateRects.append(region.insetBy(dx: -1, dy: -1))
            }
        }
        return result
    }

    /// Hidden views draw nothing, but the screen can lag the model: a view
    /// fading out, or hidden since the last frame, shows until its
    /// presentation layer says otherwise.
    private static func isVisible(_ view: UIView) -> Bool {
        isShown(view.layer)
    }

    /// The same for a layer (a view's `isHidden` and `alpha` are its layer's).
    static func isShown(_ layer: CALayer) -> Bool {
        if !layer.isHidden && layer.opacity > 0.01 { return true }
        guard let shown = layer.presentation() else { return false }
        return !shown.isHidden && shown.opacity > 0.01
    }

    private static func descendants(of view: UIView) -> [UIView] {
        var out: [UIView] = []
        var stack: [UIView] = []
        let seen = NSHashTable<UIView>(options: .objectPointerPersonality)
        seen.add(view)
        push(subviewsOf: view, onto: &stack, seen: seen, inside: true)
        while let next = stack.popLast() {
            guard isVisible(next) else { continue }
            out.append(next)
            push(subviewsOf: next, onto: &stack, seen: seen, inside: true)
        }
        return out
    }

    /// What's drawn inside a view is what's under its layer, which UIKit's
    /// `subviews` doesn't always say: it's a cache that `addSublayer` doesn't
    /// update, and it lists a layer's delegate view too, even the view itself
    /// or an ancestor. So a real subview whose layer is right under this
    /// view's is walked every time: the layer tree is a tree, so it never
    /// comes round again. A view an app placed by its layer alone
    /// (`addSublayer(view.layer)`, no `addSubview`), straight on this view's
    /// layer or under a layer that isn't a view's, is found through the
    /// layers, listed or not, and walked once. Any other view UIKit lists is
    /// walked once at most, and not at all for what's `inside` a masked view,
    /// since it isn't.
    private static func push(subviewsOf view: UIView, onto stack: inout [UIView], seen: NSHashTable<UIView>, inside: Bool = false) {
        func once(_ other: UIView) {
            if seen.contains(other) { return }
            seen.add(other)
            stack.append(other)
        }
        for subview in view.subviews {
            if subview.superview === view, subview.layer.superlayer === view.layer { stack.append(subview) } else if !inside { once(subview) }
        }
        var layers = [view.layer]
        while let layer = layers.popLast() {
            for sublayer in layer.sublayers ?? [] {
                guard let placed = owner(of: sublayer) else {
                    layers.append(sublayer)
                    continue
                }
                // Right under this view's layer, a real subview is the loop's.
                if layer !== view.layer || placed.superview !== view { once(placed) }
            }
        }
    }

    /// Layers that aren't a view's own (a view's layer goes with its view), which
    /// can draw anywhere unless a parent clips them (the caller checks the
    /// view itself). Nil if one can't be resolved.
    private static func looseLayerRects(of view: UIView, in root: UIView) -> [CGRect?] {
        var out: [CGRect?] = []
        var stack = looseSublayers(of: view.layer)
        while let layer = stack.popLast() {
            if layer.isHidden { continue }
            let rect = layer.convert(layer.bounds, to: root.layer)
            out.append(rect.isFiniteRect ? rect.insetBy(dx: -1, dy: -1) : nil)
            if !layer.masksToBounds { stack += looseSublayers(of: layer) }
        }
        return out
    }

    /// The view's frame in `root`, as laid out and as on screen mid-animation
    /// (the union of both), grown by a point. Nil if it can't be resolved.
    static func rect(of view: UIView, in root: UIView) -> CGRect? {
        var rect = view.convert(view.bounds, to: root)
        if let presentation = view.layer.presentation(), let rootPresentation = root.layer.presentation() {
            let onScreen = presentation.convert(presentation.bounds, to: rootPresentation)
            if onScreen.isFiniteRect { rect = rect.union(onScreen) }
        }
        guard rect.isFiniteRect else { return nil }
        return rect.insetBy(dx: -1, dy: -1)
    }
}

/// The one capture path: screenshots and every frame of a recording come
/// from here, unless a binding's capture hook draws the screenshot
/// (`frame(from:request:)`). The window is drawn and the masks painted in the
/// same drawing context, so an unmasked image never exists outside this
/// function, and nothing downstream (markup, the queue, the encoder) ever
/// sees one.
@MainActor
enum ScreenCapture {
    /// `#8E8E93`, the system grey.
    nonisolated static let maskColor = UIColor(red: 142 / 255, green: 142 / 255, blue: 147 / 255, alpha: 1)

    struct Frame {
        let image: UIImage
        let masks: [CGRect]
        /// The whole image is grey: the window couldn't be drawn, or a region
        /// couldn't be resolved.
        let failedClosed: Bool
    }

    /// How a window is drawn. Production uses `drawHierarchy`; unit tests
    /// without an app use `layer.render`.
    typealias Renderer = @MainActor (UIView, CGRect) -> Bool

    /// A screenshot waits for pending screen updates, so a view removed a
    /// moment ago can't be drawn unmasked from an older frame.
    static let drawHierarchy: Renderer = { view, rect in
        view.drawHierarchy(in: rect, afterScreenUpdates: true)
    }

    /// Recording frames don't force an update at 4 fps; they draw the last
    /// frame on screen and also paint recent frames' masks, which cover
    /// anything that frame still shows.
    static let drawLastFrame: Renderer = { view, rect in
        view.drawHierarchy(in: rect, afterScreenUpdates: false)
    }

    static func capture(_ view: UIView, rules: MaskRules, scale: CGFloat, extraRegions: [CGRect]? = nil,
                        alsoMask previous: [CGRect] = [], renderer: Renderer = drawHierarchy) -> Frame {
        let bounds = view.bounds
        let scan = { MaskScanner.scan(view, rules: rules, extraRegions: extraRegions ?? PrivateRegions.shared.all) }
        let before = scan()
        var masks = before.rects
        var failClosed = before.failClosed
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, scale)
        format.opaque = true
        format.preferredRange = .standard
        var drew = false
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
            UIColor.black.setFill()
            context.fill(bounds)
            drew = bounds.width > 0 && bounds.height > 0 && renderer(view, bounds)
            // Drawing runs any layout still pending, so a field can have moved
            // since the scan (an alert's field rising for the keyboard). Scan
            // again and mask both places.
            let after = scan()
            masks += after.rects
            failClosed = failClosed || after.failClosed
            maskColor.setFill()
            if !drew || failClosed {
                context.fill(bounds)
            } else {
                for rect in masks + previous {
                    context.fill(rect.integral.intersection(bounds.insetBy(dx: -2, dy: -2)))
                }
            }
        }
        return Frame(image: image, masks: masks, failedClosed: !drew || failClosed)
    }

    /// A capture hook's answer as the screenshot (Bindings.swift). It's drawn
    /// again at the request's scale at most, with the answer's masks painted
    /// over it in the same drawing, so a mask the hook listed but didn't
    /// paint is grey all the same. No answer, an image that isn't the
    /// request's size in points (within a point), or a mask that isn't a
    /// finite rectangle, and it's all grey (`failedClosed`).
    static func frame(from answer: Keroseen.CapturedScreen?, request: Keroseen.CaptureRequest) -> Frame {
        var failed = true
        if let size = answer?.image.size, size.width >= 1, size.height >= 1,
           abs(size.width - request.size.width) <= 1, abs(size.height - request.size.height) <= 1 {
            failed = false
            for rect in answer?.masks ?? [] where !rect.isFiniteRect { failed = true }
        }
        let bounds = CGRect(origin: .zero, size: failed ? request.size : answer?.image.size ?? .zero)
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, min(answer?.image.scale ?? 1, request.scale))
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
            maskColor.setFill()
            context.fill(bounds) // under any transparency in the hook's image
            guard !failed, let answer else { return }
            answer.image.draw(in: bounds)
            for rect in answer.masks {
                context.fill(rect.integral.intersection(bounds.insetBy(dx: -2, dy: -2)))
            }
        }
        return Frame(image: image, masks: failed ? [] : answer?.masks ?? [], failedClosed: failed)
    }

    /// What's masked in `view` right now, without drawing it.
    static func masks(in view: UIView, rules: MaskRules) -> [CGRect] {
        MaskScanner.scan(view, rules: rules, extraRegions: PrivateRegions.shared.all).rects
    }

    /// The key window of the foreground scene, never one of the SDK's own.
    static func hostKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let ordered = scenes.filter { $0.activationState == .foregroundActive } + scenes.filter { $0.activationState == .foregroundInactive }
        for key in [true, false] {
            for scene in ordered {
                if let window = hostWindow(in: scene, key: key) { return window }
            }
        }
        return nil
    }

    /// The app's key window in `scene`, or (not `key`) its first visible one:
    /// an app window at the normal level, never the SDK's, the keyboard's, or
    /// another SDK's window above the app that has become key.
    static func hostWindow(in scene: UIWindowScene?, key: Bool) -> UIWindow? {
        guard let scene else { return nil }
        for window in scene.windows where Engine.isHostAppWindow(window) {
            if key ? window.isKeyWindow : !window.isHidden { return window }
        }
        return nil
    }

    /// JPEG for upload: 2× at most, under 5 MB.
    nonisolated static func jpeg(_ image: UIImage, limit: Int = 5 * 1024 * 1024) -> Data? {
        for quality in [0.8, 0.6, 0.4] as [CGFloat] {
            if let data = image.jpegData(compressionQuality: quality), data.count <= limit { return data }
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let smaller = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(at: .zero) }
        return smaller.jpegData(compressionQuality: 0.5)
    }

    /// A plain grey image (for drafts in tests and previews; a screenshot
    /// the reporter switches off is simply not sent).
    static func placeholder(size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: max(1, size.width), height: max(1, size.height)), format: format).image { context in
            maskColor.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }
}

/// The SDK's own windows, which are never captured and never get a tap
/// observer.
protocol KeroseenWindow: UIWindow {}
