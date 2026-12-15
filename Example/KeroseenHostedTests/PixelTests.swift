import AVFoundation
import AVKit
import MapKit
import SwiftUI
import UIKit
import XCTest
@testable import Keroseen

/// Pixel tests in a real app, through the real capture path
/// (`drawHierarchy` of a window in a `UIWindowScene`): masked pixels never
/// contain a field's content, on screenshots and on every recorded frame.
///
/// Private content is drawn in pure red, which appears nowhere else; a blue
/// block proves the rest of the screen was drawn.
@MainActor
final class PixelTests: XCTestCase {
    var window: UIWindow!

    override func setUp() async throws {
        try await super.setUp()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "the example app has a scene")
        window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = .normal + 100
        PrivateRegions.shared.removeAll()
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
        PrivateRegions.shared.removeAll()
        try await super.tearDown()
    }

    /// Shows a view controller and waits until it's on screen.
    private func show(_ controller: UIViewController) {
        window.rootViewController = controller
        window.makeKeyAndVisible()
        settle(0.6)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func capture(_ rules: MaskRules = MaskRules(maskTextInputs: true, maskWebViews: true)) -> ScreenCapture.Frame {
        ScreenCapture.capture(window, rules: rules, scale: min(window.screen.scale, 2))
    }

    /// The red on screen with nothing masked, to prove a test's secret is
    /// there to be masked. The image never leaves the test.
    private func unmaskedRed() -> Int {
        unmasked().count(Pixels.isSecretRed)
    }

    private func unmasked() -> Pixels {
        Pixels(UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        })
    }

    private func assertNoSecret(_ image: UIImage, file: StaticString = #filePath, line: UInt = #line) {
        let pixels = Pixels(image)
        XCTAssertEqual(pixels.count(Pixels.isSecretRed), 0, "private content leaked into the image", file: file, line: line)
        XCTAssertGreaterThan(pixels.count(Pixels.isMarkerBlue), 500, "the screen was drawn (drawHierarchy worked)", file: file, line: line)
        XCTAssertGreaterThan(pixels.count(Pixels.isMaskGrey), 100, "there are masks", file: file, line: line)
    }

    private func attach(_ image: UIImage, _ name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: UIKit

    private func uikitScreen(configure: @escaping (UITextField) -> Void) -> (UIViewController, [UITextField]) {
        let vc = UIViewController()
        vc.view.backgroundColor = .white
        let blue = UIView(frame: CGRect(x: 20, y: 80, width: 200, height: 60))
        blue.backgroundColor = .blue
        vc.view.addSubview(blue)
        var fields: [UITextField] = []
        let setups: [(UITextField) -> Void] = [
            { $0.isSecureTextEntry = true },
            { $0.textContentType = .oneTimeCode },
            { $0.textContentType = .creditCardNumber },
            { $0.textContentType = .password },
            configure,
        ]
        for (i, setup) in setups.enumerated() {
            let f = UITextField(frame: CGRect(x: 20, y: 170 + CGFloat(i) * 60, width: 300, height: 44))
            f.text = "4242 4242 4242 4242"
            f.textColor = .red
            f.font = .boldSystemFont(ofSize: 28)
            f.backgroundColor = .red
            setup(f)
            vc.view.addSubview(f)
            fields.append(f)
        }
        return (vc, fields)
    }

    func testUIKitSecureOneTimeCodeAndCardFieldsAreMasked() throws {
        let (vc, fields) = uikitScreen { $0.textContentType = .name }
        show(vc)
        let frame = capture(MaskRules(maskTextInputs: false, maskWebViews: true))
        attach(frame.image, "uikit-lenient")
        XCTAssertFalse(frame.failedClosed)
        let pixels = Pixels(frame.image)
        for field in fields.prefix(4) {
            XCTAssertEqual(pixels.count(in: field.frame) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "every pixel of \(field.textContentType?.rawValue ?? "secure") is grey")
        }
        // The plain field is shown when the project allows it…
        XCTAssertGreaterThan(pixels.count(in: fields[4].frame, Pixels.isSecretRed), 1000)
        // …and masked when it doesn't (the default).
        let strict = capture()
        attach(strict.image, "uikit-strict")
        assertNoSecret(strict.image)
    }

    func testAPrivateUIViewInsideAScrollViewIsMasked() throws {
        let vc = UIViewController()
        vc.view.backgroundColor = .white
        let scroll = UIScrollView(frame: vc.view.bounds)
        scroll.contentSize = CGSize(width: vc.view.bounds.width, height: 3000)
        vc.view.addSubview(scroll)
        let blue = UIView(frame: CGRect(x: 20, y: 900, width: 200, height: 80))
        blue.backgroundColor = .blue
        scroll.addSubview(blue)
        let secret = UIView(frame: CGRect(x: 20, y: 1000, width: 300, height: 120))
        secret.backgroundColor = .red
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 600, height: 40)) // overflows its private parent
        label.text = "Balance $12,480.22"
        label.textColor = .red
        secret.addSubview(label)
        secret.keroseenPrivate = true
        scroll.addSubview(secret)
        show(vc)
        scroll.setContentOffset(CGPoint(x: 0, y: 800), animated: false)
        settle(0.3)
        let frame = capture()
        attach(frame.image, "uikit-private-scrolled")
        assertNoSecret(frame.image)
    }

    func testAnAlertsSecureFieldIsMasked() throws {
        let vc = UIViewController()
        vc.view.backgroundColor = .blue
        show(vc)
        let alert = UIAlertController(title: "Sign in", message: nil, preferredStyle: .alert)
        alert.addTextField {
            $0.isSecureTextEntry = true
            $0.text = "hunter2hunter2"
            $0.textColor = .red
            $0.backgroundColor = .red
        }
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        vc.present(alert, animated: false)
        settle(0.8)
        XCTAssertGreaterThan(unmaskedRed(), 1000, "the alert's field is on screen")
        let frame = capture(MaskRules(maskTextInputs: false, maskWebViews: true))
        attach(frame.image, "alert")
        XCTAssertEqual(Pixels(frame.image).count(Pixels.isSecretRed), 0)
        alert.dismiss(animated: false)
    }

    /// A snapshot is a plain picture of a view: no field or marker to find.
    /// Transitions and "hide on resign" overlays make them of whole screens.
    func testASnapshotOfAMaskedFieldIsMasked() throws {
        let vc = UIViewController()
        vc.view.backgroundColor = .blue
        let field = UITextField(frame: CGRect(x: 20, y: 200, width: 300, height: 44))
        field.textContentType = .creditCardNumber
        field.backgroundColor = .red
        vc.view.addSubview(field)
        show(vc)
        let snapshot = try XCTUnwrap(field.snapshotView(afterScreenUpdates: true))
        snapshot.frame = field.frame.offsetBy(dx: 0, dy: 100)
        field.isHidden = true
        vc.view.addSubview(snapshot)
        settle(0.2)
        XCTAssertGreaterThan(unmaskedRed(), 1000, "the snapshot is on screen")
        let frame = capture(MaskRules(maskTextInputs: false, maskWebViews: true))
        attach(frame.image, "snapshot")
        XCTAssertEqual(Pixels(frame.image).count(Pixels.isSecretRed), 0)
        XCTAssertGreaterThan(Pixels(frame.image).count(Pixels.isMarkerBlue), 500, "the screen was drawn")
    }

    /// A layer that isn't a view's, outside the private view's bounds.
    func testALayerDrawnOutsideAPrivateViewIsMasked() throws {
        let vc = UIViewController()
        vc.view.backgroundColor = .blue
        let secret = UIView(frame: CGRect(x: 20, y: 100, width: 100, height: 40))
        secret.keroseenPrivate = true
        let layer = CALayer()
        layer.frame = CGRect(x: 0, y: 200, width: 100, height: 40)
        layer.backgroundColor = UIColor.red.cgColor
        secret.layer.addSublayer(layer)
        vc.view.addSubview(secret)
        show(vc)
        XCTAssertGreaterThan(unmaskedRed(), 1000, "the layer is on screen")
        let frame = capture()
        attach(frame.image, "layer-overflow")
        XCTAssertEqual(Pixels(frame.image).count(Pixels.isSecretRed), 0)
        XCTAssertGreaterThan(Pixels(frame.image).count(Pixels.isMarkerBlue), 500, "the screen was drawn")
    }

    /// A recording frame is the last one on screen, which can still show a
    /// field hidden a moment ago.
    func testARecordingFrameDoesNotShowAFieldJustHidden() throws {
        let (vc, fields) = uikitScreen { $0.isSecureTextEntry = true }
        show(vc)
        let rules = MaskRules(maskTextInputs: false, maskWebViews: true)
        _ = ScreenCapture.capture(window, rules: rules, scale: 2) // commits the frame with the fields in it
        fields.forEach { $0.isHidden = true }
        let frame = ScreenCapture.capture(window, rules: rules, scale: 2, renderer: ScreenCapture.drawLastFrame)
        attach(frame.image, "hidden-last-frame")
        XCTAssertEqual(Pixels(frame.image).count(Pixels.isSecretRed), 0)
    }

    /// Fields that come and go, and a scroll, during a recording.
    func testARecordingStaysMaskedWhileFieldsComeAndGo() async throws {
        let vc = UIViewController()
        vc.view.backgroundColor = .blue
        let scroll = UIScrollView(frame: vc.view.bounds)
        scroll.contentSize = CGSize(width: vc.view.bounds.width, height: 3000)
        let scrolling = UITextField(frame: CGRect(x: 20, y: 300, width: 300, height: 60))
        scrolling.isSecureTextEntry = true
        scrolling.backgroundColor = .red
        scroll.addSubview(scrolling)
        vc.view.addSubview(scroll)
        show(vc)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pixel-\(UUID().uuidString).mp4")
        let recorder = try ScreenRecorder(window: window, rules: MaskRules(maskTextInputs: false, maskWebViews: true), maxSeconds: 180, outputURL: url)
        let finished = expectation(description: "recording finished")
        var clip: MediaClip?
        recorder.onFinish = { result in
            clip = try? result.get()
            finished.fulfill()
        }
        recorder.start()
        for step in 0..<6 {
            let field = UITextField(frame: CGRect(x: 20, y: 80 + CGFloat(step) * 30, width: 300, height: 60))
            field.isSecureTextEntry = true
            field.backgroundColor = .red
            vc.view.addSubview(field)
            scroll.setContentOffset(CGPoint(x: 0, y: CGFloat(step) * 40), animated: false)
            settle(0.35)
            if step % 2 == 0 { field.removeFromSuperview() } else { field.isHidden = true }
            settle(0.1)
        }
        recorder.stop()
        await fulfillment(of: [finished], timeout: 10)
        XCTAssertNotNil(clip)
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var checked = 0
        // The file's own length: the video starts at the first frame written,
        // so on a slow simulator it's shorter than the time recorded.
        for t in stride(from: 0.0, through: max(0, asset.duration.seconds - 0.3), by: 0.1) {
            let frame = UIImage(cgImage: try generator.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil))
            XCTAssertEqual(Pixels(frame).count { r, g, b in r > 200 && g < 60 && b < 60 }, 0, "frame at \(t)s")
            checked += 1
        }
        XCTAssertGreaterThanOrEqual(checked, 10)
        try? FileManager.default.removeItem(at: url)
    }

    /// The field moves as the alert settles and the keyboard rises, so every
    /// moment of that is checked, not just the end.
    func testAnAlertsSecureFieldIsMaskedWhileTheAlertAppears() throws {
        let vc = UIViewController()
        vc.view.backgroundColor = .blue
        show(vc)
        let alert = UIAlertController(title: "Sign in", message: nil, preferredStyle: .alert)
        alert.addTextField {
            $0.isSecureTextEntry = true
            $0.text = "hunter2hunter2"
            $0.backgroundColor = .red
        }
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        vc.present(alert, animated: false)
        let rules = MaskRules(maskTextInputs: false, maskWebViews: true)
        var worst = 0
        var captures = 0
        // A slow simulator gets through only one or two in that time, so at
        // least 10, however long they take.
        let end = Date().addingTimeInterval(1.5)
        while captures < 10 || Date() < end {
            worst = max(worst, Pixels(capture(rules).image).count(Pixels.isSecretRed))
            captures += 1
            settle(0.01)
        }
        XCTAssertEqual(worst, 0, "the most red pixels in any of \(captures) captures")
        XCTAssertGreaterThan(unmaskedRed(), 1000, "the alert's field is on screen")
        alert.dismiss(animated: false)
    }

    /// Drawing runs any layout still pending, so a field can move after the
    /// scan (an alert's field rising for the keyboard, say).
    func testAFieldMovedByPendingLayoutIsMasked() throws {
        let vc = UIViewController()
        vc.view.backgroundColor = .blue
        let container = MovesOnLayout(frame: vc.view.bounds)
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let field = UITextField(frame: CGRect(x: 20, y: 100, width: 300, height: 60))
        field.isSecureTextEntry = true
        field.backgroundColor = .red
        container.addSubview(field)
        container.field = field
        container.target = field.frame
        vc.view.addSubview(container)
        show(vc)
        container.target = CGRect(x: 20, y: 400, width: 300, height: 60)
        container.setNeedsLayout()
        let frame = capture(MaskRules(maskTextInputs: false, maskWebViews: true))
        attach(frame.image, "moved-by-layout")
        XCTAssertEqual(field.frame.minY, 400, "the capture ran the pending layout")
        XCTAssertEqual(Pixels(frame.image).count(Pixels.isSecretRed), 0)
        XCTAssertGreaterThan(Pixels(frame.image).count(Pixels.isMarkerBlue), 500, "the screen was drawn")
        XCTAssertGreaterThan(unmaskedRed(), 1000, "the field is on screen")
    }

    func testAFieldFadingOutStaysMaskedUntilItsGone() throws {
        let (vc, fields) = uikitScreen { $0.isSecureTextEntry = true }
        show(vc)
        let field = fields[0]
        UIView.animate(withDuration: 3) { field.alpha = 0 } // the model says 0 at once; the screen fades
        settle(0.5)
        let frame = capture(MaskRules(maskTextInputs: false, maskWebViews: true))
        attach(frame.image, "fading")
        XCTAssertEqual(Pixels(frame.image).count(in: field.frame, Pixels.isSecretRed), 0)
        field.layer.removeAllAnimations()
    }

    // MARK: SwiftUI

    private struct SwiftUIScreen: View {
        @State var card = "4242 4242 4242 4242"
        @State var cvc = "123456789"
        @State var email = "ana@example.com"

        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                Rectangle().fill(Color(red: 0, green: 0, blue: 1)).frame(height: 60)
                TextField("Card", text: $card)
                    .textContentType(.creditCardNumber)
                    .font(.system(size: 30, weight: .black))
                    .foregroundColor(Color(red: 1, green: 0, blue: 0))
                SecureField("CVC", text: $cvc)
                    .font(.system(size: 30, weight: .black))
                    .foregroundColor(Color(red: 1, green: 0, blue: 0))
                TextField("Email", text: $email)
                    .font(.system(size: 30, weight: .black))
                    .foregroundColor(Color(red: 1, green: 0, blue: 0))
                Text("$12,480.22")
                    .font(.system(size: 40, weight: .black))
                    .foregroundColor(Color(red: 1, green: 0, blue: 0))
                    .keroseenPrivate()
                KeroseenPrivate {
                    Rectangle().fill(Color(red: 1, green: 0, blue: 0)).frame(width: 200, height: 50)
                }
                Spacer()
            }
            .padding(.top, 80)
            .padding(.horizontal, 20)
            .background(Color.white)
        }
    }

    func testSwiftUIFieldsAndPrivateViewsAreMasked() throws {
        show(UIHostingController(rootView: SwiftUIScreen()))
        let frame = capture()
        attach(frame.image, "swiftui-strict")
        XCTAssertFalse(frame.failedClosed)
        assertNoSecret(frame.image)
        XCTAssertGreaterThanOrEqual(PrivateRegions.shared.frames.count, 2, "both private regions report their frames")
    }

    func testSwiftUICardAndSecureFieldsAreMaskedEvenWhenInputsAreAllowed() throws {
        show(UIHostingController(rootView: SwiftUIScreen()))
        let frame = capture(MaskRules(maskTextInputs: false, maskWebViews: true))
        attach(frame.image, "swiftui-lenient")
        let pixels = Pixels(frame.image)
        let regions = MaskScanner.scan(window, rules: MaskRules(maskTextInputs: false, maskWebViews: true), extraRegions: PrivateRegions.shared.all)
        XCTAssertGreaterThanOrEqual(regions.rects.count, 4, "card, CVC and two private regions")
        // Only the email field (allowed here) shows red.
        let email = try XCTUnwrap(textFields(in: window).first { $0.text == "ana@example.com" })
        let emailRect = email.convert(email.bounds, to: window).insetBy(dx: -4, dy: -4)
        let redOutsideEmail = pixels.count(Pixels.isSecretRed) - pixels.count(in: emailRect, Pixels.isSecretRed)
        XCTAssertEqual(redOutsideEmail, 0)
        XCTAssertGreaterThan(pixels.count(in: emailRect, Pixels.isSecretRed), 50, "the allowed field is visible")
    }

    func testAPrivateRegionThatCantBeResolvedGreysEverything() throws {
        show(UIHostingController(rootView: SwiftUIScreen()))
        PrivateRegions.shared.set(UUID(), CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10))
        let frame = capture()
        XCTAssertTrue(frame.failedClosed)
        XCTAssertEqual(Pixels(frame.image).count { !Pixels.isMaskGrey($0, $1, $2) }, 0)
    }

    func testTheUploadedJPEGIsMasked() throws {
        let (vc, _) = uikitScreen { _ in }
        show(vc)
        let jpeg = try XCTUnwrap(ScreenCapture.jpeg(capture().image))
        XCTAssertLessThan(jpeg.count, 5 * 1024 * 1024)
        let decoded = try XCTUnwrap(UIImage(data: jpeg))
        XCTAssertEqual(Pixels(decoded).count(Pixels.isSecretRed), 0)
        XCTAssertLessThanOrEqual(decoded.size.width, window.bounds.width * 2 + 1, "no more than 2×")
    }

    // MARK: Recording

    func testEveryRecordedFrameIsMasked() async throws {
        show(UIHostingController(rootView: SwiftUIScreen()))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pixel-\(UUID().uuidString).mp4")
        let recorder = try ScreenRecorder(window: window, rules: .strict, maxSeconds: 180, outputURL: url)
        let finished = expectation(description: "recording finished")
        var clip: MediaClip?
        recorder.onFinish = { result in
            clip = try? result.get()
            finished.fulfill()
        }
        recorder.start()
        settle(1.6)
        recorder.stop()
        await fulfillment(of: [finished], timeout: 10)
        let result = try XCTUnwrap(clip)
        // About 4 frames a second on a device or a fast Mac (6 or 7 here);
        // a CI simulator renders as few as 2 in this time. What this test
        // proves is that every frame recorded is masked, so 2 is enough.
        XCTAssertGreaterThanOrEqual(recorder.framesCaptured, 2, "at least two frames to check")
        XCTAssertGreaterThan(result.seconds, 1.4)

        let asset = AVURLAsset(url: url)
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        let codec = (track.formatDescriptions.first).map { CMFormatDescriptionGetMediaSubType($0 as! CMFormatDescription) }
        XCTAssertEqual(codec, kCMVideoCodecType_H264)
        XCTAssertEqual(asset.tracks(withMediaType: .audio).count, 0, "no sound")

        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var checked = 0
        // The file's own length, as in testARecordingStaysMaskedWhileFieldsComeAndGo.
        for t in stride(from: 0.0, through: max(0, asset.duration.seconds - 0.3), by: 0.25) {
            let cg = try generator.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil)
            let frame = UIImage(cgImage: cg)
            if checked == 0 { attach(frame, "recording-frame") }
            let pixels = Pixels(frame)
            // H.264 smears colours at edges, so "red" is checked a little loosely.
            XCTAssertEqual(pixels.count { r, g, b in r > 200 && g < 60 && b < 60 }, 0, "frame at \(t)s")
            XCTAssertGreaterThan(pixels.count { r, g, b in b > 170 && r < 80 && g < 80 }, 200, "frame at \(t)s was drawn")
            checked += 1
        }
        XCTAssertGreaterThanOrEqual(checked, 5)
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Camera and video

    /// Pure green, the colour of the test clip's frames.
    private static func isVideoGreen(_ r: Int, _ g: Int, _ b: Int) -> Bool { g > 180 && r < 90 && b < 90 }

    /// A three-second clip of solid green, made with the SDK's own encoder.
    private func greenClip() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mp4")
        let size = CGSize(width: 160, height: 96)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let green = try XCTUnwrap(UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0, green: 1, blue: 0, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.cgImage)
        let encoder = try FrameEncoder(url: url, width: Int(size.width), height: Int(size.height))
        for i in 0...12 {
            while !encoder.isReady { try await Task.sleep(nanoseconds: 5_000_000) }
            encoder.append(green, at: Double(i) * 0.25)
        }
        while !encoder.isReady { try await Task.sleep(nanoseconds: 5_000_000) }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            encoder.finish(at: 3) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
        return url
    }

    /// A screen with a video playing and a camera preview, each in a plain
    /// view, as a player view controller or a camera screen hosts them. Both
    /// layers have a red background (the video's can be another): the preview
    /// has no session, so it shows only that, and the clip is letterboxed, so
    /// the bars show it.
    private func mediaScreen(clip: URL, bars: UIColor = .red) async throws -> (video: UIView, camera: UIView, player: AVPlayer) {
        let vc = UIViewController()
        vc.view.backgroundColor = .blue
        let video = UIView(frame: CGRect(x: 20, y: 100, width: 300, height: 260))
        let player = AVPlayer(url: clip)
        player.isMuted = true
        player.actionAtItemEnd = .none
        let playerLayer = AVPlayerLayer(player: player)
        playerLayer.frame = video.bounds
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = bars.cgColor
        video.layer.addSublayer(playerLayer)
        let camera = UIView(frame: CGRect(x: 20, y: 400, width: 300, height: 180))
        let preview = AVCaptureVideoPreviewLayer()
        preview.frame = camera.bounds
        preview.backgroundColor = UIColor.red.cgColor
        camera.layer.addSublayer(preview)
        vc.view.addSubview(video)
        vc.view.addSubview(camera)
        show(vc)
        player.play()
        // Sleeping, not spinning the run loop: the player reports on the main
        // queue, which a nested run loop in an async test doesn't drain.
        for _ in 0..<100 where !playerLayer.isReadyForDisplay { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(playerLayer.isReadyForDisplay, "the clip is playing")
        try await Task.sleep(nanoseconds: 300_000_000)
        return (video, camera, player)
    }

    private let maskVideo = MaskRules(maskTextInputs: true, maskWebViews: true, maskVideo: true)

    /// The default: a playing video shows, frames and bars, and a camera
    /// preview on the same screen is grey.
    func testAPlayingVideoShowsAndACameraPreviewBesideItIsGrey() async throws {
        let clip = try await greenClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let (video, camera, player) = try await mediaScreen(clip: clip, bars: .magenta)
        defer { player.pause() }
        let before = unmasked()
        XCTAssertGreaterThan(before.count(in: camera.frame, Pixels.isSecretRed), 1000, "the preview is on screen")

        let frame = capture()
        attach(frame.image, "video-shown")
        XCTAssertFalse(frame.failedClosed)
        let pixels = Pixels(frame.image)
        func isBar(_ r: Int, _ g: Int, _ b: Int) -> Bool { r > 180 && g < 90 && b > 180 }
        // The bars hold on any simulator; the frames where its
        // `drawHierarchy` draws them at all (a device's is in RELEASING.md).
        XCTAssertGreaterThan(pixels.count(in: video.frame, isBar), 1000, "the video's bars")
        let drawn = before.count(in: video.frame, Self.isVideoGreen)
        print("drawHierarchy drew \(drawn) pixels of the video's frames")
        if drawn > 1000 {
            XCTAssertGreaterThan(pixels.count(in: video.frame, Self.isVideoGreen), drawn / 4, "and its frames")
        }
        XCTAssertEqual(pixels.count(in: video.frame, Pixels.isMaskGrey), 0, "nothing of it is grey")
        XCTAssertEqual(pixels.count(in: camera.frame) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "every pixel of the preview is")
        XCTAssertEqual(pixels.count(Pixels.isSecretRed), 0)

        // Marked private, the video is grey again, whatever the rules.
        video.keroseenPrivate = true
        defer { video.keroseenPrivate = false }
        let marked = Pixels(capture(MaskRules(maskTextInputs: false, maskWebViews: false, maskMedia: false)).image)
        XCTAssertEqual(marked.count(in: video.frame) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "every pixel of it is grey")
    }

    /// `AVPlayerViewController` and SwiftUI's `VideoPlayer` keep their video
    /// in an `AVPlayerLayer` too, with nothing else that's masked, so they
    /// show, and are masked, as a player's own layer is.
    func testAVKitsPlayersShowOrAreMaskedAsAPlayersLayerIs() async throws {
        let clip = try await greenClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        for name in ["AVPlayerViewController", "VideoPlayer", "a private VideoPlayer"] {
            let player = AVPlayer(url: clip)
            player.isMuted = true
            player.actionAtItemEnd = .none
            let controller: UIViewController
            switch name {
            case "AVPlayerViewController":
                let avkit = AVPlayerViewController()
                avkit.player = player
                controller = avkit
            case "VideoPlayer":
                controller = UIHostingController(rootView: VideoPlayer(player: player).frame(height: 240))
            default:
                controller = UIHostingController(rootView: VideoPlayer(player: player).frame(height: 240).keroseenPrivate())
            }
            show(controller)
            player.play()
            // Until its layer is there and playing.
            for _ in 0..<100 where first(in: window, where: { ($0.layer as? AVPlayerLayer)?.isReadyForDisplay == true }) == nil {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            let video = try XCTUnwrap(first(in: window) { $0.layer is AVPlayerLayer }, "\(name)'s player view")
            let frame = video.convert(video.bounds, to: window).insetBy(dx: 4, dy: 4)
            func masked(_ rules: MaskRules) -> Bool { MaskScanner.scan(window, rules: rules).rects.contains { $0.intersects(frame) } }
            let isPrivate = name == "a private VideoPlayer"
            XCTAssertEqual(masked(MaskRules(maskTextInputs: true, maskWebViews: true)), isPrivate, name)
            XCTAssertTrue(masked(maskVideo), "\(name), with video masked")
            let shown = Pixels(capture().image)
            if isPrivate {
                XCTAssertEqual(shown.count(in: frame) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "\(name): every pixel is grey")
            } else {
                XCTAssertLessThan(shown.count(in: frame, Pixels.isMaskGrey), shown.total(in: frame) / 100, "\(name): not a grey block")
            }
            let grey = capture(maskVideo)
            attach(grey.image, "masked-\(name)")
            XCTAssertEqual(Pixels(grey.image).count(in: frame) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "\(name), with video masked: every pixel is grey")
            player.pause()
        }
    }

    func testAVideoAndACameraPreviewAreGreyInAScreenshot() async throws {
        let clip = try await greenClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let (video, camera, player) = try await mediaScreen(clip: clip)
        defer { player.pause() }
        let before = unmasked()
        XCTAssertGreaterThan(before.count(Pixels.isSecretRed), 1000, "the video and the preview are on screen")
        // Whether this simulator draws the video's own frames in a window's
        // drawing; the test holds either way.
        print("Unmasked, drawHierarchy drew \(before.count(Self.isVideoGreen)) pixels of the video's frames")

        let frame = capture(maskVideo)
        attach(frame.image, "camera-and-video")
        XCTAssertFalse(frame.failedClosed)
        let pixels = Pixels(frame.image)
        for view in [video, camera] {
            XCTAssertEqual(pixels.count(in: view.frame) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "every pixel of it is grey")
        }
        XCTAssertEqual(pixels.count(Pixels.isSecretRed), 0)
        XCTAssertEqual(pixels.count(Self.isVideoGreen), 0, "none of the video's frames")
        XCTAssertGreaterThan(pixels.count(Pixels.isMarkerBlue), 500, "the screen was drawn")
    }

    /// A camera preview added straight to the window's own layer, not to a
    /// view's: the window is never masked whole, so its layers are looked at
    /// on their own.
    func testACameraPreviewOnTheWindowsOwnLayerIsGrey() {
        let vc = UIViewController()
        vc.view.backgroundColor = .blue
        show(vc)
        let preview = AVCaptureVideoPreviewLayer()
        preview.frame = CGRect(x: 20, y: 300, width: 300, height: 200)
        preview.backgroundColor = UIColor.red.cgColor
        window.layer.addSublayer(preview)
        defer { preview.removeFromSuperlayer() }
        settle(0.3)
        XCTAssertGreaterThan(unmaskedRed(), 1000, "the preview is on screen")

        let frame = capture()
        attach(frame.image, "camera-on-the-window")
        XCTAssertFalse(frame.failedClosed)
        let pixels = Pixels(frame.image)
        XCTAssertEqual(pixels.count(Pixels.isSecretRed), 0)
        XCTAssertGreaterThan(pixels.count(Pixels.isMarkerBlue), 500, "the rest of the screen was drawn")
    }

    /// Views placed by their layer alone (`addSublayer(view.layer)` under a
    /// layer that isn't a view's, with no `addSubview`) are in no `subviews`
    /// list, but they're on screen: a secure field and a camera preview
    /// placed that way are grey, where they are on the window.
    func testASecureFieldAndACameraPreviewPlacedByTheirLayerAreGrey() {
        let vc = UIViewController()
        vc.view.backgroundColor = .blue
        show(vc)
        let wrapper = CALayer()
        wrapper.frame = CGRect(x: 20, y: 150, width: 320, height: 400)
        let secure = UITextField(frame: CGRect(x: 0, y: 0, width: 300, height: 44))
        secure.isSecureTextEntry = true
        secure.text = "hunter2hunter2"
        secure.textColor = .red
        secure.backgroundColor = .red
        let camera = UIView(frame: CGRect(x: 0, y: 100, width: 300, height: 200))
        let preview = AVCaptureVideoPreviewLayer()
        preview.frame = camera.bounds
        preview.backgroundColor = UIColor.red.cgColor
        camera.layer.addSublayer(preview)
        wrapper.addSublayer(secure.layer)
        wrapper.addSublayer(camera.layer)
        vc.view.layer.addSublayer(wrapper)
        defer { wrapper.removeFromSuperlayer() }
        settle(0.3)
        let fieldOnWindow = CGRect(x: 20, y: 150, width: 300, height: 44)
        let cameraOnWindow = CGRect(x: 20, y: 250, width: 300, height: 200)
        let before = unmasked()
        XCTAssertGreaterThan(before.count(in: fieldOnWindow, Pixels.isSecretRed), 1000, "the field is on screen")
        XCTAssertGreaterThan(before.count(in: cameraOnWindow, Pixels.isSecretRed), 1000, "the preview is on screen")

        let frame = capture(MaskRules(maskTextInputs: false, maskWebViews: true))
        attach(frame.image, "placed-by-layer")
        XCTAssertFalse(frame.failedClosed)
        let pixels = Pixels(frame.image)
        XCTAssertEqual(pixels.count(in: fieldOnWindow) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "every pixel of the secure field is grey")
        XCTAssertEqual(pixels.count(in: cameraOnWindow) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "every pixel of the camera preview is grey")
        XCTAssertEqual(pixels.count(Pixels.isSecretRed), 0)
        XCTAssertGreaterThan(pixels.count(Pixels.isMarkerBlue), 500, "the rest of the screen was drawn")
    }

    /// The same views placed straight on a view's own layer. UIKit's
    /// `subviews` is a cache that `addSublayer` doesn't update, so once a
    /// capture has read the list of a view with a subview, views placed on its
    /// layer aren't in it: they're grey all the same.
    func testASecureFieldAndACameraPreviewPlacedStraightOnAViewsLayerAreGrey() {
        let vc = UIViewController()
        vc.view.backgroundColor = .blue
        let label = UILabel(frame: CGRect(x: 20, y: 80, width: 300, height: 40))
        label.text = "Placed straight on the view's layer"
        vc.view.addSubview(label)
        show(vc)
        _ = capture() // an earlier capture
        let secure = UITextField(frame: CGRect(x: 20, y: 150, width: 300, height: 44))
        secure.isSecureTextEntry = true
        secure.text = "hunter2hunter2"
        secure.textColor = .red
        secure.backgroundColor = .red
        let camera = UIView(frame: CGRect(x: 20, y: 250, width: 300, height: 200))
        let preview = AVCaptureVideoPreviewLayer()
        preview.frame = camera.bounds
        preview.backgroundColor = UIColor.red.cgColor
        camera.layer.addSublayer(preview)
        vc.view.layer.addSublayer(secure.layer)
        vc.view.layer.addSublayer(camera.layer)
        defer {
            secure.layer.removeFromSuperlayer()
            camera.layer.removeFromSuperlayer()
        }
        settle(0.3)
        XCTAssertFalse(vc.view.subviews.contains(secure), "UIKit doesn't list them")
        XCTAssertFalse(vc.view.subviews.contains(camera))
        let before = unmasked()
        XCTAssertGreaterThan(before.count(in: secure.frame, Pixels.isSecretRed), 1000, "the field is on screen")
        XCTAssertGreaterThan(before.count(in: camera.frame, Pixels.isSecretRed), 1000, "the preview is on screen")

        let frame = capture(MaskRules(maskTextInputs: false, maskWebViews: true))
        attach(frame.image, "placed-on-a-views-layer")
        XCTAssertFalse(frame.failedClosed)
        let pixels = Pixels(frame.image)
        XCTAssertEqual(pixels.count(in: secure.frame) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "every pixel of the secure field is grey")
        XCTAssertEqual(pixels.count(in: camera.frame) { !Pixels.isMaskGrey($0, $1, $2) }, 0, "every pixel of the camera preview is grey")
        XCTAssertEqual(pixels.count(Pixels.isSecretRed), 0)
        XCTAssertGreaterThan(pixels.count(Pixels.isMarkerBlue), 500, "the rest of the screen was drawn")
    }

    /// The README's way to show a map in SwiftUI, whose `Map` gives the app no
    /// view: an `MKMapView` in a representable, with `keroseenShowContent` set
    /// there. And where video is masked, an `AVPlayerViewController`'s view.
    func testSwiftUIShowsAMapOrAVideoThroughARepresentable() async throws {
        let clip = try await greenClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        for shown in [false, true] {
            let player = AVPlayer(url: clip)
            player.isMuted = true
            show(UIHostingController(rootView: VStack(spacing: 20) {
                ShownMap(shown: shown).frame(height: 240)
                ShownPlayer(player: player, shown: shown).frame(height: 240)
            }))
            player.play()
            try await Task.sleep(nanoseconds: 500_000_000)
            let map = try XCTUnwrap(first(in: window) { $0 is MKMapView })
            let video = try XCTUnwrap(first(in: window) { $0.layer is AVPlayerLayer }, "AVKit's player view")
            let masks = MaskScanner.scan(window, rules: maskVideo).rects
            for (name, view) in [("map", map), ("video", video)] {
                let frame = view.convert(view.bounds, to: window).insetBy(dx: 4, dy: 4)
                XCTAssertEqual(masks.contains { $0.intersects(frame) }, !shown, "the \(name) is \(shown ? "shown" : "masked")")
            }
            player.pause()
        }
    }

    /// The recorder masks with the engine's rules (the app's options and the
    /// project's settings, resolved), through the same capture.
    func testARecordingMasksAVideoAndACameraPreview() async throws {
        try await record(video: false)
    }

    /// And shows a video by default, with the camera preview still masked.
    func testARecordingShowsAVideoAndMasksACameraPreview() async throws {
        try await record(video: true)
    }

    private func record(video shown: Bool) async throws {
        let clip = try await greenClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let (_, _, player) = try await mediaScreen(clip: clip, bars: shown ? .magenta : .red)
        defer { player.pause() }
        let drawn = unmasked().count(Self.isVideoGreen)
        var options = Keroseen.Options()
        options.privacy.maskVideo = !shown
        let rules = EffectiveSettings.resolve(state: .active(.fallback), options: options, channel: .debug, microphoneDeclared: false).maskRules
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pixel-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = try ScreenRecorder(window: window, rules: rules, maxSeconds: 180, outputURL: url)
        let finished = expectation(description: "recording finished")
        recorder.onFinish = { _ in finished.fulfill() }
        recorder.start()
        settle(1.6)
        recorder.stop()
        await fulfillment(of: [finished], timeout: 10)

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var checked = 0
        for t in stride(from: 0.0, through: max(0, asset.duration.seconds - 0.3), by: 0.25) {
            let frame = UIImage(cgImage: try generator.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil))
            if checked == 0 { attach(frame, shown ? "recording-video-shown" : "recording-camera-and-video") }
            let pixels = Pixels(frame)
            // H.264 smears colours at edges, so they're checked a little loosely.
            XCTAssertEqual(pixels.count { r, g, b in r > 200 && g < 60 && b < 60 }, 0, "no red at \(t)s")
            if shown {
                XCTAssertGreaterThan(pixels.count { r, g, b in r > 170 && g < 100 && b > 170 }, 200, "the video's bars at \(t)s")
                // Its frames, where drawing a window draws them at all.
                if drawn > 1000 { XCTAssertGreaterThan(pixels.count { r, g, b in g > 170 && r < 110 && b < 110 }, 200, "its frames at \(t)s") }
            } else {
                XCTAssertEqual(pixels.count { r, g, b in g > 200 && r < 60 && b < 60 }, 0, "no video at \(t)s")
            }
            XCTAssertGreaterThan(pixels.count { r, g, b in b > 170 && r < 80 && g < 80 }, 200, "frame at \(t)s was drawn")
            checked += 1
        }
        XCTAssertGreaterThanOrEqual(checked, 3)
    }

    // MARK: Helpers

    private func textFields(in view: UIView) -> [UITextField] {
        var out: [UITextField] = []
        var stack = [view]
        while let v = stack.popLast() {
            if let f = v as? UITextField { out.append(f) }
            stack.append(contentsOf: v.subviews)
        }
        return out
    }

    private func first(in view: UIView, where match: (UIView) -> Bool) -> UIView? {
        var stack = [view]
        while let v = stack.popLast() {
            if match(v) { return v }
            stack.append(contentsOf: v.subviews)
        }
        return nil
    }
}

