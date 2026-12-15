import Foundation
import Keroseen
import UIKit

/// What core says, as the library uses it: the identity for the API, the
/// app's options, the project's switches, and the item's `app_context`.
final class HostView: Sendable {
    let base: URL
    let key: String
    let bundleId: String
    /// `X-Keroseen-SDK`, a binding's included.
    let sdk: String
    let wifiOnly: Bool
    let debugLogging: Bool
    /// `GET /api/app/config`'s `diagnostics`, as bits (`Diagnostics.Switch`):
    /// 0 while the project is paused or off. (Before core has settings there's
    /// no view at all, and what's recorded waits in memory.)
    let switches: Int
    /// Quiet because the key or bundle ID was refused, not paused or off.
    let refused: Bool
    let context: DiagnosticContext

    init(base: URL, key: String, bundleId: String, sdk: String, wifiOnly: Bool, debugLogging: Bool, switches: Int, refused: Bool,
         context: DiagnosticContext) {
        self.base = base
        self.key = key
        self.bundleId = bundleId
        self.sdk = sdk
        self.wifiOnly = wifiOnly
        self.debugLogging = debugLogging
        self.switches = switches
        self.refused = refused
        self.context = context
    }
}

/// The library's view of core: through `DiagnosticsSeam` in an app, or a
/// test's engine in the app-hosted tests.
struct Host: Sendable {
    /// Follows core's settings from the main actor: calls `update` with each
    /// view, nil until core is ready.
    var connect: @Sendable (_ update: @escaping @Sendable (HostView?) -> Void) -> Void
    /// The screen the app named, on the main actor.
    var screen: @MainActor @Sendable () -> String?
    /// A `401` to the library's post: core goes quiet too, as for a report's.
    var refuse: @MainActor @Sendable () -> Void

    static let live = Host(
        connect: { update in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let read = { update(DiagnosticsSeam.current().flatMap(HostView.init)) }
                    DiagnosticsSeam.observe(read)
                    read()
                }
            }
        },
        screen: { DiagnosticsSeam.screen() },
        refuse: { DiagnosticsSeam.refuse() }
    )
}

extension HostView {
    /// From core's view, on the main actor (UIDevice is read there).
    @MainActor
    convenience init?(_ core: DiagnosticsSeam.View) {
        guard let base = URL(string: core.base) else { return nil }
        func info(_ key: String) -> String? { (Bundle.main.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let name = info("CFBundleDisplayName") ?? info("CFBundleName")
        func text(_ s: String?, _ max: Int) -> String { (s ?? "0").cut(max) }
        self.init(
            base: base, key: core.key, bundleId: Bundle.main.bundleIdentifier ?? "unknown", sdk: core.sdk,
            wifiOnly: core.wifiOnly, debugLogging: core.debugLogging, switches: core.switches, refused: core.refused,
            context: DiagnosticContext(
                appName: name?.cut(200), appVersion: text(info("CFBundleShortVersionString"), 64),
                appBuild: text(info("CFBundleVersion"), 64), channel: core.channel,
                deviceModel: Self.modelIdentifier().cut(100), osName: UIDevice.current.systemName.cut(32),
                osVersion: UIDevice.current.systemVersion.cut(64), sdkVersion: Keroseen.sdkVersion.cut(32)))
    }

    /// The model identifier (`iPhone17,1`), or the Simulator's.
    static func modelIdentifier(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let simulated = environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return machine.isEmpty ? "unknown" : machine
    }
}
