import UIKit

/// Reads `appStoreReceiptURL` through a protocol: the property is
/// deprecated in iOS 18 for `AppTransaction`, which is async and iOS 16+;
/// the receipt's file name is still the documented TestFlight signal.
private protocol ReceiptURLProviding {
    var appStoreReceiptURL: URL? { get }
}
extension Bundle: ReceiptURLProviding {}

enum ChannelDetector {
    /// Debug build or Simulator → `debug`; a sandbox receipt with no
    /// embedded provisioning profile → `testflight`; a production receipt
    /// with none → `app_store`; anything else (ad hoc, enterprise, a release
    /// build run from Xcode) → `unknown`.
    static func detect(isDebug: Bool, isSimulator: Bool, receiptName: String?, hasEmbeddedProfile: Bool) -> AppChannel {
        if isDebug || isSimulator { return .debug }
        if hasEmbeddedProfile { return .unknown }
        switch receiptName {
        case "sandboxReceipt": return .testflight
        case "receipt": return .appStore
        default: return .unknown
        }
    }

    /// Off the main thread: checks for a file in the app bundle.
    static func current(bundle: Bundle = .main) -> AppChannel {
        let receipt = (bundle as ReceiptURLProviding).appStoreReceiptURL?.lastPathComponent
        let profile = bundle.path(forResource: "embedded", ofType: "mobileprovision") != nil
        return detect(isDebug: BuildFlags.isDebug, isSimulator: BuildFlags.isSimulator, receiptName: receipt, hasEmbeddedProfile: profile)
    }
}

enum DeviceModel {
    /// The model identifier (`iPhone16,1`), or the Simulator's.
    static func identifier() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return machine.isEmpty ? "unknown" : machine
    }

    /// A marketing name where the SDK knows one, else the identifier.
    static func name() -> String {
        if BuildFlags.isSimulator, let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] {
            return "\(device) (Simulator)"
        }
        let id = identifier()
        return names[id] ?? id
    }

    private static let names: [String: String] = [
        "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max",
        "iPhone12,8": "iPhone SE (2nd generation)",
        "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,6": "iPhone SE (3rd generation)",
        "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus", "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus", "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,5": "iPhone 16e",
    ]
}

/// The app fields of `AppContext`, read once.
struct AppInfo: Sendable, Equatable {
    var bundleId: String
    var appName: String?
    var version: String
    var build: String

    static func current(bundle: Bundle = .main) -> AppInfo {
        let info = bundle.infoDictionary ?? [:]
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
        return AppInfo(
            bundleId: bundle.bundleIdentifier ?? "unknown",
            appName: name,
            version: (info["CFBundleShortVersionString"] as? String) ?? "0",
            build: (info["CFBundleVersion"] as? String) ?? "0"
        )
    }
}

/// Reads the device fields when a report is made.
@MainActor
enum DeviceSnapshot {
    static func context(app: AppInfo, channel: AppChannel, scene: UIWindowScene?, networkType: AppContext.NetworkType?, diskFreeMb: Int?) -> AppContext {
        let device = UIDevice.current
        let screen = scene?.screen
        let bounds = screen?.bounds ?? scene?.coordinateSpace.bounds ?? .zero
        let orientation: AppContext.Orientation? = scene.map { $0.interfaceOrientation.isLandscape ? .landscape : .portrait }

        let wasMonitoring = device.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true
        let level = device.batteryLevel
        device.isBatteryMonitoringEnabled = wasMonitoring

        return AppContext(
            bundleId: app.bundleId,
            appName: app.appName,
            appVersion: app.version,
            appBuild: app.build,
            channel: channel,
            deviceModel: DeviceModel.name(),
            osName: device.systemName,
            osVersion: device.systemVersion,
            locale: Locale.current.identifier.replacingOccurrences(of: "_", with: "-"),
            screenWidth: Double(bounds.width),
            screenHeight: Double(bounds.height),
            screenScale: Double(screen?.scale ?? 2),
            orientation: orientation,
            networkType: networkType,
            batteryLevel: level >= 0 ? (Double(level) * 100).rounded() / 100 : nil,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            memoryFreeMb: memoryFreeMb(),
            diskFreeMb: diskFreeMb,
            sdkVersion: SDKInfo.version
        )
    }

    /// What the app can still allocate (`os_proc_available_memory`).
    nonisolated static func memoryFreeMb() -> Int? {
        let bytes = os_proc_available_memory()
        return bytes > 0 ? Int(bytes / 1_048_576) : nil
    }

    /// Free space for important data, for the check-before-send step only
    /// (required reason `7D9E.1`: shown to the reporter, sent only if they
    /// leave it on). Off the main thread.
    nonisolated static func diskFreeMb() -> Int? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let bytes = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return Int(bytes / 1_048_576)
    }
}