/// The README's SwiftUI map: an `MKMapView` whose content the app shows.
private struct ShownMap: UIViewRepresentable {
    let shown: Bool

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.keroseenShowContent = shown
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {}
}

/// And its video: an `AVPlayerViewController`, its view shown the same way.
private struct ShownPlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    let shown: Bool

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.view.keroseenShowContent = shown
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}

/// The SDK in the host app: device fields, the microphone check and the
/// strings bundle.
@MainActor
final class HostAppTests: XCTestCase {
    func testDeviceFieldsAreFilledIn() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let context = DeviceSnapshot.context(app: AppInfo.current(), channel: .debug, scene: scene, networkType: .wifi, diskFreeMb: nil)
        XCTAssertEqual(context.bundleId, "io.keroseen.example")
        XCTAssertEqual(context.appName, "keroseen Example")
        XCTAssertEqual(context.appVersion, "1.0")
        XCTAssertEqual(context.appBuild, "1")
        XCTAssertTrue(["iOS", "iPadOS"].contains(context.osName))
        XCTAssertGreaterThan(context.screenWidth, 300)
        XCTAssertGreaterThan(context.screenScale, 1)
        XCTAssertTrue(context.deviceModel.contains("Simulator"))
        #if targetEnvironment(simulator)
        XCTAssertNil(context.memoryFreeMb, "os_proc_available_memory() is 0 in the Simulator, so it's sent as null")
        #else
        XCTAssertNotNil(context.memoryFreeMb)
        #endif
        XCTAssertNil(context.diskFreeMb)
        XCTAssertNotNil(DeviceSnapshot.diskFreeMb())
    }

    func testVoiceNotesAreOfferedBecauseTheAppDeclaresTheMicrophone() {
        XCTAssertTrue(VoiceNoteRecorder.isDeclared())
        XCTAssertFalse(VoiceNoteRecorder.isDeclared(in: Bundle(for: HostAppTests.self)), "a bundle without the key")
    }

    func testStringsComeFromTheTable() {
        XCTAssertEqual(L10n.string("sheet.title"), "Report a problem")
        XCTAssertEqual(L10n.string("review.title"), "Check and send")
        XCTAssertEqual(L10n.count("count.screens", 1), "1 screen")
        XCTAssertEqual(L10n.count("count.taps", 6), "6 taps")
        XCTAssertEqual(L10n.span(seconds: 180), "3 minutes")
    }

    func testTheReportFlowRendersWithoutAWindowLeak() throws {
        // The sheet's SwiftUI views build and lay out with a real draft.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let capture = ScreenCapture.Frame(image: ScreenCapture.placeholder(size: CGSize(width: 390, height: 844)), masks: [], failedClosed: false)
        let context = ContextSnapshot(appContext: DeviceSnapshot.context(app: AppInfo.current(), channel: .debug, scene: scene, networkType: .wifi, diskFreeMb: 38000),
                                      trail: [], network: [], logs: [], diskFreeMb: 38000, reporter: .init(), networkBodies: false)
        let settings = EffectiveSettings.resolve(state: .active(.fallback), options: .init(), channel: .debug, microphoneDeclared: true)
        let draft = ReportDraft(trigger: .showReporter, capture: capture, screen: .init(name: "Home", title: nil, at: Date()), settings: settings, accent: Theme.keroseenBlue, context: context)
        draft.note = "The Pay button stays grey"
        let voice = VoiceNoteRecorder(directory: FileManager.default.temporaryDirectory)
        let actions = ReportActions(cancel: {}, markUp: {}, record: {}, removeRecording: {}, removeVoice: {}, review: {}, send: {})
        let host = UIHostingController(rootView: ReportFlowView(draft: draft, voice: voice, actions: actions))
        window.rootViewController = host
        window.makeKeyAndVisible()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image)
        attachment.name = "report-sheet"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(draft.canReview)
        window.isHidden = true
    }
}

