import XCTest
@testable import Keroseen

final class ShakeDetectorTests: XCTestCase {
    /// 25 Hz samples from `f(t)`, for `seconds`.
    private func run(_ detector: inout ShakeDetector, from start: TimeInterval = 0, seconds: TimeInterval, _ f: (TimeInterval) -> (Double, Double, Double)) -> [TimeInterval] {
        var shakes: [TimeInterval] = []
        var t = start
        while t < start + seconds {
            let (x, y, z) = f(t)
            if detector.add(x: x, y: y, z: z, time: t) { shakes.append(t) }
            t += 1.0 / 25
        }
        return shakes
    }

    func testAPhoneAtRestNeverShakes() {
        var d = ShakeDetector(sensitivity: .high)
        XCTAssertEqual(run(&d, seconds: 5) { _ in (0, 0, -1) }, [])
    }

    func testAVigorousShakeIsSeenOnce() {
        var d = ShakeDetector(sensitivity: .normal)
        let shakes = run(&d, seconds: 1.2) { t in (sin(t * 2 * .pi * 5) > 0 ? 2.4 : -2.4, 0.2, -1) }
        XCTAssertEqual(shakes.count, 1, "one shake, then the cooldown")
        XCTAssertLessThan(shakes[0], 0.6)
    }

    func testShakingAgainAfterTheCooldownCounts() {
        var d = ShakeDetector(sensitivity: .normal)
        let shakes = run(&d, seconds: 4) { t in (sin(t * 2 * .pi * 5) > 0 ? 2.4 : -2.4, 0, -1) }
        XCTAssertEqual(shakes.count, 3)
        for (a, b) in zip(shakes, shakes.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, 1.5) }
    }

    func testASingleBumpOrWalkingIsNotAShake() {
        var d = ShakeDetector(sensitivity: .normal)
        XCTAssertEqual(run(&d, seconds: 2) { t in abs(t - 1) < 0.03 ? (3, 0, -1) : (0, 0, -1) }, [], "a knock")
        var walking = ShakeDetector(sensitivity: .normal)
        XCTAssertEqual(run(&walking, seconds: 10) { t in (0, 0, -1 - 0.3 * sin(t * 2 * .pi * 2)) }, [], "steps peak around 1.3 g only briefly")
    }

    func testSensitivityChangesTheThreshold() {
        XCTAssertLessThan(ShakeDetector(sensitivity: .high).threshold, ShakeDetector(sensitivity: .normal).threshold)
        XCTAssertLessThan(ShakeDetector(sensitivity: .normal).threshold, ShakeDetector(sensitivity: .low).threshold)
        var low = ShakeDetector(sensitivity: .low)
        XCTAssertEqual(run(&low, seconds: 1) { t in (sin(t * 2 * .pi * 5) > 0 ? 1.45 : -1.45, 0, 0) }, [], "a gentle shake doesn't count on low")
        var high = ShakeDetector(sensitivity: .high)
        XCTAssertEqual(run(&high, seconds: 1) { t in (sin(t * 2 * .pi * 5) > 0 ? 1.45 : -1.45, 0, 0) }.count, 1)
    }
}

final class LogBufferTests: XCTestCase {
    func testItKeepsTheLastLines() {
        let buffer = LogBuffer(capacity: 3)
        for i in 1...5 { buffer.append("line \(i)", level: .info) }
        buffer.flush()
        XCTAssertEqual(buffer.snapshot().map(\.message), ["line 3", "line 4", "line 5"])
    }

    func testLongLinesAreCut() {
        let buffer = LogBuffer(capacity: 3)
        buffer.append(String(repeating: "a", count: 5000), level: .error)
        buffer.flush()
        let line = buffer.snapshot()[0]
        XCTAssertEqual(line.message.count, LogBuffer.maxMessageLength + 1)
        XCTAssertEqual(line.level, .error)
        XCTAssertTrue(line.message.hasSuffix("…"))
    }

    func testLinesSurviveARelaunch() {
        let file = temporaryDirectory().appendingPathComponent("logs.jsonl")
        let first = LogBuffer(capacity: 10)
        first.append("before start", level: .debug)
        first.attach(file: file)
        first.append("checkout opened", level: .info)
        first.append("card declined", level: .warning)
        first.flush()

        let relaunched = LogBuffer(capacity: 10)
        relaunched.append("new launch", level: .info) // logged before start()
        relaunched.attach(file: file)
        relaunched.flush()
        XCTAssertEqual(relaunched.snapshot().map(\.message), ["before start", "checkout opened", "card declined", "new launch"])
        XCTAssertEqual(relaunched.snapshot().map(\.level), [.debug, .info, .warning, .info])
    }

