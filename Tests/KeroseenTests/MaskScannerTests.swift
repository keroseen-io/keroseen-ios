import AVFoundation
import MetalKit
import UIKit
import WebKit
import XCTest
@testable import Keroseen

/// What gets masked, and that masking fails closed. These run without an
/// app, so they draw with `layer.render`; the app-hosted pixel tests in
/// `Example/` repeat the pixel checks through the real `drawHierarchy`.
@MainActor
final class MaskScannerTests: XCTestCase {
    let lenient = MaskRules(maskTextInputs: false, maskWebViews: false)
    /// The same, with video players masked too.
    let lenientButVideo = MaskRules(maskTextInputs: false, maskWebViews: false, maskVideo: true)

    private func field(_ configure: (UITextField) -> Void) -> UITextField {
        let f = UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
        configure(f)
        return f
    }

    func testSecureFieldsAreAlwaysMasked() {
        XCTAssertEqual(MaskScanner.reason(for: field { $0.isSecureTextEntry = true }, rules: lenient), .secureEntry)
        let view = UITextView()
        view.isSecureTextEntry = true
        XCTAssertEqual(MaskScanner.reason(for: view, rules: lenient), .secureEntry)
    }

    func testOneTimeCodeCardAndPasswordFieldsAreAlwaysMasked() {
        for type: UITextContentType in [.oneTimeCode, .creditCardNumber, .password, .newPassword] {
            XCTAssertEqual(MaskScanner.reason(for: field { $0.textContentType = type }, rules: lenient), .sensitiveContentType, type.rawValue)
        }
        if #available(iOS 17.0, *) {
            for type: UITextContentType in [.creditCardSecurityCode, .creditCardExpiration, .creditCardName] {
                XCTAssertEqual(MaskScanner.reason(for: field { $0.textContentType = type }, rules: lenient), .sensitiveContentType, type.rawValue)
            }
        }
    }

    func testOtherTextInputsFollowTheRule() {
        let plain = field { $0.textContentType = .name }
        XCTAssertNil(MaskScanner.reason(for: plain, rules: lenient))
        XCTAssertEqual(MaskScanner.reason(for: plain, rules: .strict), .textInput)
        let editable = UITextView()
        XCTAssertEqual(MaskScanner.reason(for: editable, rules: .strict), .textInput)
        let readOnly = UITextView()
        readOnly.isEditable = false
        XCTAssertNil(MaskScanner.reason(for: readOnly, rules: .strict), "a read-only text view is a label")
        XCTAssertNil(MaskScanner.reason(for: UILabel(), rules: .strict))
    }

    func testPrivateViewsAreMasked() {
        let view = UIView()
        XCTAssertNil(MaskScanner.reason(for: view, rules: lenient))
        view.keroseenPrivate = true
        XCTAssertEqual(MaskScanner.reason(for: view, rules: lenient), .privateMarker)
        view.keroseenPrivate = false
        XCTAssertNil(MaskScanner.reason(for: view, rules: lenient))
        XCTAssertTrue(PrivateMarkerView(frame: .zero).keroseenPrivate)
    }

    func testScanFindsNestedRegionsInRootCoordinates() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let card = UIView(frame: CGRect(x: 20, y: 100, width: 260, height: 200))
        root.addSubview(card)
        let cvc = field { $0.isSecureTextEntry = true; $0.frame = CGRect(x: 10, y: 50, width: 80, height: 30) }
        card.addSubview(cvc)
        let hidden = field { $0.isSecureTextEntry = true; $0.isHidden = true; $0.frame = CGRect(x: 0, y: 0, width: 50, height: 50) }
        root.addSubview(hidden)
        let invisible = field { $0.isSecureTextEntry = true; $0.alpha = 0; $0.frame = CGRect(x: 0, y: 400, width: 50, height: 50) }
        root.addSubview(invisible)

        let result = MaskScanner.scan(root, rules: lenient, extraRegions: [])
        XCTAssertFalse(result.failClosed)
        let field = CGRect(x: 29, y: 149, width: 82, height: 32)
        XCTAssertEqual(result.rects.first, field, "the field, in root coordinates, grown by a point")
        XCTAssertTrue(result.rects.allSatisfy { field.contains($0) }, "its own subviews are inside it; the hidden fields aren't masked")
    }

    func testAPrivateViewMasksSubviewsThatOverflowIt() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let box = UIView(frame: CGRect(x: 10, y: 10, width: 50, height: 50))
        box.keroseenPrivate = true
        box.clipsToBounds = false
        let overflow = UILabel(frame: CGRect(x: 40, y: 40, width: 200, height: 20))
        box.addSubview(overflow)
        root.addSubview(box)
        let rects = MaskScanner.scan(root, rules: lenient, extraRegions: []).rects
        XCTAssertTrue(rects.contains(CGRect(x: 9, y: 9, width: 52, height: 52)))
        XCTAssertTrue(rects.contains(CGRect(x: 49, y: 49, width: 202, height: 22)))
    }

    func testSwiftUIRegionsAreMaskedAndAnUnresolvableOneFailsClosed() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let ok = MaskScanner.scan(root, rules: lenient, extraRegions: [CGRect(x: 10, y: 10, width: 20, height: 20)])
        XCTAssertEqual(ok.rects, [CGRect(x: 9, y: 9, width: 22, height: 22)])
        XCTAssertFalse(ok.failClosed)
        let bad = MaskScanner.scan(root, rules: lenient, extraRegions: [CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)])
        XCTAssertTrue(bad.failClosed)
        let infinite = MaskScanner.scan(root, rules: lenient, extraRegions: [.infinite])
        XCTAssertTrue(infinite.failClosed)
    }

    // MARK: Camera, video and Metal

    /// The layers camera previews, video and GPU drawing come in, made as an
    /// app makes them (none needs a session, a player or a device).
    private func mediaLayers() -> [(String, CALayer)] {
        var layers: [(String, CALayer)] = [
            ("AVCaptureVideoPreviewLayer", AVCaptureVideoPreviewLayer()),
            ("AVPlayerLayer", AVPlayerLayer()),
            ("AVSampleBufferDisplayLayer", AVSampleBufferDisplayLayer()),
            ("CAMetalLayer", CAMetalLayer()),
        ]
        // OpenGL ES is deprecated, so it's made by name (no warning) where it's still there.
        if let gl = NSClassFromString("CAEAGLLayer") as? CALayer.Type { layers.append(("CAEAGLLayer", gl.init())) }
        return layers
    }

    func testViewsBackedByCameraVideoOrMetalLayersAreMaskedWhole() {
        let views: [UIView] = [PreviewBacked(), SampleBufferBacked(), MetalBacked(), MTKView(frame: .zero, device: nil)]
        for view in views {
            XCTAssertEqual(MaskScanner.reason(for: view, rules: lenient), .media, "\(type(of: view))")
        }
        XCTAssertNil(MaskScanner.reason(for: PlayerBacked(), rules: lenient), "a video player shows")
        XCTAssertEqual(MaskScanner.reason(for: PlayerBacked(), rules: lenientButVideo), .media, "unless the app masks video")
        XCTAssertNil(MaskScanner.reason(for: UIView(), rules: lenient), "a plain view isn't media")
        XCTAssertNil(MaskScanner.reason(for: UIImageView(), rules: lenient))
    }

    func testAPlainViewHostingAMediaLayerIsMasked() {
        for (name, layer) in mediaLayers() {
            let host = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
            layer.frame = host.bounds
            host.layer.addSublayer(layer)
            XCTAssertEqual(MaskScanner.reason(for: host, rules: lenient), name == "AVPlayerLayer" ? nil : .media, name)
            XCTAssertEqual(MaskScanner.reason(for: host, rules: lenientButVideo), .media, name)
        }
    }

    /// `maskMedia` and `maskVideo` each cover their own layers, whatever the
    /// other says.
    func testMaskMediaAndMaskVideoEachCoverTheirOwnLayers() {
        for (media, video) in [(true, false), (true, true), (false, true), (false, false)] {
            let rules = MaskRules(maskTextInputs: false, maskWebViews: false, maskMedia: media, maskVideo: video)
            for (name, layer) in mediaLayers() {
                let host = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
                host.layer.addSublayer(layer)
                XCTAssertEqual(MaskScanner.reason(for: host, rules: rules) == .media, name == "AVPlayerLayer" ? video : media,
                               "\(name), maskMedia \(media), maskVideo \(video)")
            }
            XCTAssertEqual(MaskScanner.reason(for: MTKView(frame: .zero, device: nil), rules: rules) == .media, media)
        }
    }

    /// A video that's shown, hosting or sitting beside something that's
    /// masked, doesn't show it.
    func testAVideoDoesntUnmaskWhatItHoldsOrSitsBeside() {
        // Beside: a host with a player's layer and a camera's, in either order, is masked whole.
        for previewFirst in [true, false] {
            let host = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
            let layers: [CALayer] = [AVCaptureVideoPreviewLayer(), AVPlayerLayer()]
            for layer in previewFirst ? layers : layers.reversed() { host.layer.addSublayer(layer) }
            XCTAssertEqual(MaskScanner.reason(for: host, rules: lenient), .media, "the preview first: \(previewFirst)")
        }
        // Under it: a masked layer anywhere under a player's layer.
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let player = AVPlayerLayer()
        let plain = CALayer()
        player.addSublayer(plain)
        plain.addSublayer(CAMetalLayer())
        host.layer.addSublayer(player)
        XCTAssertEqual(MaskScanner.reason(for: host, rules: lenient), .media)
        let backed = PlayerBacked()
        backed.layer.addSublayer(AVSampleBufferDisplayLayer())
        XCTAssertEqual(MaskScanner.reason(for: backed, rules: lenient), .media, "or under a view's own player layer")

        // Inside it: the views in a player's view, and one placed by its layer alone on a player's layer.
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let video = PlayerBacked(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        root.addSubview(video)
        let secure = field { $0.isSecureTextEntry = true; $0.frame = CGRect(x: 10, y: 10, width: 80, height: 30) }
        let name = UILabel(frame: CGRect(x: 10, y: 60, width: 80, height: 30))
        name.keroseenPrivate = true
        let web = WKWebView(frame: CGRect(x: 10, y: 110, width: 80, height: 30))
        let game = MetalBacked(frame: CGRect(x: 10, y: 160, width: 80, height: 30))
        let camera = UIView(frame: CGRect(x: 10, y: 210, width: 80, height: 30))
        let preview = AVCaptureVideoPreviewLayer()
        preview.frame = camera.bounds
        camera.layer.addSublayer(preview)
        for view in [secure, name, web, game, camera] { video.addSubview(view) }
        let loose = AVPlayerLayer()
        loose.frame = CGRect(x: 0, y: 420, width: 300, height: 150)
        root.layer.addSublayer(loose)
        let code = field { $0.textContentType = .oneTimeCode; $0.frame = CGRect(x: 10, y: 10, width: 80, height: 30) }
        loose.addSublayer(code.layer)
        let rules = MaskRules(maskTextInputs: false, maskWebViews: true)
        let scan = MaskScanner.scan(root, rules: rules)
        XCTAssertFalse(scan.failClosed)
        let expected = [10, 60, 110, 160, 210, 430].map { CGRect(x: 9, y: CGFloat($0) - 1, width: 82, height: 32) }
        for rect in expected { XCTAssertTrue(scan.rects.contains(rect), "\(rect)") }
        XCTAssertTrue(scan.rects.allSatisfy { rect in expected.contains { $0.contains(rect) } }, "and the videos show: \(scan.rects)")
    }

    /// Subclasses go with their class: a player's layer shows, a camera's doesn't.
    func testSubclassesOfTheLayersGoWithThem() {
        final class Player: AVPlayerLayer {}
        final class Preview: AVCaptureVideoPreviewLayer {}
        for (layer, masked) in [(Player(), false), (Preview(), true)] as [(CALayer, Bool)] {
            let host = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
            host.layer.addSublayer(layer)
            XCTAssertEqual(MaskScanner.reason(for: host, rules: lenient) == .media, masked, "\(type(of: layer))")
            XCTAssertEqual(MaskScanner.reason(for: host, rules: lenientButVideo), .media, "\(type(of: layer))")
        }
    }

    /// A private marker wins over a video that's shown: on the player's view,
    /// on a view above it, on one over it, or a SwiftUI region.
    func testAPrivateMarkerMasksAVideo() {
        func screen() -> (root: UIView, holder: UIView, video: PlayerBacked) {
            let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
            let holder = UIView(frame: CGRect(x: 10, y: 10, width: 200, height: 200))
            let video = PlayerBacked(frame: CGRect(x: 10, y: 10, width: 100, height: 60))
            holder.addSubview(video)
            root.addSubview(holder)
            return (root, holder, video)
        }
        let videoRect = CGRect(x: 19, y: 19, width: 102, height: 62)
        let shown = screen()
        XCTAssertEqual(MaskScanner.scan(shown.root, rules: lenient).rects, [], "shown")

        let onIt = screen()
        onIt.video.keroseenPrivate = true
        onIt.video.keroseenShowContent = true
        XCTAssertEqual(MaskScanner.scan(onIt.root, rules: lenient).privateRects.first, videoRect)
        XCTAssertEqual(MaskScanner.reason(for: onIt.video, rules: lenientButVideo), .privateMarker)

        let above = screen()
        above.holder.keroseenPrivate = true
        XCTAssertTrue(MaskScanner.scan(above.root, rules: lenient).privateRects.contains(videoRect), "with everything in the private view")

        let over = screen()
        let cover = UIView(frame: CGRect(x: 0, y: 0, width: 50, height: 60))
        cover.keroseenPrivate = true
        over.video.addSubview(cover)
        XCTAssertEqual(MaskScanner.scan(over.root, rules: lenient).rects, [CGRect(x: 19, y: 19, width: 52, height: 62)], "only what's private")

        let region = screen()
        XCTAssertEqual(MaskScanner.scan(region.root, rules: lenient, extraRegions: [CGRect(x: 20, y: 20, width: 100, height: 60)]).rects, [videoRect])
        XCTAssertTrue(MaskScanner.scan(region.root, rules: lenient, extraRegions: [.infinite]).failClosed)
    }

    func testAMediaLayerTwoLevelsDownIsFound() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let outer = CALayer()
        let inner = CALayer()
        host.layer.addSublayer(outer)
        outer.addSublayer(inner)
        inner.addSublayer(AVCaptureVideoPreviewLayer())
        XCTAssertEqual(MaskScanner.reason(for: host, rules: lenient), .media)
    }

    /// A media layer that belongs to a subview masks that subview, not every
    /// view above it.
    func testOnlyTheViewThatHoldsTheMediaIsMasked() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let card = UIView(frame: CGRect(x: 20, y: 100, width: 260, height: 200))
        root.addSubview(card)
        let player = PlayerBacked(frame: CGRect(x: 10, y: 10, width: 100, height: 50))
        card.addSubview(player)
        XCTAssertNil(MaskScanner.reason(for: card, rules: lenientButVideo))
        XCTAssertEqual(MaskScanner.reason(for: player, rules: lenientButVideo), .media)
        XCTAssertEqual(MaskScanner.scan(root, rules: lenient).rects, [], "shown unless the app masks video")
        let rects = MaskScanner.scan(root, rules: lenientButVideo).rects
        let playerRect = CGRect(x: 29, y: 109, width: 102, height: 52)
        XCTAssertEqual(rects.first, playerRect, "the player, in root coordinates, grown by a point")
        XCTAssertTrue(rects.allSatisfy { playerRect.contains($0) }, "and nothing outside it")
    }

    func testAMediaLayerOutsideItsViewIsCoveredToo() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let host = UIView(frame: CGRect(x: 10, y: 10, width: 50, height: 50)) // doesn't clip
        let preview = AVCaptureVideoPreviewLayer()
        preview.frame = CGRect(x: 0, y: 100, width: 200, height: 100)
        host.layer.addSublayer(preview)
        root.addSubview(host)
        let result = MaskScanner.scan(root, rules: lenient)
        XCTAssertFalse(result.failClosed)
        XCTAssertTrue(result.rects.contains(CGRect(x: 9, y: 9, width: 52, height: 52)), "the view")
        XCTAssertTrue(result.rects.contains(CGRect(x: 9, y: 109, width: 202, height: 102)), "the preview, outside it")
        XCTAssertTrue(result.privateRects.isEmpty, "media isn't private: a tap on it still records where")
    }

    /// The root (the window) isn't asked why it's masked, since that would
    /// grey the whole capture, but a media layer straight on its own layer is
    /// still masked, whether or not the window clips.
    func testAMediaLayerOnTheRootsOwnLayerIsMasked() {
        for clips in [false, true] {
            let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
            root.clipsToBounds = clips
            root.addSubview(UILabel(frame: CGRect(x: 10, y: 10, width: 100, height: 30)))
            let player = AVPlayerLayer()
            player.frame = CGRect(x: 0, y: 400, width: 300, height: 150)
            root.layer.addSublayer(player)
            let result = MaskScanner.scan(root, rules: lenientButVideo)
            let playerRect = CGRect(x: -1, y: 399, width: 302, height: 152)
            XCTAssertFalse(result.failClosed)
            XCTAssertEqual(result.rects.first, playerRect, "the player (clips: \(clips))")
            XCTAssertTrue(result.rects.allSatisfy { playerRect.contains($0) }, "and nothing outside it: the label shows")
            XCTAssertTrue(result.privateRects.isEmpty)
            XCTAssertEqual(MaskScanner.scan(root, rules: lenient).rects, [], "a video shows unless the app masks video")

            // A camera preview beside it is masked by default, and the player with it.
            let preview = AVCaptureVideoPreviewLayer()
            preview.frame = CGRect(x: 0, y: 200, width: 300, height: 150)
            root.layer.addSublayer(preview)
            let previewRect = CGRect(x: -1, y: 199, width: 302, height: 152)
            let both = MaskScanner.scan(root, rules: lenient).rects
            XCTAssertTrue(both.contains(previewRect), "the preview (clips: \(clips))")
            XCTAssertTrue(both.allSatisfy { previewRect.contains($0) || playerRect.contains($0) }, "and nothing outside them")
            var off = lenient
            off.maskMedia = false
            XCTAssertEqual(MaskScanner.scan(root, rules: off).rects, [], "unless the app turns it off")
            root.keroseenShowContent = true
            XCTAssertEqual(MaskScanner.scan(root, rules: lenientButVideo).rects, [], "or shows the window's content")
        }

        // A root that is itself a Metal view is masked whole.
        let metalRoot = MetalBacked(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        XCTAssertEqual(MaskScanner.scan(metalRoot, rules: lenient).rects, [CGRect(x: -1, y: -1, width: 302, height: 602)])
    }

    /// A layer is a view's own only if it's that view's `layer`: one whose
    /// delegate is some other view (the host, here) is still looked at.
    /// Nothing renders it while the delegate is set: UIKit's delegate methods
    /// crash or hang on a layer that isn't the view's own.
    func testALayerWhoseDelegateIsAnotherViewIsLookedAt() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let host = UIView(frame: CGRect(x: 10, y: 10, width: 100, height: 100))
        root.addSubview(host)
        let metal = CAMetalLayer()
        metal.frame = CGRect(x: 0, y: 150, width: 100, height: 50) // below the host, which doesn't clip
        host.layer.addSublayer(metal)
        let wrapper = CALayer()
        wrapper.addSublayer(AVCaptureVideoPreviewLayer())
        let other = UIView()
        other.layer.addSublayer(wrapper)
        metal.delegate = host
        wrapper.delegate = other
        defer {
            metal.delegate = nil
            wrapper.delegate = nil
            metal.removeFromSuperlayer()
            wrapper.removeFromSuperlayer()
        }

        XCTAssertEqual(MaskScanner.reason(for: host, rules: lenient), .media, "a media layer whose delegate is its host")
        XCTAssertEqual(MaskScanner.reason(for: other, rules: lenient), .media, "a media layer in a wrapper whose delegate is its host")
        let rects = MaskScanner.scan(root, rules: lenient).rects
        XCTAssertTrue(rects.contains(CGRect(x: 9, y: 9, width: 102, height: 102)), "the host")
        XCTAssertTrue(rects.contains(CGRect(x: 9, y: 159, width: 102, height: 52)), "and the layer, outside it")
        XCTAssertNil(MaskScanner.reason(for: UIView(), rules: lenient), "a view's own layer is still the view's")
        // UIKit can list the host among its own subviews now; the walk ends.
        var off = lenient
        off.maskMedia = false
        XCTAssertEqual(MaskScanner.scan(root, rules: off).rects, [])
    }

    /// A view an app places by its layer alone (`addSublayer(view.layer)`
    /// under a layer that isn't a view's, with no `addSubview`) is in no
    /// `subviews` list, but it's drawn: it's found through the layers, with
    /// what's inside it, and only it is masked, not the view it's in.
    func testAViewPlacedByItsLayerAloneIsLookedAt() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        root.backgroundColor = .white
        let host = UIView(frame: CGRect(x: 10, y: 10, width: 280, height: 500))
        root.addSubview(host)
        let wrapper = CALayer()
        wrapper.frame = CGRect(x: 0, y: 100, width: 280, height: 400)
        host.layer.addSublayer(wrapper)
        let camera = PreviewBacked(frame: CGRect(x: 10, y: 10, width: 100, height: 50))
        camera.layer.backgroundColor = UIColor.red.cgColor
        let secure = field { $0.isSecureTextEntry = true; $0.backgroundColor = .red; $0.frame = CGRect(x: 10, y: 100, width: 100, height: 30) }
        let box = UIView(frame: CGRect(x: 10, y: 200, width: 100, height: 100)) // doesn't clip
        let code = field { $0.textContentType = .oneTimeCode; $0.backgroundColor = .red; $0.frame = CGRect(x: 0, y: 150, width: 80, height: 30) }
        box.addSubview(code)
        for view in [camera, secure, box] { wrapper.addSublayer(view.layer) }
        // And one on a layer on the root's own layer.
        let onRoot = field { $0.isSecureTextEntry = true; $0.backgroundColor = .red; $0.frame = CGRect(x: 150, y: 20, width: 100, height: 30) }
        let rootWrapper = CALayer()
        root.layer.addSublayer(rootWrapper)
        rootWrapper.addSublayer(onRoot.layer)
        XCTAssertNil(secure.superview, "no subviews list has it")
        XCTAssertFalse(host.subviews.contains(secure))

        let cameraRect = CGRect(x: 19, y: 119, width: 102, height: 52)
        let secureRect = CGRect(x: 19, y: 209, width: 102, height: 32)
        let codeRect = CGRect(x: 19, y: 459, width: 82, height: 32)
        let onRootRect = CGRect(x: 149, y: 19, width: 102, height: 32)
        for rules in [lenient, .strict] {
            let result = MaskScanner.scan(root, rules: rules)
            XCTAssertFalse(result.failClosed)
            XCTAssertTrue(result.rects.contains(cameraRect), "the camera preview")
            XCTAssertTrue(result.rects.contains(secureRect), "the secure field")
            XCTAssertTrue(result.rects.contains(codeRect), "a field in a view placed the same way")
            XCTAssertTrue(result.rects.contains(onRootRect), "a field placed on the root's layer")
            XCTAssertTrue(result.rects.allSatisfy { rect in [cameraRect, secureRect, codeRect, onRootRect].contains { $0.contains(rect) } },
                          "and nothing else: not the host")
        }
        XCTAssertNil(MaskScanner.reason(for: host, rules: lenient), "the host isn't masked whole: the views are, each for itself")
        var off = lenient
        off.maskMedia = false
        let rects = MaskScanner.scan(root, rules: off).rects
        XCTAssertFalse(rects.contains(cameraRect), "a camera preview shows when the app turns media masking off")
        XCTAssertTrue(rects.contains(secureRect), "a secure field never does")

        // In pixels, through the capture.
        let drawn = Pixels(UIGraphicsImageRenderer(bounds: root.bounds).image { root.layer.render(in: $0.cgContext) })
        XCTAssertGreaterThan(drawn.count(Pixels.isSecretRed), 10_000, "they're drawn, to be masked")
        let frame = ScreenCapture.capture(root, rules: lenient, scale: 1, extraRegions: [], renderer: layerRender)
        XCTAssertFalse(frame.failedClosed)
        XCTAssertEqual(Pixels(frame.image).count(Pixels.isSecretRed), 0)
    }

    /// The same placed straight on a view's own layer. UIKit's `subviews` is
    /// a cache that `addSublayer` doesn't update: once a view with a subview
    /// has had its list read (every scan reads them all), a view placed on its
    /// layer isn't in it. It's found through the layers all the same, and only
    /// it is masked, not the view it's on.
    func testAViewPlacedStraightOnAViewsLayerIsLookedAtThoughUIKitDoesntListIt() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        root.backgroundColor = .white
        let host = UIView(frame: CGRect(x: 10, y: 10, width: 280, height: 500))
        host.addSubview(UILabel(frame: CGRect(x: 10, y: 10, width: 100, height: 20)))
        root.addSubview(host)
        _ = MaskScanner.scan(root, rules: .strict) // an earlier capture
        let camera = PreviewBacked(frame: CGRect(x: 10, y: 100, width: 100, height: 50))
        camera.layer.backgroundColor = UIColor.red.cgColor
        let secure = field { $0.isSecureTextEntry = true; $0.backgroundColor = .red; $0.frame = CGRect(x: 10, y: 200, width: 100, height: 30) }
        host.layer.addSublayer(camera.layer)
        host.layer.addSublayer(secure.layer)
        XCTAssertFalse(host.subviews.contains(camera), "UIKit doesn't list them")
        XCTAssertFalse(host.subviews.contains(secure))

        let cameraRect = CGRect(x: 19, y: 109, width: 102, height: 52)
        let secureRect = CGRect(x: 19, y: 209, width: 102, height: 32)
        for rules in [lenient, .strict] {
            let result = MaskScanner.scan(root, rules: rules)
            XCTAssertFalse(result.failClosed)
            XCTAssertTrue(result.rects.contains(cameraRect), "the camera preview")
            XCTAssertTrue(result.rects.contains(secureRect), "the secure field")
            XCTAssertTrue(result.rects.allSatisfy { cameraRect.contains($0) || secureRect.contains($0) }, "and nothing else: not the host")
        }
        var off = lenient
        off.maskMedia = false
        let rects = MaskScanner.scan(root, rules: off).rects
        XCTAssertFalse(rects.contains(cameraRect), "a camera preview shows when the app turns media masking off")
        XCTAssertTrue(rects.contains(secureRect), "a secure field never does")

        let frame = ScreenCapture.capture(root, rules: .strict, scale: 1, extraRegions: [], renderer: layerRender)
        XCTAssertFalse(frame.failedClosed)
        XCTAssertEqual(Pixels(frame.image).count(Pixels.isSecretRed), 0)
    }

    /// And on a private view's layer, drawn outside its bounds: it's inside
    /// the private view, so it's masked with it, though UIKit doesn't list it.
    func testAViewPlacedOnAPrivateViewsLayerIsMaskedWithItThoughUIKitDoesntListIt() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        root.backgroundColor = .white
        let secret = UIView(frame: CGRect(x: 20, y: 100, width: 100, height: 40)) // doesn't clip
        secret.keroseenPrivate = true
        secret.addSubview(UILabel(frame: CGRect(x: 0, y: 0, width: 100, height: 20)))
        root.addSubview(secret)
        let placed = UILabel(frame: CGRect(x: 0, y: 60, width: 100, height: 20)) // below the private view
        placed.backgroundColor = .red
        secret.layer.addSublayer(placed.layer)
        XCTAssertFalse(secret.subviews.contains(placed), "UIKit doesn't list it")

        let placedRect = CGRect(x: 19, y: 159, width: 102, height: 22)
        for rules in [lenient, .strict] {
            let result = MaskScanner.scan(root, rules: rules)
            XCTAssertFalse(result.failClosed)
            XCTAssertTrue(result.rects.contains(CGRect(x: 19, y: 99, width: 102, height: 42)), "the private view")
            XCTAssertTrue(result.privateRects.contains(placedRect), "and the view placed on it, as private")
        }
        let frame = ScreenCapture.capture(root, rules: .strict, scale: 1, extraRegions: [], renderer: layerRender)
        XCTAssertFalse(frame.failedClosed)
        XCTAssertEqual(Pixels(frame.image).count(Pixels.isSecretRed), 0)
    }

    /// A masked view with a layer whose delegate is an ancestor: UIKit lists
    /// the ancestor among the masked view's subviews, but it isn't inside, so
    /// it isn't masked with it (with the window as the delegate, the whole
    /// capture was grey). A view placed by its layer straight on the masked
    /// view's layer, which has no superview, is inside, and stays masked,
    /// whether or not UIKit lists it: it doesn't once the masked view's list
    /// has been read since it last changed, as a scan reads it.
    func testAMaskedViewMasksWhatsInsideItNotAViewUIKitOnlyLists() {
        for delegateIsRoot in [true, false] {
            for readFirst in [false, true] {
                let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
                let card = UIView(frame: CGRect(x: 20, y: 100, width: 260, height: 200))
                root.addSubview(card)
                root.addSubview(UILabel(frame: CGRect(x: 10, y: 400, width: 100, height: 30)))
                let secret = UIView(frame: CGRect(x: 10, y: 10, width: 100, height: 40)) // doesn't clip
                secret.keroseenPrivate = true
                card.addSubview(secret)
                secret.addSubview(UILabel(frame: CGRect(x: 0, y: 20, width: 100, height: 20)))
                let drawn = CALayer()
                drawn.frame = CGRect(x: 0, y: 0, width: 50, height: 20)
                secret.layer.addSublayer(drawn)
                let ancestor = delegateIsRoot ? root : card
                drawn.delegate = ancestor
                defer { drawn.delegate = nil }
                if readFirst { _ = secret.subviews }
                let placed = UILabel(frame: CGRect(x: 0, y: 60, width: 100, height: 20)) // below the secret
                secret.layer.addSublayer(placed.layer)
                let which = "\(delegateIsRoot ? "root" : "card"), list read first: \(readFirst)"
                XCTAssertTrue(secret.subviews.contains(ancestor), "UIKit lists the ancestor (\(which))")
                XCTAssertEqual(secret.subviews.contains(placed), !readFirst, "and the placed view only if the list wasn't read (\(which))")
                XCTAssertNil(placed.superview)

                let secretRect = CGRect(x: 29, y: 109, width: 102, height: 42)
                let placedRect = CGRect(x: 29, y: 169, width: 102, height: 22)
                let rects = MaskScanner.scan(root, rules: lenient).rects
                XCTAssertTrue(rects.contains(secretRect), "the private view (\(which))")
                XCTAssertTrue(rects.contains(placedRect), "a view placed by its layer on it (\(which))")
                XCTAssertEqual(rects.filter { $0 == placedRect }.count, 1, "walked once, listed or not (\(which))")
                XCTAssertTrue(rects.allSatisfy { secretRect.contains($0) || placedRect.contains($0) },
                              "and nothing else: not the ancestor or what's in it (\(which))")
            }
        }
    }

    /// The walk ends however a layer's delegate is set. Here two views placed
    /// by their layers each sit under a layer whose delegate is the other,
    /// and each has a layer whose delegate is the other, so UIKit lists each
    /// among the other's subviews and could take each for the other's
    /// superview.
    func testTheWalkEndsWhateverTheLayersDelegatesAre() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let a = UIView(frame: CGRect(x: 10, y: 10, width: 200, height: 300))
        let x = field { $0.isSecureTextEntry = true; $0.frame = CGRect(x: 10, y: 10, width: 100, height: 30) }
        let aAbove = CALayer(), inA = CALayer(), xAbove = CALayer(), inX = CALayer()
        root.layer.addSublayer(aAbove)
        aAbove.addSublayer(a.layer)
        a.layer.addSublayer(inA)
        inA.addSublayer(xAbove)
        xAbove.addSublayer(x.layer)
        x.layer.addSublayer(inX)
        aAbove.delegate = x
        inA.delegate = x
        xAbove.delegate = a
        inX.delegate = a
        defer { for layer in [aAbove, inA, xAbove, inX] { layer.delegate = nil } }

        let xRect = CGRect(x: 19, y: 19, width: 102, height: 32)
        var off = lenient
        off.maskMedia = false
        for rules in [lenient, .strict, off] {
            let rects = MaskScanner.scan(root, rules: rules).rects
            XCTAssertTrue(rects.contains(xRect), "the secure field")
            XCTAssertTrue(rects.allSatisfy { xRect.contains($0) }, "and nothing else")
        }
    }

    func testAHiddenMediaLayerDoesntMaskItsView() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let player = AVSampleBufferDisplayLayer()
        player.isHidden = true
        host.layer.addSublayer(player)
        let hiddenParent = CALayer()
        hiddenParent.isHidden = true
        hiddenParent.addSublayer(CAMetalLayer())
        host.layer.addSublayer(hiddenParent)
        XCTAssertNil(MaskScanner.reason(for: host, rules: lenient))
        player.isHidden = false
        XCTAssertEqual(MaskScanner.reason(for: host, rules: lenient), .media)
    }

    func testMediaShowsWhenTheAppTurnsItsMaskingOff() {
        var rules = lenient
        rules.maskMedia = false
        XCTAssertNil(MaskScanner.reason(for: MetalBacked(), rules: rules))
        let host = UIView()
        host.layer.addSublayer(AVCaptureVideoPreviewLayer())
        XCTAssertNil(MaskScanner.reason(for: host, rules: rules))
        XCTAssertTrue(MaskRules.strict.maskMedia)
        XCTAssertTrue(MaskRules.strict.maskVideo)
        XCTAssertTrue(MaskRules(maskTextInputs: false, maskWebViews: false).maskMedia, "on unless it's turned off")
        XCTAssertFalse(MaskRules(maskTextInputs: false, maskWebViews: false).maskVideo, "off unless it's turned on")
    }

    func testShowContentShowsAViewsMediaAndWhatsInsideIt() {
        let game = MTKView(frame: .zero, device: nil)
        XCTAssertFalse(game.keroseenShowContent)
        game.keroseenShowContent = true
        XCTAssertTrue(game.keroseenShowContent)
        XCTAssertNil(MaskScanner.reason(for: game, rules: lenient))
        game.keroseenShowContent = false
        XCTAssertEqual(MaskScanner.reason(for: game, rules: lenient), .media)

        // A player's view controller keeps its layer a few views down.
        let container = UIView()
        let inner = UIView()
        let player = PlayerBacked()
        container.addSubview(inner)
        inner.addSubview(player)
        XCTAssertEqual(MaskScanner.reason(for: player, rules: lenientButVideo), .media)
        container.keroseenShowContent = true
        XCTAssertNil(MaskScanner.reason(for: player, rules: lenientButVideo), "a masked video too")
        XCTAssertFalse(player.keroseenShowContent, "it's the container's setting, not the player's")
    }

    func testShowContentNeverUnmasksPrivateSecureOrSensitiveViews() {
        let secure = field { $0.isSecureTextEntry = true }
        secure.keroseenShowContent = true
        XCTAssertEqual(MaskScanner.reason(for: secure, rules: lenient), .secureEntry)
        let code = field { $0.textContentType = .oneTimeCode }
        code.keroseenShowContent = true
        XCTAssertEqual(MaskScanner.reason(for: code, rules: lenient), .sensitiveContentType)
        let marked = MetalBacked()
        marked.keroseenPrivate = true
        marked.keroseenShowContent = true
        XCTAssertEqual(MaskScanner.reason(for: marked, rules: lenient), .privateMarker)

        // Inside a view whose content is shown, they're still masked.
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let game = MetalBacked(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        game.keroseenShowContent = true
        root.addSubview(game)
        let cvc = field { $0.isSecureTextEntry = true; $0.frame = CGRect(x: 10, y: 10, width: 80, height: 30) }
        game.addSubview(cvc)
        let balance = UILabel(frame: CGRect(x: 10, y: 100, width: 120, height: 30))
        balance.keroseenPrivate = true
        game.addSubview(balance)
        XCTAssertEqual(MaskScanner.reason(for: cvc, rules: lenient), .secureEntry)
        let rects = MaskScanner.scan(root, rules: lenient).rects
        XCTAssertFalse(rects.contains(CGRect(x: -1, y: -1, width: 302, height: 402)), "the game is shown")
        XCTAssertTrue(rects.contains(CGRect(x: 9, y: 9, width: 82, height: 32)), "the secure field isn't")
        XCTAssertTrue(rects.contains(CGRect(x: 9, y: 99, width: 122, height: 32)), "nor the private label")

        // Nor web views, nor plain text inputs when the project masks them.
        let web = WKWebView(frame: CGRect(x: 10, y: 150, width: 120, height: 60))
        game.addSubview(web)
        let name = field { $0.textContentType = .name; $0.frame = CGRect(x: 10, y: 250, width: 120, height: 30) }
        game.addSubview(name)
        let notes = UITextView(frame: CGRect(x: 10, y: 300, width: 120, height: 60))
        game.addSubview(notes)
        XCTAssertEqual(MaskScanner.reason(for: web, rules: .strict), .webView)
        XCTAssertEqual(MaskScanner.reason(for: name, rules: .strict), .textInput)
        XCTAssertEqual(MaskScanner.reason(for: notes, rules: .strict), .textInput)
        let strict = MaskScanner.scan(root, rules: .strict).rects
        XCTAssertFalse(strict.contains(CGRect(x: -1, y: -1, width: 302, height: 402)), "the game is shown")
        XCTAssertTrue(strict.contains(CGRect(x: 9, y: 149, width: 122, height: 62)), "the web view isn't")
        XCTAssertTrue(strict.contains(CGRect(x: 9, y: 249, width: 122, height: 32)), "nor the text field")
        XCTAssertTrue(strict.contains(CGRect(x: 9, y: 299, width: 122, height: 62)), "nor the text view")
        XCTAssertNil(MaskScanner.reason(for: name, rules: lenient), "a plain field shows when the project allows it")
    }

    func testCameraAndVideoPixelsAreGrey() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        root.backgroundColor = .white
        let label = UILabel(frame: CGRect(x: 10, y: 10, width: 180, height: 40))
        label.backgroundColor = .blue
        root.addSubview(label)
        // A camera preview in a plain view, and a player view, each showing red.
        let camera = UIView(frame: CGRect(x: 10, y: 80, width: 180, height: 80))
        let preview = AVCaptureVideoPreviewLayer()
        preview.frame = camera.bounds
        preview.backgroundColor = UIColor.red.cgColor
        camera.layer.addSublayer(preview)
        root.addSubview(camera)
        let video = PlayerBacked(frame: CGRect(x: 10, y: 180, width: 180, height: 80))
        video.layer.backgroundColor = UIColor.red.cgColor
        root.addSubview(video)

        var off = lenient
        off.maskMedia = false
        let shown = ScreenCapture.capture(root, rules: off, scale: 1, extraRegions: [], renderer: layerRender)
        XCTAssertGreaterThan(Pixels(shown.image).count(Pixels.isSecretRed), 1000, "the red is there to be masked")

        // By default the video shows, whole, and the camera is grey.
        let byDefault = Pixels(ScreenCapture.capture(root, rules: lenient, scale: 1, extraRegions: [], renderer: layerRender).image)
        XCTAssertEqual(byDefault.count(in: video.frame) { !Pixels.isSecretRed($0, $1, $2) }, 0, "every pixel of the video")
        XCTAssertEqual(byDefault.count(in: camera.frame) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "none of the camera")

        let masked = ScreenCapture.capture(root, rules: lenientButVideo, scale: 2, extraRegions: [], renderer: layerRender)
        let pixels = Pixels(masked.image)
        XCTAssertFalse(masked.failedClosed)
        XCTAssertEqual(pixels.count(Pixels.isSecretRed), 0)
        for view in [camera, video] {
            XCTAssertEqual(pixels.count(in: view.frame) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "every pixel of it is mask grey")
        }
        XCTAssertGreaterThan(pixels.count(in: label.frame, Pixels.isMarkerBlue), pixels.total(in: label.frame) / 2, "the rest is drawn")

        video.keroseenShowContent = true
        let opted = Pixels(ScreenCapture.capture(root, rules: lenientButVideo, scale: 1, extraRegions: [], renderer: layerRender).image)
        XCTAssertGreaterThan(opted.count(in: video.frame, Pixels.isSecretRed), 1000, "the app shows its own video")
        XCTAssertEqual(opted.count(in: camera.frame, Pixels.isSecretRed), 0, "only that one")
    }

    // MARK: Pixels (layer.render)

    /// White screen, a blue label, and a red secret in a secure field.
    private func screen(secret configure: (UITextField) -> Void) -> (UIView, UITextField, UILabel) {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        root.backgroundColor = .white
        let label = UILabel(frame: CGRect(x: 10, y: 10, width: 180, height: 40))
        label.backgroundColor = .blue
        root.addSubview(label)
        let secret = UITextField(frame: CGRect(x: 10, y: 120, width: 180, height: 44))
        secret.backgroundColor = .red
        secret.textColor = .red
        secret.text = "4242 4242 4242 4242"
        configure(secret)
        root.addSubview(secret)
        root.layoutIfNeeded()
        return (root, secret, label)
    }

    private let layerRender: ScreenCapture.Renderer = { view, _ in
        guard let ctx = UIGraphicsGetCurrentContext() else { return false }
        view.layer.render(in: ctx)
        return true
    }

    func testMaskedPixelsNeverContainTheField() {
        let (root, secret, label) = screen { $0.textContentType = .creditCardNumber }
        let frame = ScreenCapture.capture(root, rules: lenient, scale: 2, extraRegions: [], renderer: layerRender)
        let pixels = Pixels(frame.image)
        XCTAssertFalse(frame.failedClosed)
        XCTAssertEqual(pixels.width, 400)
        XCTAssertEqual(pixels.count(in: secret.frame) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "every pixel of the field is mask grey")
        XCTAssertEqual(pixels.count(Pixels.isSecretRed), 0, "the field's colour appears nowhere")
        XCTAssertGreaterThan(pixels.count(in: label.frame, Pixels.isMarkerBlue), pixels.total(in: label.frame) / 2, "the rest of the screen is drawn")
    }

    func testTheJPEGIsMaskedToo() throws {
        let (root, _, _) = screen { $0.isSecureTextEntry = true }
        let frame = ScreenCapture.capture(root, rules: lenient, scale: 2, extraRegions: [], renderer: layerRender)
        let jpeg = try XCTUnwrap(ScreenCapture.jpeg(frame.image))
        let decoded = try XCTUnwrap(UIImage(data: jpeg))
        XCTAssertEqual(Pixels(decoded).count(Pixels.isSecretRed), 0)
        XCTAssertEqual(decoded.size.width, 400, "2× at most")
    }

    func testFailingToDrawFailsClosed() {
        let (root, _, label) = screen { _ in }
        let frame = ScreenCapture.capture(root, rules: lenient, scale: 1, extraRegions: [], renderer: { _, _ in false })
        XCTAssertTrue(frame.failedClosed)
        let pixels = Pixels(frame.image)
        XCTAssertEqual(pixels.count { !Pixels.isMaskGrey($0, $1, $2) }, 0)
        XCTAssertEqual(pixels.count(in: label.frame, Pixels.isMarkerBlue), 0)
    }

    func testAnUnresolvableRegionGreysTheWholeImage() {
        let (root, _, _) = screen { _ in }
        let frame = ScreenCapture.capture(root, rules: lenient, scale: 1, extraRegions: [CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1)], renderer: layerRender)
        XCTAssertTrue(frame.failedClosed)
        XCTAssertEqual(Pixels(frame.image).count { !Pixels.isMaskGrey($0, $1, $2) }, 0)
    }

    func testPlainFieldsShowWhenTheProjectAllows() {
        let (root, secret, _) = screen { $0.textContentType = .name }
        let shown = ScreenCapture.capture(root, rules: lenient, scale: 1, extraRegions: [], renderer: layerRender)
        XCTAssertGreaterThan(Pixels(shown.image).count(in: secret.frame, Pixels.isSecretRed), 0)
        let masked = ScreenCapture.capture(root, rules: .strict, scale: 1, extraRegions: [], renderer: layerRender)
        XCTAssertEqual(Pixels(masked.image).count(Pixels.isSecretRed), 0)
    }

    func testMarkupHideBlocksAreFlattenedOnTop() {
        let base = ScreenCapture.placeholder(size: CGSize(width: 100, height: 100))
        var doc = MarkupDocument()
        doc.shapes = [
            MarkupShape(kind: .hide, start: CGPoint(x: 10, y: 10), end: CGPoint(x: 60, y: 60), color: .red),
            MarkupShape(kind: .box, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 100, y: 100), color: .blue),
        ]
        let flat = doc.flatten(onto: base)
        let pixels = Pixels(flat)
        XCTAssertEqual(pixels.count(in: CGRect(x: 12, y: 12, width: 46, height: 46)) { !Pixels.isMaskGrey($0, $1, $2) }, 0)
        XCTAssertGreaterThan(pixels.count(Pixels.isMarkerBlue), 0, "the box is drawn")
    }
}

/// Views backed by a media layer, as apps write a player or camera view.
private final class PlayerBacked: UIView { override class var layerClass: AnyClass { AVPlayerLayer.self } }
private final class PreviewBacked: UIView { override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self } }
private final class SampleBufferBacked: UIView { override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self } }
private final class MetalBacked: UIView { override class var layerClass: AnyClass { CAMetalLayer.self } }