/// `Keroseen.start()` must cost next to nothing on the main thread: no
/// disk, no network, a few observers. (Runs last: it starts the SDK for the
/// rest of the process.)
@MainActor
final class StartCostTests: XCTestCase {
    func testStartReturnsAtOnceAndDoesItsWorkOffTheMainThread() async throws {
        XCTAssertFalse(Keroseen.isEnabled)
        // Branded, the style that takes Settings › Branding (checked below).
        let options = Keroseen.Options(apiBase: URL(string: "http://127.0.0.1:9")!, triggers: .init(floatingButton: .branded, firstRunTip: false))
        let started = CFAbsoluteTimeGetCurrent()
        Keroseen.start(projectKey: "kp_start_cost", options: options)
        let elapsed = (CFAbsoluteTimeGetCurrent() - started) * 1000
        print("Keroseen.start() took \(String(format: "%.3f", elapsed)) ms on the main thread")
        // About 1 ms on a device or a fast Mac; a CI simulator's first call
        // has taken 20 ms. The bound catches main-thread disk or network work,
        // which costs far more.
        XCTAssertLessThan(elapsed, 50, "start() returned in \(elapsed) ms")
        XCTAssertFalse(Engine.shared?.ready ?? true, "nothing is ready yet: the setup runs on a utility queue")

        // The setup finishes on its own; the API can't be reached, so the
        // defaults apply.
        for _ in 0..<500 where !(Engine.shared?.ready ?? false) { // up to 10 s on a slow simulator
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(Engine.shared?.ready ?? false)
        XCTAssertTrue(Keroseen.isEnabled)
        Keroseen.start(projectKey: "again") // ignored
        XCTAssertEqual(Engine.shared?.projectKey, "kp_start_cost")

        // The project's settings reach the scene's branded floating button:
        // when the overlay is made, and when they change afterwards.
        let engine = try XCTUnwrap(Engine.shared)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var remote = AppRemoteConfig.fallback
        remote.config.floatingButton = true
        remote.button = AppButtonStyle(color: "#FFCF33", small: true, icon: .star, iconPNG: nil)
        engine.apply(.active(remote))
        let overlay = try XCTUnwrap(engine.overlay(for: scene))
        XCTAssertEqual(overlay.buttonStyle, remote.button)
        let button = { overlay.window.rootViewController?.view.subviews.compactMap { $0 as? FloatingButtonView }.first }
        XCTAssertEqual(button()?.appliedStyle, remote.button)
        remote.button.icon = .chat
        engine.apply(.active(remote))
        XCTAssertEqual(button()?.appliedStyle?.icon, .chat)
        engine.apply(.active(.fallback))
        XCTAssertNil(button(), "the button goes when the project turns it off")
    }

    /// The device profile runs only while the project is on, the app allows it
    /// and the API takes it (`accepts`), and only then goes with a report.
    func testTheDeviceProfileFollowsTheProjectTheOptionAndTheAPI() async throws {
        let engine = try await startedEngine()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let profile = DeviceProfile.shared
        func sent(_ engine: Engine) throws -> Any? {
            let parts = ReportBuilder.Parts(note: "Slow", severity: nil, screenName: "Home", screenTitle: nil,
                                            context: engine.snapshot(scene: scene, diskFreeMb: nil), guestToken: nil, voice: nil, recording: nil)
            let json = try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(ReportBuilder.input(parts, include: Inclusions())))
            return ((json as? [String: Any])?["app_context"] as? [String: Any])?["device_profile"]
        }

        // The API can't be reached in this test, so it runs with the defaults,
        // which take none of the newer fields. (Its failed fetch has landed by now.)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(engine.settings.deviceProfile)
        XCTAssertFalse(profile.isRunning, "an API that hasn't said it takes the profile gets none, so none is read")

        var accepting = AppRemoteConfig.fallback
        accepting.acceptsDeviceProfile = true
        engine.apply(.active(accepting))
        XCTAssertTrue(profile.isRunning, "on, allowed, and the API takes it")
        // Blocking the main thread, so nothing else can apply settings meanwhile;
        // the readings come on a utility queue.
        for _ in 0..<250 where profile.samples().isEmpty { usleep(20_000) }
        let samples = try XCTUnwrap(try sent(engine) as? [[String: Int]], "the report carries it")
        XCTAssertNotNil(samples.last?["thermal_level"])

        engine.apply(.quiet)
        XCTAssertFalse(profile.isRunning, "it stops when the project goes quiet")
        engine.apply(.active(accepting))
        XCTAssertTrue(profile.isRunning, "and starts again when it's back")

        // The API changes to one that doesn't list it: the readings already
        // kept stay out of the report.
        engine.apply(.active(.fallback))
        XCTAssertFalse(profile.isRunning)
        XCTAssertFalse(profile.samples().isEmpty, "readings from before are still in memory")
        XCTAssertNil(try sent(engine), "but no device_profile goes to an API that doesn't take it")

        // features.deviceProfile: false, with an API that takes it.
        let off = Engine(projectKey: "kp_off", options: .init(apiBase: URL(string: "http://127.0.0.1:9")!,
                                                             triggers: .init(shake: false, floatingButton: .off, firstRunTip: false),
                                                             features: .init(deviceProfile: false)))
        off.apply(.active(accepting))
        XCTAssertFalse(off.settings.deviceProfile)
        XCTAssertFalse(profile.isRunning, "the app switched it off")
        XCTAssertNil(try sent(off), "so no report carries it")
        engine.apply(.active(.fallback))
    }

    /// The engine `start()` made, once its setup has finished.
    private func startedEngine() async throws -> Engine {
        if Engine.shared == nil {
            Keroseen.start(projectKey: "kp_start_cost", options: Keroseen.Options(apiBase: URL(string: "http://127.0.0.1:9")!, triggers: .init(firstRunTip: false)))
        }
        for _ in 0..<500 where !(Engine.shared?.ready ?? false) { try await Task.sleep(nanoseconds: 20_000_000) }
        return try XCTUnwrap(Engine.shared)
    }
}

/// Moves its field when laid out, as a keyboard or a rotation does.
private final class MovesOnLayout: UIView {
    var field: UIView?
    var target: CGRect = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        field?.frame = target
    }
}
