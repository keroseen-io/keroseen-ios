import UIKit
import XCTest
@testable import Keroseen

/// A second mock "network", so two instrumented configurations can be told apart.
final class OtherMockURLProtocol: URLProtocol, @unchecked Sendable {
    static let seen = LockedValue<[URLRequest]>([])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.seen.update { $0.append(request) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 299, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("other".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ForwardingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset(fallback: .json(200, ["from": "mock"]))
        OtherMockURLProtocol.seen.set([])
        NetworkLog.shared.clear()
        NetworkLog.shared.settings = .init(recording: true, bodies: false, maxBodyBytes: 0, maxCalls: 50)
    }

    override func tearDown() {
        NetworkLog.shared.settings = .init()
        super.tearDown()
    }

    func testEachConfigurationKeepsItsOwnSettings() async throws {
        let a = MockURLProtocol.configuration()
        a.httpAdditionalHeaders = ["X-App": "a"]
        Keroseen.instrument(a)
        let b = URLSessionConfiguration.ephemeral
        b.protocolClasses = [OtherMockURLProtocol.self]
        Keroseen.instrument(b)

        let (dataA, _) = try await URLSession(configuration: a).data(from: URL(string: "https://a.example.com/x")!)
        let (dataB, responseB) = try await URLSession(configuration: b).data(from: URL(string: "https://b.example.com/y")!)
        XCTAssertEqual(try jsonObject(dataA)["from"] as? String, "mock", "A's requests go through A's configuration")
        XCTAssertEqual(String(decoding: dataB, as: UTF8.self), "other", "B's through B's")
        XCTAssertEqual((responseB as? HTTPURLResponse)?.statusCode, 299)

        let sentA = try XCTUnwrap(MockURLProtocol.seen.last)
        XCTAssertEqual(sentA.header("X-App"), "a", "the app's own headers still go")
        XCTAssertNil(sentA.header(KeroseenURLProtocol.tokenHeader), "the helper's tag never reaches the server")
        XCTAssertNil(OtherMockURLProtocol.seen.get().first?.value(forHTTPHeaderField: KeroseenURLProtocol.tokenHeader))
        XCTAssertEqual(NetworkLog.shared.snapshot().map(\.url), ["https://a.example.com/x", "https://b.example.com/y"])
    }

    func testBackgroundConfigurationsAreLeftAlone() {
        let background = URLSessionConfiguration.background(withIdentifier: "io.keroseen.tests.\(UUID().uuidString)")
        Keroseen.instrument(background)
        XCTAssertFalse(background.protocolClasses?.contains { $0 == KeroseenURLProtocol.self } ?? false)
        XCTAssertNil(background.httpAdditionalHeaders?[KeroseenURLProtocol.tokenHeader])
    }

    func testHeadersReplacedAfterInstrumentStepAside() async throws {
        let config = MockURLProtocol.configuration()
        Keroseen.instrument(config)
        config.httpAdditionalHeaders = ["X-Later": "1"] // drops the tag
        _ = try await URLSession(configuration: config).data(from: URL(string: "https://c.example.com/z")!)
        XCTAssertEqual(MockURLProtocol.seen.last?.header("X-Later"), "1", "the request still works")
        XCTAssertTrue(NetworkLog.shared.snapshot().isEmpty, "but isn't recorded")
    }
}

@MainActor
final class TapDecisionTests: XCTestCase {
    var window: UIWindow!

    override func setUp() {
        super.setUp()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        window.isHidden = false // a hidden window draws nothing, so masks nothing
        PrivateRegions.shared.removeAll()
    }

    override func tearDown() {
        PrivateRegions.shared.removeAll()
        super.tearDown()
    }

    private func button(_ title: String, _ frame: CGRect, in parent: UIView) -> UIButton {
        let b = UIButton(frame: frame)
        b.setTitle(title, for: .normal)
        b.accessibilityLabel = title
        parent.addSubview(b)
        return b
    }

    func testAButtonTapKeepsItsLabel() {
        let pay = button("Pay $40.00", CGRect(x: 10, y: 10, width: 100, height: 40), in: window)
        XCTAssertEqual(TapLabel.decide(hit: pay, at: CGPoint(x: 20, y: 20), in: window, rules: .strict), .record(label: "Pay $40.00"))
    }

    func testATapInAPrivateViewRecordsNothingAtAll() {
        let pad = UIView(frame: CGRect(x: 0, y: 100, width: 300, height: 300))
        pad.keroseenPrivate = true
        window.addSubview(pad)
        let key = button("7", CGRect(x: 10, y: 10, width: 60, height: 60), in: pad)
        XCTAssertEqual(TapLabel.decide(hit: key, at: CGPoint(x: 20, y: 120), in: window, rules: .strict), .skip, "not even the position (a PIN pad)")
        // A view on top that isn't private, over a private one: the point is enough.
        let overlay = UIView(frame: window.bounds)
        window.addSubview(overlay)
        XCTAssertEqual(TapLabel.decide(hit: overlay, at: CGPoint(x: 20, y: 120), in: window, rules: .strict), .skip)
    }

