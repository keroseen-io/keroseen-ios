import Keroseen
import KeroseenDiagnostics
import SwiftUI

@main
struct FootprintApp: App {
    init() {
        Keroseen.start(projectKey: "kp_footprint")
        KeroseenDiagnostics.start(requireConsent: false)
    }

    var body: some Scene {
        WindowGroup {
            Text("Hello").keroseenScreen("Home")
                .onTapGesture { KeroseenDiagnostics.record(CocoaError(.fileNoSuchFile), context: "Home") }
        }
    }
}
