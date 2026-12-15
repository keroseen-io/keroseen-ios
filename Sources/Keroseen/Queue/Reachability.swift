import Network
import UIKit

/// The network as `NWPathMonitor` sees it.
struct NetworkStatus: Equatable, Sendable {
    var connected: Bool
    var type: AppContext.NetworkType
    /// Cellular, or Wi-Fi through a personal hotspot.
    var expensive: Bool
    /// Low Data Mode.
    var constrained: Bool

    static let unknown = NetworkStatus(connected: true, type: .unknown, expensive: false, constrained: false)

    /// May the queue send now?
    func allows(wifiOnly: Bool) -> Bool {
        guard connected else { return false }
        guard wifiOnly else { return true }
        return !expensive && (type == .wifi || type == .wired)
    }

    init(connected: Bool, type: AppContext.NetworkType, expensive: Bool, constrained: Bool) {
        self.connected = connected
        self.type = type
        self.expensive = expensive
        self.constrained = constrained
    }

    init(_ path: NWPath) {
        connected = path.status == .satisfied
        if !connected {
            type = .none
        } else if path.usesInterfaceType(.wifi) {
            type = .wifi
        } else if path.usesInterfaceType(.cellular) {
            type = .cellular
        } else if path.usesInterfaceType(.wiredEthernet) {
            type = .wired
        } else {
            type = .unknown
        }
        expensive = path.isExpensive
        constrained = path.isConstrained
    }
}

/// Watches the network on its own queue, from `start()` on.
final class Reachability: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "io.keroseen.network", qos: .utility)

    func start(_ onChange: @escaping @Sendable (NetworkStatus) -> Void) {
        monitor.pathUpdateHandler = { path in onChange(NetworkStatus(path)) }
        monitor.start(queue: queue)
    }

    func stop() { monitor.cancel() }
}

/// `UIApplication.beginBackgroundTask`, so an upload started in the
/// foreground can finish after the app is put away.
struct UIKitBackgroundTasks: BackgroundTasking {
    @MainActor private static var active = Set<Int>()

    func begin(onExpire: @escaping @Sendable () -> Void) async -> Int? {
        await MainActor.run {
            var token = UIBackgroundTaskIdentifier.invalid
            token = UIApplication.shared.beginBackgroundTask(withName: "io.keroseen.upload") {
                onExpire()
                MainActor.assumeIsolated { Self.endNow(token.rawValue) }
            }
            guard token != .invalid else { return nil }
            Self.active.insert(token.rawValue)
            return token.rawValue
        }
    }

    func end(_ token: Int?) async {
        guard let token else { return }
        await MainActor.run { Self.endNow(token) }
    }

    @MainActor private static func endNow(_ token: Int) {
        guard active.remove(token) != nil else { return }
        UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: token))
    }
}