    func testTheFileIsCompacted() throws {
        let file = temporaryDirectory().appendingPathComponent("logs.jsonl")
        let buffer = LogBuffer(capacity: 5)
        buffer.attach(file: file)
        for i in 0..<23 { buffer.append("\(i)", level: .info) }
        buffer.flush()
        let lines = String(decoding: try Data(contentsOf: file), as: UTF8.self).split(separator: "\n")
        XCTAssertLessThanOrEqual(lines.count, 10)
        let relaunched = LogBuffer(capacity: 5)
        relaunched.attach(file: file)
        relaunched.flush()
        XCTAssertEqual(relaunched.snapshot().map(\.message), ["18", "19", "20", "21", "22"])
    }

    func testACorruptLineIsSkipped() throws {
        let file = temporaryDirectory().appendingPathComponent("logs.jsonl")
        try Data("{\"level\":\"info\",\"message\":\"ok\",\"timestamp\":\"t\"}\nnot json\n".utf8).write(to: file)
        let buffer = LogBuffer(capacity: 5)
        buffer.attach(file: file)
        buffer.flush()
        XCTAssertEqual(buffer.snapshot().map(\.message), ["ok"])
    }
}

final class ReportBuilderTests: XCTestCase {
    func parts() -> ReportBuilder.Parts { Self.sampleParts() }

    static func sampleParts() -> ReportBuilder.Parts {
        let input = WireEncodingTests.fullInput()
        let context = ContextSnapshot(appContext: input.appContext, trail: input.screenTrail!, network: input.networkLog!,
                                      logs: input.appLogs!, diskFreeMb: 38000,
                                      reporter: .init(email: "jo@example.com", name: "Jo"), networkBodies: false)
        return ReportBuilder.Parts(note: "  The Pay button stays grey  ", severity: nil, screenName: "Checkout › Payment", screenTitle: "Payment",
                                   context: context, guestToken: "g-1",
                                   voice: MediaClip(url: URL(fileURLWithPath: "/v.m4a"), seconds: 18.04),
                                   recording: MediaClip(url: URL(fileURLWithPath: "/r.mp4"), seconds: 42.26))
    }

    func testEverythingOnExceptFreeStorage() {
        let input = ReportBuilder.input(parts(), include: Inclusions())
        XCTAssertEqual(input.comment, "The Pay button stays grey")
        XCTAssertEqual(input.screenName, "Checkout › Payment")
        XCTAssertEqual(input.authorEmail, "jo@example.com")
        XCTAssertEqual(input.authorName, "Jo")
        XCTAssertEqual(input.guestToken, "g-1")
        XCTAssertNil(input.appContext.diskFreeMb, "free storage is off until the reporter switches it on")
        XCTAssertEqual(input.appContext.deviceModel, "iPhone 15 Pro")
        XCTAssertEqual(input.screenTrail?.count, 1)
        XCTAssertEqual(input.networkLog?.count, 1)
        XCTAssertEqual(input.appLogs?.count, 1)
        XCTAssertEqual(input.voiceSeconds, 18)
        XCTAssertEqual(input.recordingSeconds, 42.3)
    }

    func testFreeStorageOnlyWhenSwitchedOn() {
        var include = Inclusions()
        include.disk = true
        XCTAssertEqual(ReportBuilder.input(parts(), include: include).appContext.diskFreeMb, 38000)
    }

    func testEachSwitchLeavesItsPartOut() {
        let include = Inclusions(screenshot: false, note: false, voice: false, recording: false, device: false, trail: false, network: false, logs: false, disk: false)
        let input = ReportBuilder.input(parts(), include: include)
        XCTAssertEqual(input.comment, "")
        XCTAssertNil(input.screenTrail)
        XCTAssertNil(input.networkLog)
        XCTAssertNil(input.appLogs)
        XCTAssertNil(input.voiceSeconds)
        XCTAssertNil(input.recordingSeconds)
        let c = input.appContext
        XCTAssertEqual(c.deviceModel, "iPhone")
        XCTAssertNil(c.locale)
        XCTAssertNil(c.orientation)
        XCTAssertNil(c.networkType)
        XCTAssertNil(c.batteryLevel)
        XCTAssertNil(c.lowPowerMode)
        XCTAssertNil(c.memoryFreeMb)
        XCTAssertNil(c.diskFreeMb)
        XCTAssertEqual(c.appVersion, "2.4", "the contract's required fields stay")
        XCTAssertEqual(c.osVersion, "27.1")
        XCTAssertEqual(c.screenWidth, 393)
    }

    func testBodiesGoOnlyWhenTheProjectHasThemOn() {
        var p = parts()
        p.context.network[0].requestBody = "{}"
        p.context.network[0].responseBody = "{}"
        p.context.networkBodies = false
        let off = ReportBuilder.input(p, include: Inclusions())
        XCTAssertNil(off.networkLog?.first?.requestBody)
        XCTAssertNil(off.networkLog?.first?.responseBody)
        p.context.networkBodies = true
        let on = ReportBuilder.input(p, include: Inclusions())
        XCTAssertEqual(on.networkLog?.first?.requestBody, "{}")
        XCTAssertEqual(on.networkLog?.first?.responseBody, "{}")
    }

