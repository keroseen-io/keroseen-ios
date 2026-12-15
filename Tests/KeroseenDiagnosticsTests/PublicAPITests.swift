import UIKit
import XCTest
@testable import KeroseenDiagnostics

/// `KeroseenDiagnostics`' public calls reach the app's library (a test's,
/// swapped in and put back), and core's view becomes the library's.
final class PublicAPITests: XCTestCase {
    func testThePublicCallsReachTheLibrary() {
        let folder = Fixture.folder(name), answers = Fixture.folder(name)
        defer { for made in [folder, answers] { try? FileManager.default.removeItem(at: made) } }
        let api = FakeAPI() // this test's own: only its library's posts reach it
        let core = FakeCore(Fixture.view())
        let answer = answers.appendingPathComponent("allowed")
        let d = Diagnostics(folder: folder, answer: answer, host: core.host, configuration: api.configuration())
        d.gather = 0.05
        let saved = Diagnostics.shared
        Diagnostics.shared = d
        defer {
            Diagnostics.shared = saved
            wait("its post to be answered", timeout: 30) { d.queue.sync { !d.inFlight } }
            api.close()
        }

        KeroseenDiagnostics.start(requireConsent: true)
        drain(d)
        XCTAssertTrue(d.queue.sync { d.started })
        KeroseenDiagnostics.record(TestError())
        drain(d)
        XCTAssertTrue(api.seen.isEmpty, "consent first")
        KeroseenDiagnostics.setCollectionAllowed(true)
        drain(d)
        XCTAssertEqual(try? String(contentsOf: answer, encoding: .utf8), "1")
        KeroseenDiagnostics.record(TestError(), context: "Now")
        wait("the post") { api.seen.count == 1 }
        KeroseenDiagnostics.setCollectionAllowed(false)
        drain(d)
        XCTAssertEqual(try? String(contentsOf: answer, encoding: .utf8), "0")
    }

    /// Each app writes `true` or `false`: nothing else would fail if a default
    /// came back, since every call here passes one.
    func testStartHasNoDefaultAndNoPageCallsItWithoutOne() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/KeroseenDiagnostics/KeroseenDiagnostics.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("public static func start(requireConsent: Bool) {"))
        for name in try FileManager.default.contentsOfDirectory(atPath: root.path) where name.hasSuffix(".md") && name != "CHANGELOG.md" {
            let page = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
            XCTAssertFalse(page.contains("KeroseenDiagnostics.start()"), name)
        }
    }

    @MainActor
    func testCoresViewBecomesTheLibrarysWithTheAppsBundleAndDevice() throws {
        let view = try XCTUnwrap(HostView((base: "https://api.test.keroseen", key: "kp_k", sdk: "ios/0.1.0 flutter/1.0.0", wifiOnly: true,
                                           debugLogging: false, switches: 5, refused: false, channel: "testflight")))
        XCTAssertEqual(view.base.absoluteString, "https://api.test.keroseen")
        XCTAssertEqual(view.key, "kp_k")
        XCTAssertEqual(view.sdk, "ios/0.1.0 flutter/1.0.0", "a binding's header, as core sends it")
        XCTAssertEqual(view.bundleId, Bundle.main.bundleIdentifier ?? "unknown")
        XCTAssertTrue(view.wifiOnly)
        XCTAssertFalse(view.debugLogging)
        XCTAssertEqual(view.switches, 5)
        XCTAssertEqual(view.context.channel, "testflight")
        XCTAssertEqual(view.context.osName, UIDevice.current.systemName)
        XCTAssertEqual(view.context.osVersion, UIDevice.current.systemVersion)
        XCTAssertFalse(view.context.appVersion.isEmpty, "never empty: the API needs one")
        XCTAssertFalse(view.context.appBuild.isEmpty)
        XCTAssertNil(HostView((base: "", key: "k", sdk: "s", wifiOnly: false, debugLogging: false, switches: 0, refused: false, channel: "debug")),
                     "no API, no view")
    }

    func testTheModelIsTheIdentifierNotAName() {
        XCTAssertEqual(HostView.modelIdentifier(["SIMULATOR_MODEL_IDENTIFIER": "iPhone18,2"]), "iPhone18,2")
        let device = HostView.modelIdentifier([:]) // uname, as on a device
        XCTAssertFalse(device.isEmpty)
        XCTAssertFalse(device.contains(" "), device)
    }
}
