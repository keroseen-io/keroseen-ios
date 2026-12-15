import AVFoundation
import UIKit

/// The in-app, masked screen recorder. About four times a second it draws
/// the host's key window through `ScreenCapture.capture`, the same function
/// (and the same masks) as the screenshot, then hands the masked frame to a
/// background queue that encodes it as H.264 into an MP4 with
/// `AVAssetWriter`. No ReplayKit, no audio, no Info.plist key.
///
/// On the main thread each frame costs one `drawHierarchy` at 1.5× (the
/// mask fill is a few rectangles); copying into a pixel buffer and encoding
/// happen off it. A frame is skipped if the encoder is still busy.
@MainActor
final class ScreenRecorder {
    static let framesPerSecond: Double = 4
    static let renderScale: CGFloat = 1.5

    var onTick: ((TimeInterval) -> Void)?
    var onFinish: ((Result<MediaClip, Error>) -> Void)?

    private let window: UIWindow
    private let rules: MaskRules
    private let maxSeconds: TimeInterval
    private let outputURL: URL
    private let encoder: FrameEncoder
    private var timer: Timer?
    private var started: TimeInterval = 0
    private var observers: [NSObjectProtocol] = []
    private(set) var isRecording = false
    private(set) var framesCaptured = 0
    /// Masks from the last few ticks, newest last. A frame can still show a
    /// field that's since been removed, and then only these cover it.
    private var recentMasks: [[CGRect]] = []
    private static let maskMemory = 3

    init(window: UIWindow, rules: MaskRules, maxSeconds: Int, outputURL: URL) throws {
        self.window = window
        self.rules = rules
        self.maxSeconds = TimeInterval(max(1, min(maxSeconds, AppRemoteConfig.maxRecordingSecondsCap)))
        self.outputURL = outputURL
        let points = window.bounds.size
        // H.264 wants even dimensions.
        let width = Int((points.width * Self.renderScale / 2).rounded(.down)) * 2
        let height = Int((points.height * Self.renderScale / 2).rounded(.down)) * 2
        guard width >= 16, height >= 16 else { throw CocoaError(.featureUnsupported) }
        encoder = try FrameEncoder(url: outputURL, width: width, height: height)
    }

    func start() {
        guard !isRecording else { return }
        isRecording = true
        started = ProcessInfo.processInfo.systemUptime
        // No recent masks yet, so the first frame waits for what's just been
        // scanned rather than drawing an older one.
        captureFrame(renderer: ScreenCapture.drawHierarchy)
        let t = Timer(timeInterval: 1 / Self.framesPerSecond, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common) // keep recording while the reporter scrolls
        timer = t
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        })
    }

    private var elapsed: TimeInterval { ProcessInfo.processInfo.systemUptime - started }

    private func tick() {
        let seconds = elapsed
        onTick?(seconds)
        if seconds >= maxSeconds {
            stop()
            return
        }
        captureFrame()
    }

    private func captureFrame(renderer: ScreenCapture.Renderer = ScreenCapture.drawLastFrame) {
        guard encoder.isReady else {
            // Skipped, but what's on screen now can be in the next frame.
            remember(ScreenCapture.masks(in: window, rules: rules))
            return
        }
        let frame = ScreenCapture.capture(window, rules: rules, scale: Self.renderScale, alsoMask: recentMasks.flatMap { $0 }, renderer: renderer)
        remember(frame.masks)
        guard let image = frame.image.cgImage else { return }
        framesCaptured += 1
        encoder.append(image, at: elapsed)
    }

    private func remember(_ masks: [CGRect]) {
        recentMasks.append(masks)
        if recentMasks.count > Self.maskMemory { recentMasks.removeFirst() }
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        timer?.invalidate()
        timer = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        let seconds = elapsed
        let url = outputURL
        encoder.finish(at: seconds) { [weak self] error in
            Task { @MainActor in
                if let error {
                    self?.onFinish?(.failure(error))
                } else {
                    self?.onFinish?(.success(MediaClip(url: url, seconds: min(seconds, self?.maxSeconds ?? seconds))))
                }
            }
        }
    }

    /// Stops without keeping the file.
    func cancel() {
        onFinish = nil
        stop()
        try? FileManager.default.removeItem(at: outputURL)
    }
}

/// Encodes frames on its own queue.
final class FrameEncoder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.keroseen.recording", qos: .userInitiated)
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let width: Int
    private let height: Int
    private let busy = LockedValue(false)
    private var startedSession = false
    private var lastTime: CMTime = .negativeInfinity

    init(url: URL, width: Int, height: Int) throws {
        try? FileManager.default.removeItem(at: url)
        self.width = width
        self.height = height
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_200_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 8,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
        ]
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw CocoaError(.featureUnsupported) }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// False while the previous frame is still being encoded.
    var isReady: Bool { !busy.get() }

    func append(_ image: CGImage, at seconds: TimeInterval) {
        busy.set(true)
        queue.async { [self] in
            defer { busy.set(false) }
            // A failed writer (disk full, interrupted) throws on these calls.
            guard writer.status == .writing else { return }
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            guard time > lastTime, input.isReadyForMoreMediaData, let pixels = makeBuffer() else { return }
            CVPixelBufferLockBaseAddress(pixels, [])
            if let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
                                       bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            // The video starts at the first frame written, not the first one
            // offered: one dropped while the writer warms up would otherwise
            // open the video on a stretch with no picture.
            if !startedSession {
                writer.startSession(atSourceTime: time)
                startedSession = true
            }
            if adaptor.append(pixels, withPresentationTime: time) { lastTime = time }
        }
    }

    /// From the adaptor's pool, which only exists once the session has started.
    private func makeBuffer() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let status = adaptor.pixelBufferPool.map { CVPixelBufferPoolCreatePixelBuffer(nil, $0, &buffer) }
            ?? CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        return status == kCVReturnSuccess ? buffer : nil
    }

    func finish(at seconds: TimeInterval, _ done: @escaping @Sendable (Error?) -> Void) {
        queue.async { [self] in
            guard startedSession, writer.status == .writing else {
                if writer.status == .writing || writer.status == .unknown { writer.cancelWriting() }
                done(writer.error ?? CocoaError(.fileWriteUnknown))
                return
            }
            input.markAsFinished()
            let end = CMTime(seconds: seconds, preferredTimescale: 600)
            writer.endSession(atSourceTime: end > lastTime ? end : lastTime)
            writer.finishWriting { [self] in
                done(self.writer.status == .completed ? nil : (self.writer.error ?? CocoaError(.fileWriteUnknown)))
            }
        }
    }
}
