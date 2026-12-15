import Keroseen
import SwiftUI

@main
struct FootprintApp: App {
    init() { Keroseen.start(projectKey: "kp_footprint") }

    var body: some Scene {
        WindowGroup { Text("Hello").keroseenScreen("Home") }
    }
}
