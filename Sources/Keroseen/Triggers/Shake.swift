import CoreMotion
import UIKit

/// Spots a shake in accelerometer samples: within half a second, at least
/// three quarters of the samples are accelerating harder than the
/// threshold. Pure, so it's unit-tested with made-up samples.
struct ShakeDetector {
    /// In g, including gravity (a phone at rest reads 1 g).
    var threshold: Double
    var window: TimeInterval = 0.5
    var minimumSpan: TimeInterval = 0.25
    var minimumSamples = 4
    var cooldown: TimeInterval = 1.5

    private var samples: [(time: TimeInterval, accelerating: Bool)] = []
    private var lastShake: TimeInterval = -.infinity

    init(sensitivity: Keroseen.ShakeSensitivity) {
        switch sensitivity {
        case .low: threshold = 1.55
        case .normal: threshold = 1.35
        case .high: threshold = 1.15
        }
    }

    /// Adds a sample; true when it completes a shake.
    mutating func add(x: Double, y: Double, z: Double, time: TimeInterval) -> Bool {
        let accelerating = (x * x + y * y + z * z) > threshold * threshold
        samples.append((time, accelerating))
        samples.removeAll { $0.time < time - window }
        guard time - lastShake >= cooldown,
              samples.count >= minimumSamples,
              let first = samples.first, time - first.time >= minimumSpan else { return false }
        let count = samples.filter(\.accelerating).count
        if count * 4 >= samples.count * 3 {
            lastShake = time
            samples.removeAll()
            return true
        }
        return false
    }
}

/// Listens for shakes with the accelerometer, only while the app is active
/// and the shake trigger is on.
///
/// Why the accelerometer: UIKit delivers shakes as motion events to the
/// first responder, and an SDK can only see those by subclassing or
/// swizzling the host's window or application, which keroseen doesn't do.
/// The accelerometer needs no hook and no permission, never touches the
/// host's motion events (so it can't swallow them, and shake-to-undo still
/// works), and works whatever is first responder. It samples at 25 Hz on a
/// background queue. The Simulator has no accelerometer: use the floating
/// button or `Keroseen.showReporter()` there.
@MainActor
final class ShakeMonitor {
    var onShake: (() -> Void)?

    private var manager: CMMotionManager?
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        q.name = "io.keroseen.shake"
        return q
    }()
    private var wanted = false
    private var sensitivity: Keroseen.ShakeSensitivity = .normal
    private var appActive = UIApplication.shared.applicationState == .active
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appActive = true; self?.update() }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appActive = false; self?.update() }
        })
    }

    func setEnabled(_ enabled: Bool, sensitivity: Keroseen.ShakeSensitivity) {
        let changed = sensitivity != self.sensitivity
        wanted = enabled
        self.sensitivity = sensitivity
        if changed { stop() }
        update()
    }

    private func update() {
        if wanted && appActive { start() } else { stop() }
    }

    private func start() {
        if manager?.isAccelerometerActive == true { return }
        let motion = manager ?? CMMotionManager()
        manager = motion
        guard motion.isAccelerometerAvailable else {
            DebugLog.once("no-accelerometer", "Shake to report needs an accelerometer, and the Simulator has none. Use the floating button or Keroseen.showReporter() here.")
            return
        }
        motion.accelerometerUpdateInterval = 1.0 / 25.0
        let state = DetectorBox(ShakeDetector(sensitivity: sensitivity))
        motion.startAccelerometerUpdates(to: queue) { [weak self] data, _ in
            guard let data else { return }
            let a = data.acceleration
            if state.add(x: a.x, y: a.y, z: a.z, time: data.timestamp) {
                DispatchQueue.main.async { self?.onShake?() }
            }
        }
    }

    private func stop() {
        manager?.stopAccelerometerUpdates()
    }
}

/// The detector's state, used only on the shake queue.
private final class DetectorBox: @unchecked Sendable {
    private var detector: ShakeDetector
    init(_ detector: ShakeDetector) { self.detector = detector }
    func add(x: Double, y: Double, z: Double, time: TimeInterval) -> Bool {
        detector.add(x: x, y: y, z: z, time: time)
    }
}
