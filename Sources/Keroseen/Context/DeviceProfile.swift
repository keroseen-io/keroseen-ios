import Foundation

/// One reading in the rolling device profile, as it goes on the wire:
/// `seconds_ago`, `memory_free_mb` (when known) and `thermal_level` (0 nominal
/// to 3 critical). A plain dictionary, because a synthesised Codable struct
/// costs several KB of download and the budget is tight.
typealias AppDeviceSample = [String: Int]

/// The last minute of the device: free memory and heat, every five seconds,
/// in memory only, while the app runs, the project is on and the API takes it
/// (iOS suspends the timer with the app). A report carries it if the reporter
/// leaves "Device and app" on. Each reading is two cheap system calls on a
/// utility queue.
final class DeviceProfile: @unchecked Sendable {
    static let shared = DeviceProfile()
    /// A minute's worth, with the reading at each end.
    static let capacity = 13

    /// Between readings, in milliseconds: five seconds (shorter in tests).
    private let interval: Int
    private let lock = NSLock()
    private var readings: [AppDeviceSample] = []
    private var timer: DispatchSourceTimer?

    init(interval: Int = 5000) {
        self.interval = interval
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return timer != nil
    }

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now(), repeating: .milliseconds(interval), leeway: .milliseconds(interval / 5))
        t.setEventHandler { [weak self] in
            var reading = ["thermal_level": ProcessInfo.processInfo.thermalState.rawValue]
            reading["memory_free_mb"] = DeviceSnapshot.memoryFreeMb()
            self?.record(reading, at: Int(ProcessInfo.processInfo.systemUptime))
        }
        t.resume()
        timer = t
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        timer?.cancel()
        timer = nil
    }

    func record(_ sample: AppDeviceSample, at time: Int) {
        lock.lock(); defer { lock.unlock() }
        if readings.count >= Self.capacity { readings.removeFirst() }
        var stamped = sample
        stamped["seconds_ago"] = time // until samples() turns it into an age
        readings.append(stamped)
    }

    /// The readings of the last minute, oldest first, each with how long ago it was.
    func samples(now: Int = Int(ProcessInfo.processInfo.systemUptime)) -> [AppDeviceSample] {
        lock.lock(); defer { lock.unlock() }
        var out: [AppDeviceSample] = []
        for reading in readings {
            let age = max(0, now - (reading["seconds_ago"] ?? 0))
            if age <= 60 {
                var s = reading
                s["seconds_ago"] = age
                out.append(s)
            }
        }
        return out
    }
}
