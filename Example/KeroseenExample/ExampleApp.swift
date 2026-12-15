import Keroseen
import KeroseenDiagnostics
import SwiftUI

/// The keroseen example app: a small shop with a checkout payment screen
/// (a secure card field), an account screen with private views, a UIKit
/// screen, instrumented network calls, and a handled error for the
/// project's Errors tab (KeroseenDiagnostics).
@main
struct ExampleApp: App {
    init() {
        let env = ProcessInfo.processInfo.environment
        let settings = ExampleSettings.current
        // The app-hosted tests drive the SDK themselves; the launch-time
        // baseline (scripts/footprint.sh) runs without it.
        guard env["XCTestConfigurationFilePath"] == nil, env["KEROSEEN_DISABLED"] == nil else { return }
        let started = CFAbsoluteTimeGetCurrent()
        Keroseen.start(
            projectKey: settings.projectKey,
            options: .init(apiBase: settings.apiBase, accentColor: ExampleSettings.accent, triggers: .init(floatingButton: settings.button))
        )
        let elapsed = (CFAbsoluteTimeGetCurrent() - started) * 1000
        // Crashes, hangs and handled errors (Help), if the project has them on.
        // false: this is a test host, whose Help menu has its own switch. An
        // app with users in the EU passes true, and asks them.
        KeroseenDiagnostics.start(requireConsent: false)
        Keroseen.log("Example app launched; Keroseen.start() took \(String(format: "%.2f", elapsed)) ms", level: .info)
        Keroseen.onReportEvent = { event in
            print("keroseen report event: \(event)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// The app's tabs. `KEROSEEN_DEMO=race-days` opens on the second tab, and
/// `custom-bar` on the screen with its own floating bar (for screenshots).
struct RootView: View {
    @State private var tab = ProcessInfo.processInfo.environment["KEROSEEN_DEMO"] == "race-days" ? 1 : 0
    @State private var customBar = ProcessInfo.processInfo.environment["KEROSEEN_DEMO"] == "custom-bar"

    var body: some View {
        TabView(selection: $tab) {
            ContentView(customBar: $customBar)
                .tabItem { Label("Shop", systemImage: "bag") }
                .tag(0)
            RaceDaysView()
                .tabItem { Label("Race days", systemImage: "calendar") }
                .tag(1)
        }
        .fullScreenCover(isPresented: $customBar) { CustomBarView() }
        .accentColor(ExampleSettings.accent.map(Color.init))
    }
}

/// Where the example sends reports. Defaults to the local keroseen API;
/// change it in the app's Settings screen (it takes effect at the next
/// launch) or with the `KEROSEEN_API_BASE` and `KEROSEEN_PROJECT_KEY`
/// environment variables in the scheme.
struct ExampleSettings {
    static let defaultAPIBase = URL(string: "http://localhost:8787")!
    static let defaultProjectKey = "kp_example_local"

    var apiBase: URL
    var projectKey: String
    /// The floating button's style: compact, edge, branded or off
    /// (`KEROSEEN_BUTTON`, or the Settings screen).
    var buttonName = "compact"

    var button: Keroseen.FloatingButton {
        switch buttonName {
        case "edge": return .edge
        case "branded": return .branded
        case "off": return .off
        default: return .compact
        }
    }

    static var current: ExampleSettings {
        let env = ProcessInfo.processInfo.environment
        let defaults = UserDefaults.standard
        let base = env["KEROSEEN_API_BASE"] ?? defaults.string(forKey: "example.apiBase")
        let key = env["KEROSEEN_PROJECT_KEY"] ?? defaults.string(forKey: "example.projectKey")
        return ExampleSettings(
            apiBase: base.flatMap(URL.init(string:)) ?? defaultAPIBase,
            projectKey: (key?.isEmpty == false ? key : nil) ?? defaultProjectKey,
            buttonName: env["KEROSEEN_BUTTON"] ?? defaults.string(forKey: "example.button") ?? "compact"
        )
    }

    /// An accent for the app (`KEROSEEN_ACCENT=#3B2A7A`), which keroseen's
    /// sheet and floating button take too. Without it, the system's blue.
    static var accent: UIColor? {
        guard let hex = ProcessInfo.processInfo.environment["KEROSEEN_ACCENT"]?.dropFirst(), hex.count == 6,
              let rgb = Int(hex, radix: 16) else { return nil }
        return UIColor(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    func save() {
        UserDefaults.standard.set(apiBase.absoluteString, forKey: "example.apiBase")
        UserDefaults.standard.set(projectKey, forKey: "example.projectKey")
        UserDefaults.standard.set(buttonName, forKey: "example.button")
    }
}