    func testASwiftUIPrivateRegionRecordsNothing() {
        PrivateRegions.shared.set(UUID(), CGRect(x: 0, y: 400, width: 300, height: 100))
        let host = UIView(frame: window.bounds)
        window.addSubview(host)
        XCTAssertEqual(TapLabel.decide(hit: host, at: CGPoint(x: 50, y: 450), in: window, rules: .strict), .skip)
        XCTAssertEqual(TapLabel.decide(hit: host, at: CGPoint(x: 50, y: 50), in: window, rules: .strict), .record(label: nil))
    }

    func testAContainerLabelThatCouldCarryPrivateTextIsLeftOut() {
        let cell = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 60))
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = "Balance, $12,345.67"
        window.addSubview(cell)
        let amount = UILabel(frame: CGRect(x: 200, y: 10, width: 90, height: 40))
        amount.keroseenPrivate = true
        cell.addSubview(amount)
        let title = UILabel(frame: CGRect(x: 10, y: 10, width: 100, height: 40))
        cell.addSubview(title)
        XCTAssertEqual(TapLabel.decide(hit: title, at: CGPoint(x: 20, y: 20), in: window, rules: .strict), .record(label: nil))
    }

    func testTextFieldsAreNamedNotRead() {
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 200, height: 40))
        field.text = "my secret"
        field.accessibilityLabel = "Password"
        window.addSubview(field)
        XCTAssertEqual(TapLabel.decide(hit: field, at: CGPoint(x: 10, y: 10), in: window, rules: .strict), .record(label: "Text field"))
    }

    func testKeyboardAndSystemWindowsAreNotWatched() {
        final class UIRemoteKeyboardWindowLookalike: UIWindow {}
        XCTAssertTrue(Engine.isHostAppWindow(UIWindow(frame: .zero)))
        XCTAssertFalse(Engine.isHostAppWindow(UIRemoteKeyboardWindowLookalike(frame: .zero)))
        let alert = UIWindow(frame: .zero)
        alert.windowLevel = .alert
        XCTAssertFalse(Engine.isHostAppWindow(alert))
        XCTAssertFalse(Engine.isHostAppWindow(OverlayWindow(frame: .zero)))
    }

    func testRemoteViewsAreMaskedWithWebViews() {
        final class _UIRemoteViewLookalike: UIView {}
        XCTAssertEqual(MaskScanner.reason(for: _UIRemoteViewLookalike(), rules: .strict), .remoteView)
        XCTAssertNil(MaskScanner.reason(for: _UIRemoteViewLookalike(), rules: MaskRules(maskTextInputs: true, maskWebViews: false)))
    }
}

final class BadDataTests: XCTestCase {
    func testAHugeRecordingLimitDoesntCrash() throws {
        for value in ["1e20", "9223372036854775807", "1e308"] {
            let config = try WireJSON.decoder().decode(AppRemoteConfig.self, from: Data(#"{"enabled":true,"max_recording_seconds":\#(value)}"#.utf8))
            XCTAssertEqual(config.maxRecordingSeconds, 180, value)
        }
    }

    func testTagsAreStrippedBeforeTheEmptinessChecks() {
        var input = WireEncodingTests.fullInput()
        input.comment = "<b></b>"
        input.screenName = "<i> </i>"
        let fitted = input.fitted()
        XCTAssertEqual(fitted.comment, "")
        XCTAssertEqual(fitted.screenName, "Unnamed screen")
        XCTAssertEqual(WireLimits.stripTags("Pay <b>now</b> > later"), "Pay now > later")
    }

    @MainActor
    func testANoteOfOnlyTagsCantBeSent() {
        let frame = ScreenCapture.Frame(image: ScreenCapture.placeholder(size: CGSize(width: 4, height: 4)), masks: [], failedClosed: false)
        let draft = ReportDraft(trigger: .showReporter, capture: frame, screen: .init(name: "Home", title: nil, at: Date()),
                                settings: EffectiveSettings.resolve(state: .active(.fallback), options: .init(), channel: .debug, microphoneDeclared: false),
                                accent: .blue, context: ReportBuilderTests.sampleParts().context)
        draft.note = "<br>"
        XCTAssertFalse(draft.canReview)
        XCTAssertFalse(draft.canSend)
    }

    func testAFailedBodyWriteIsRetriedNotDropped() async throws {
        MockURLProtocol.reset([.json(201, QueueHarness.created)])
        let h = QueueHarness(name)
        defer { h.cleanUp() }
        let queue = await h.makeQueue()
        let report = try await queue.enqueue(h.prepared())
        let folder = h.directory.appendingPathComponent(report.id.uuidString)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) // can't write the body
        await queue.processDue()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let reports = await queue.reports
        XCTAssertEqual(reports.map(\.id), [report.id], "kept")
        XCTAssertEqual(MockURLProtocol.seen.count, 0)
        let events = await h.recorder.wait(for: 3)
        XCTAssertTrue(events.contains { if case .willRetry = $0 { return true }; return false })
    }
}