    func testEmptyListsAreLeftOut() {
        var p = parts()
        p.context.trail = []
        p.context.network = []
        p.context.logs = []
        let input = ReportBuilder.input(p, include: Inclusions())
        XCTAssertNil(input.screenTrail)
        XCTAssertNil(input.networkLog)
        XCTAssertNil(input.appLogs)
    }

    func testAnonymousReporter() {
        var p = parts()
        p.context.reporter = .init()
        let input = ReportBuilder.input(p, include: Inclusions())
        XCTAssertNil(input.authorEmail)
        XCTAssertNil(input.authorName)
    }

    func testIdentifyCleansInput() {
        let store = IdentityStore()
        store.set(email: "  jo@example.com ", name: "")
        XCTAssertEqual(store.current, .init(email: "jo@example.com", name: nil))
        store.set(email: nil, name: nil)
        XCTAssertEqual(store.current, .init())
    }

    @MainActor
    func testTheNoteOrTheVoiceNoteHasToStayIn() {
        let frame = ScreenCapture.Frame(image: ScreenCapture.placeholder(size: CGSize(width: 10, height: 10)), masks: [], failedClosed: false)
        let draft = ReportDraft(trigger: .showReporter, capture: frame, screen: .init(name: "Home", title: nil, at: Date()),
                                settings: EffectiveSettings.resolve(state: .active(.fallback), options: .init(), channel: .debug, microphoneDeclared: true),
                                accent: .blue, context: parts().context)
        XCTAssertFalse(draft.canReview)
        XCTAssertFalse(draft.canSend)
        draft.note = "  "
        XCTAssertFalse(draft.canSend, "a blank note doesn't count")
        draft.note = "Broken"
        XCTAssertTrue(draft.canSend)
        draft.include.note = false
        XCTAssertFalse(draft.canSend, "the API takes an empty note only with a voice note")
        draft.voice = MediaClip(url: URL(fileURLWithPath: "/v.m4a"), seconds: 3)
        XCTAssertTrue(draft.canSend)
        draft.include.voice = false
        XCTAssertFalse(draft.canSend)
    }
}

@MainActor
final class ScreenTrailTests: XCTestCase {
    private func window(showing title: String) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let vc = UIViewController()
        vc.title = title
        window.rootViewController = UINavigationController(rootViewController: vc)
        return window
    }

    func testScreensAndTapsAreRecordedInOrder() {
        let trail = ScreenTrail()
        trail.bundleId = "com.example.app"
        let w = window(showing: "Basket")
        trail.track("Shop › Basket", title: "Basket")
        trail.recordTap(at: CGPoint(x: 10.4, y: 20.6), label: "Checkout", in: w)
        trail.recordTap(at: CGPoint(x: 1, y: 2), label: nil, in: w)
        XCTAssertEqual(trail.steps.map(\.description), ["Opened Shop › Basket", "Tapped \u{201C}Checkout\u{201D}", "Tapped at (1, 2)"])
        XCTAssertEqual(trail.steps[1].target, "\u{201C}Checkout\u{201D} at (10, 21)")
        XCTAssertEqual(trail.steps[1].url, "ios-app://com.example.app/Shop/Basket")
        XCTAssertEqual(trail.current(in: w).name, "Shop › Basket", "the app's name wins over the view controller's title")
    }

    func testUIKitScreensAreFoundWithoutAHook() {
        let trail = ScreenTrail()
        let first = window(showing: "Home")
        trail.noteTopViewController(in: first)
        XCTAssertEqual(trail.current(in: first).name, "Home")
        let second = window(showing: "Settings")
        trail.noteTopViewController(in: second)
        XCTAssertEqual(trail.current(in: second).name, "Settings")
        XCTAssertEqual(trail.screenCount, 2)
        trail.trackAutomatically = false
        trail.noteTopViewController(in: window(showing: "Elsewhere"))
        XCTAssertEqual(trail.screenCount, 2)
    }

    func testSwiftUIScreensComeAndGo() {
        let trail = ScreenTrail()
        let home = UUID(), detail = UUID()
        trail.swiftUIAppeared(home, name: "Home", title: nil)
        trail.swiftUIAppeared(detail, name: "Checkout › Payment", title: "Payment")
        XCTAssertEqual(trail.current(in: nil).name, "Checkout › Payment")
        trail.swiftUIDisappeared(detail)
        XCTAssertEqual(trail.current(in: nil).name, "Home")
        XCTAssertEqual(ScreenTrail().current(in: nil).name, "Unnamed screen")
    }

    func testTapsCanBeSwitchedOffAndTheTrailIsBounded() {
        let trail = ScreenTrail()
        let w = window(showing: "Home")
        for i in 0..<100 { trail.recordTap(at: .zero, label: "\(i)", in: w) }
        XCTAssertEqual(trail.steps.count, ScreenTrail.capacity)
        trail.recordTaps = false
        trail.recordTap(at: .zero, label: "ignored", in: w)
        XCTAssertFalse(trail.steps.contains { $0.description.contains("ignored") })
    }
}
