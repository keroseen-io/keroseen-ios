// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Keroseen",
    defaultLocalization: "en",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "Keroseen", targets: ["Keroseen"]),
        // Crash reports and handled errors, opt in: an app that doesn't add
        // this product links, collects and declares nothing new
        // (docs/crash-reports.md in the keroseen repo, decision 3).
        .library(name: "KeroseenDiagnostics", targets: ["KeroseenDiagnostics"]),
    ],
    targets: [
        .target(
            name: "Keroseen",
            resources: [.process("Resources")],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .target(
            name: "KeroseenDiagnostics",
            dependencies: ["Keroseen", "KeroseenDiagnosticsShim"],
            resources: [.process("Resources")],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        // KeroseenDiagnostics' only Objective-C: MetricKit's serializers are
        // called inside @try, which Swift has no way to write. Not a product.
        .target(name: "KeroseenDiagnosticsShim"),
        .testTarget(name: "KeroseenTests", dependencies: ["Keroseen"]),
        // Fixtures: the wire format's golden copies, read from the source folder
        // (and by scripts/check-diagnostics-contract.sh).
        .testTarget(name: "KeroseenDiagnosticsTests", dependencies: ["KeroseenDiagnostics"], exclude: ["Fixtures"]),
    ]
)
