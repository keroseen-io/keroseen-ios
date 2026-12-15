import XCTest
@testable import KeroseenDiagnostics

/// MetricKit's payloads reduced to the API's items: the four crashes step 0's
/// iPhone delivered (`Fixtures/metrickit/probe-*.json`, iOS 26.6.2, as
/// `jsonRepresentation()` gave them), checked against keroseen's API's own
/// reduction of them (`api-probe-crashes.json`, its
/// `packages/api/src/__tests__/fixtures/diagnostics/probe-crashes.json`); an
/// Objective-C exception's crash and an aggregated hang as MetricKit's own
/// `jsonRepresentation()` writes them (`framework-shapes.json`: written by the
/// iOS 26.3 Simulator's MetricKit from objects made with its initializers, so
/// real keys and shapes with made-up frames); a hang in Apple's documented
/// shape (no device has delivered one yet); and payloads made here for every
/// rule and every way a payload can be wrong. MetricKit's
/// `dictionaryRepresentation()` is the graph its JSON is written from (checked
/// on the same Simulator), so the tests read the fixtures' JSON into one.
final class ReductionTests: XCTestCase {
    // MARK: Payloads

    /// Step 0's four crashes, by what caused them: (file, exception type, code, signal, attributed frames, images).
    static let probes: [(String, Int, Int, Int, Int, Int)] = [
        ("probe-fatal-error", 6, 1, 5, 51, 13),
        ("probe-out-of-bounds", 6, 1, 5, 48, 12),
        ("probe-force-unwrap", 1, 1, 11, 55, 13),
        ("probe-objc-exception", 10, 0, 6, 59, 15),
    ]
    /// `2026-11-02 11:39:00` in the payloads: Sydney's 11:39 on 2 November, 00:39 UTC.
    static let at = Date(timeIntervalSince1970: 1_793_579_940)
    static let app = "229B9090-251A-38E3-998F-B2D5AC07E9E4"
    static let dyld = "0F8D35B6-556F-3E34-8EAA-80AB54047DC5"
    static let pthread = "34B44744-BC64-386E-AB90-EEE86B23AC46"
    static let kernel = "18665B3F-6D51-33AB-B9E9-63062200EC42"
    static let uikit = "0D94422F-FE7C-302E-B896-3BC5873C0CFC"

    static func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: WireTests.fixtures.appendingPathComponent("metrickit").appendingPathComponent(name + ".json"))
    }

    /// A payload whose contents are this JSON, as `dictionaryRepresentation()` gives them.
    static func payload(json: Data, begin: Date = at, end: Date? = nil, hangs: [Double] = []) -> DiagnosticPayload {
        DiagnosticPayload(begin: begin, end: end ?? begin, hangs: hangs) { (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] }
    }

    static func probe(_ name: String, begin: Date = at, end: Date? = nil) throws -> DiagnosticPayload {
        payload(json: try fixture(name), begin: begin, end: end)
    }

    static func hang(begin: Date = at, durations: [Double] = [20_000]) throws -> DiagnosticPayload {
        payload(json: try fixture("hang-documented"), begin: begin, hangs: durations)
    }

    /// A frame as MetricKit writes one, its callers (or callees) in `sub`.
    static func frame(_ name: String, _ uuid: String, _ offset: Any = 4096, address: Any? = nil, samples: Any = 1,
                      _ sub: [[String: Any]]? = nil) -> [String: Any] {
        var frame: [String: Any] = ["binaryName": name, "binaryUUID": uuid, "offsetIntoBinaryTextSegment": offset, "sampleCount": samples]
        frame["address"] = address ?? ((offset as? Int).map { 4_306_534_400 + $0 } ?? 0)
        frame["subFrames"] = sub
        return frame
    }

    /// A chain, first frame outermost in the tree (each next one its subframe).
    static func chain(_ frames: [[String: Any]]) -> [String: Any] {
        var node = frames[frames.count - 1]
        for frame in frames.dropLast().reversed() {
            var parent = frame
            parent["subFrames"] = [node]
            node = parent
        }
        return node
    }

    static func stack(_ roots: [[String: Any]], attributed: Bool = false) -> [String: Any] {
        ["threadAttributed": attributed, "callStackRootFrames": roots]
    }

    /// A payload with these diagnostics under `crashDiagnostics` (or `hangDiagnostics`).
    static func payload(_ diagnostics: [Any], kind: String = "crashDiagnostics", hangs: [Double] = [], begin: Date = at, end: Date? = nil) -> DiagnosticPayload {
        payload(json: try! JSONSerialization.data(withJSONObject: [kind: diagnostics, "timeStampBegin": "2026-11-02 11:39:00"]),
                begin: begin, end: end, hangs: hangs)
    }

    static func diagnostic(_ stacks: [[String: Any]], perThread: Any = true, meta: [String: Any] = [:], extra: [String: Any] = [:]) -> [String: Any] {
        var d: [String: Any] = ["version": "1.0.0", "callStackTree": ["callStacks": stacks, "callStackPerThread": perThread], "diagnosticMetaData": meta]
        d.merge(extra) { $1 }
        return d
    }

    /// The app's main thread at a crash, innermost first: app, UIKit, then dyld's `start`.
    static func mainThread(attributed: Bool = true) -> [String: Any] {
        stack([chain([frame("MetricKitProbe", app, 22460), frame("UIKitCore", uikit, 2_101_924), frame("dyld", dyld, 19484)])],
              attributed: attributed)
    }

    static func reduce(_ payload: DiagnosticPayload, context: DiagnosticContext = Fixture.context, appImages: [String] = ["MetricKitProbe"],
                       composed: Bool = false, accept: (DiagnosticKind, Int?) -> Bool = { _, _ in true }) -> [Reduction.Reduced] {
        Reduction.items(((try? payload.read()) ?? nil) ?? [:], of: payload, context: context, appImages: appImages, composed: composed, accept: accept)
    }

    func reduce(_ payload: DiagnosticPayload, context: DiagnosticContext = Fixture.context, composed: Bool = false) -> [Reduction.Reduced] {
        Self.reduce(payload, context: context, composed: composed)
    }

    /// The one item the payload makes, as it's sent (encoded, then read back).
    func item(_ payload: DiagnosticPayload, composed: Bool = false, file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let reduced = reduce(payload, composed: composed)
        XCTAssertEqual(reduced.count, 1, file: file, line: line)
        return try sent(try XCTUnwrap(reduced.first?.item, file: file, line: line))
    }

    func sent(_ item: [String: Any]) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(Wire.encode(item))) as? [String: Any])
    }

    func threads(_ item: [String: Any]) -> [[String: Any]] { item["threads"] as? [[String: Any]] ?? [] }
    func frames(_ thread: [String: Any]) -> [[String: Any]] { thread["frames"] as? [[String: Any]] ?? [] }
    func names(_ item: [String: Any], thread: Int = 0) -> [String] {
        let images = item["images"] as? [String: String] ?? [:]
        return frames(threads(item)[thread]).map { images[$0["image"] as? String ?? ""] ?? "?" }
    }

    // MARK: Step 0's crashes

    func testEachProbeCrashBecomesOneItemTheAPITakes() throws {
        for (name, type, code, signal, attributedFrames, images) in Self.probes {
            let reduced = reduce(try Self.probe(name))
            XCTAssertEqual(reduced.count, 1, name)
            XCTAssertEqual(reduced.first?.kind, .crash)
            let item = try sent(try XCTUnwrap(reduced.first?.item, name))
            XCTAssertEqual(item["kind"] as? String, "crash")
            XCTAssertEqual(item["client_id"] as? String, reduced.first?.id)
            XCTAssertEqual(item["app_images"] as? [String], ["MetricKitProbe"])
            XCTAssertEqual((item["images"] as? [String: String])?.count, images, name)
            let threads = threads(item)
            // Each probe crash has one more thread with frames, and empty ones, left out.
            XCTAssertEqual(threads.map { $0["attributed"] as? Bool }, [true, false], name)
            XCTAssertEqual(threads.map { frames($0).count }, [attributedFrames, 13], name)
            XCTAssertEqual(names(item).last, "dyld", "innermost first, as MetricKit gives a crash: the main thread ends at dyld's start")
            XCTAssertEqual(names(item, thread: 1).last, "libsystem_pthread.dylib")
            let exception = try XCTUnwrap(item["exception"] as? [String: Any])
            XCTAssertEqual(exception["type"] as? Int, type, name)
            XCTAssertEqual(exception["code"] as? Int, code, name)
            XCTAssertEqual(exception["signal"] as? Int, signal, name)
            XCTAssertNil(exception["name"], "step 0's reports had no exception reason")
            XCTAssertEqual(item["occurred_at"] as? String, "2026-11-02T00:39:00.000Z")
            XCTAssertNil(item["hang_duration_ms"])
            XCTAssertNil(item["error"])
        }
    }

    func testFramesAreMetricKitsOwnOffsetsAndAddressesWithNoReturnAddressAdjustment() throws {
        // keroseen's resolver looks every frame but the top one up at offset − 1
        // (step 0), and reads an offset of 2^32 or more as a load address: the SDK
        // sends both as MetricKit gives them, or a return address would be moved twice.
        let item = try item(try Self.probe("probe-out-of-bounds"))
        let top = try XCTUnwrap(frames(threads(item)[0]).first)
        XCTAssertEqual(top["image"] as? String, Self.app.lowercased(), "UUIDs in lower case")
        XCTAssertEqual(top["offset"] as? Int, 22460)
        XCTAssertEqual(top["address"] as? Int, 4_329_166_780)
        XCTAssertNil(top["samples"], "a crash's frames carry no samples")
        let next = frames(threads(item)[0])[1]
        XCTAssertEqual(next["offset"] as? Int, 9_738_268)
        XCTAssertEqual(next["address"] as? Int, 6_707_415_068)
        XCTAssertEqual(names(item).prefix(2), ["MetricKitProbe", "SwiftUI"])
    }

    func testTheReportsBuildAndDeviceAndNothingAboutThePerson() throws {
        var host = Fixture.context
        host.appVersion = "1.0"
        host.appBuild = "1"
        host.channel = "debug"
        host.deviceModel = "iPhone16,2"
        host.osVersion = "26.7"
        let reduced = Self.reduce(try Self.probe("probe-fatal-error"), context: host)
        let item = try XCTUnwrap(reduced.first?.item)
        let context = try XCTUnwrap(item["app_context"] as? [String: Any])
        XCTAssertEqual(context["app_version"] as? String, "1.0")
        XCTAssertEqual(context["app_build"] as? String, "1")
        XCTAssertEqual(context["channel"] as? String, "debug", "the running build's channel when it's the report's build")
        XCTAssertEqual(context["device_model"] as? String, "iPhone17,1", "the report's device")
        XCTAssertEqual(context["os_version"] as? String, "26.6.2", "the report's iOS, as UIDevice gives it")
        XCTAssertEqual(context["os_name"] as? String, "iOS")
        XCTAssertEqual(context["app_name"] as? String, "Acme Shop")
        XCTAssertEqual(context["sdk_version"] as? String, "0.1.0")
        let text = String(decoding: try XCTUnwrap(Wire.encode(item)), as: UTF8.self)
        for never in ["pid", "regionFormat", "\"AU\"", "locale", "lowPowerModeEnabled", "bundleIdentifier", "platformArchitecture", "arm64e"] {
            XCTAssertFalse(text.contains(never), "never sent: \(never)")
        }
    }

    func testTheForceUnwrapsMemoryRegionIsSentScrubbedAndTrimmed() throws {
        let exception = try XCTUnwrap(try item(try Self.probe("probe-force-unwrap"))["exception"] as? [String: Any])
        let region = try XCTUnwrap(exception["vm_region_info"] as? String)
        XCTAssertTrue(region.hasPrefix("0xfffffffffffffff8 is not in any region."))
        XCTAssertTrue(region.hasSuffix("UNUSED SPACE AT END"))
        XCTAssertNil(exception["termination_reason"])
    }

    // MARK: Hangs

    func testAHangTakesTheHeaviestPathWithItsSamplesAndItsDuration() throws {
        let item = try item(try Self.hang())
        XCTAssertEqual(item["kind"] as? String, "hang")
        XCTAssertEqual(item["hang_duration_ms"] as? Double, 20_000)
        XCTAssertNil(item["exception"], "only a crash has one")
        XCTAssertEqual(item["occurred_at"] as? String, "2026-11-02T00:39:00.000Z")
        let main = threads(item)[0]
        XCTAssertEqual(main["attributed"] as? Bool, true)
        // The busy loop (14 samples) over the kernel wait (6).
        XCTAssertEqual(names(item), ["MetricKitProbe", "MetricKitProbe", "SwiftUI", "UIKitCore", "CoreFoundation", "GraphicsServices",
                                     "UIKitCore", "MetricKitProbe", "dyld"])
        XCTAssertEqual(frames(main).first?["offset"] as? Int, 30144)
        XCTAssertEqual(frames(main).map { $0["samples"] as? Int }, Array(repeating: 14, count: 9))
        XCTAssertEqual(frames(threads(item)[1]).map { $0["samples"] as? Int }, [20, 20])
    }

    func testAHangsDurationIsTheTypedOneClampedAndLeftOutWhenUnknown() throws {
        XCTAssertNil(try item(try Self.hang(durations: []))["hang_duration_ms"], "no duration: none sent (the JSON's text isn't read)")
        XCTAssertNil(try item(try Self.hang(durations: [.nan]))["hang_duration_ms"])
        XCTAssertNil(try item(try Self.hang(durations: [.infinity]))["hang_duration_ms"])
        XCTAssertEqual(try item(try Self.hang(durations: [-5]))["hang_duration_ms"] as? Double, 0)
        XCTAssertEqual(try item(try Self.hang(durations: [100_000_000]))["hang_duration_ms"] as? Double, 86_400_000)
        XCTAssertEqual(try item(try Self.hang(durations: [1234.5]))["hang_duration_ms"] as? Double, 1234.5)
    }

    func testARootFirstHangPathIsTurnedInnermostFirst() throws {
        // As a sampled tree may come: dyld's start at the root, the app's busy frame the leaf.
        let rootFirst = Self.chain([Self.frame("dyld", Self.dyld, 19484, samples: 9), Self.frame("UIKitCore", Self.uikit, 2_101_924, samples: 9),
                                    Self.frame("MetricKitProbe", Self.app, 30144, samples: 9)])
        let item = try item(Self.payload([Self.diagnostic([Self.stack([rootFirst], attributed: true)])], kind: "hangDiagnostics", hangs: [3000]))
        XCTAssertEqual(names(item), ["MetricKitProbe", "UIKitCore", "dyld"])
        // Not per thread and starting where a thread does, even with its leaf in
        // libsystem_pthread (a wait on a lock), it's root first.
        let waiting = Self.chain([Self.frame("dyld", Self.dyld, 19484), Self.frame("UIKitCore", Self.uikit, 2_101_924),
                                  Self.frame("libsystem_pthread.dylib", Self.pthread, 2252)])
        let held = try self.item(Self.payload([Self.diagnostic([Self.stack([waiting], attributed: true)], perThread: false)], kind: "hangDiagnostics"))
        XCTAssertEqual(names(held), ["libsystem_pthread.dylib", "UIKitCore", "dyld"])
        let perThread = try self.item(Self.payload([Self.diagnostic([Self.stack([waiting], attributed: true)], perThread: true)], kind: "hangDiagnostics"))
        XCTAssertEqual(names(perThread), ["dyld", "UIKitCore", "libsystem_pthread.dylib"], "per thread, both ends say where a thread starts: as it is")
    }

    func testACrashsStackIsNeverTurnedRound() throws {
        // A crash's stack is innermost first as MetricKit gives it (step 0's four),
        // even when its top is in libsystem_pthread or dyld and it's cut short.
        let worker = Self.chain([Self.frame("libsystem_pthread.dylib", Self.pthread, 2252), Self.frame("libsystem_kernel.dylib", Self.kernel, 6620)])
        let item = try item(Self.payload([Self.diagnostic([Self.mainThread(), Self.stack([worker])], perThread: false)]))
        XCTAssertEqual(names(item, thread: 1), ["libsystem_pthread.dylib", "libsystem_kernel.dylib"])
        let inDyld = Self.chain([Self.frame("dyld", Self.dyld, 100), Self.frame("UIKitCore", Self.uikit, 2_101_924)])
        let second = try self.item(Self.payload([Self.diagnostic([Self.mainThread(), Self.stack([inDyld])])]))
        XCTAssertEqual(names(second, thread: 1), ["dyld", "UIKitCore"])
    }

    func testWhenNeitherEndOfAHangSaysTheTreesOwnFlagDecides() throws {
        // Cut short, a path may end nowhere near where its thread started.
        let path = Self.chain([Self.frame("UIKitCore", Self.uikit, 2_101_924), Self.frame("MetricKitProbe", Self.app, 30144)])
        func hang(_ perThread: Any) throws -> [String: Any] {
            try item(Self.payload([Self.diagnostic([Self.stack([path], attributed: true)], perThread: perThread)], kind: "hangDiagnostics"))
        }
        XCTAssertEqual(names(try hang(true)), ["UIKitCore", "MetricKitProbe"], "per thread: innermost first, as a crash's")
        XCTAssertEqual(names(try hang(false)), ["MetricKitProbe", "UIKitCore"], "not per thread: root first, as Sentry reads such trees")
        XCTAssertEqual(names(try hang("yes")), ["UIKitCore", "MetricKitProbe"], "a flag that isn't a Bool says nothing")
        let crash = try item(Self.payload([Self.diagnostic([Self.stack([path], attributed: true)], perThread: false)]))
        XCTAssertEqual(names(crash), ["UIKitCore", "MetricKitProbe"], "a crash's, never")
    }

    func testAnAggregatedHangAsMetricKitWritesIt() throws {
        // MetricKit's own JSON: no `threadAttributed` in an aggregated tree, and
        // `hangDuration` as whole seconds ("5 sec" for 5.25 s), so the typed one.
        let payload = Self.payload(json: try Self.fixture("framework-shapes"), hangs: [5250])
        let hang = try XCTUnwrap(reduce(payload).first { $0.kind == .hang }?.item)
        let item = try sent(hang)
        XCTAssertEqual(item["hang_duration_ms"] as? Double, 5250)
        XCTAssertEqual(threads(item).map { $0["attributed"] as? Bool }, [false], "sent, with no attributed thread")
        XCTAssertEqual(names(item), ["MetricKitProbe", "UIKitCore", "dyld"])
        XCTAssertFalse(String(decoding: try XCTUnwrap(Wire.encode(item)), as: UTF8.self).contains("Runloop"), "not its hangType")
    }

    func testTheHeaviestPathTakesTheFirstOfEqualsAndCountsMissingSamplesAsNone() {
        let a = Self.frame("A", Self.app, 1, samples: 3)
        let b = Self.frame("B", Self.uikit, 2, samples: 3)
        XCTAssertEqual(Reduction.heaviest([a, b]).map { $0["binaryName"] as? String }, ["A"])
        var unsampled = Self.frame("C", Self.app, 3)
        unsampled["sampleCount"] = nil
        XCTAssertEqual(Reduction.heaviest([unsampled, Self.frame("D", Self.app, 4, samples: 1)]).map { $0["binaryName"] as? String }, ["D"])
        XCTAssertEqual(Reduction.heaviest(["not a frame", a]).map { $0["binaryName"] as? String }, ["A"])
        XCTAssertTrue(Reduction.heaviest(["not a frame"]).isEmpty)
        XCTAssertTrue(Reduction.heaviest(nil).isEmpty)
        XCTAssertTrue(Reduction.heaviest("frames").isEmpty)
    }

    // MARK: Threads

    func testThreadsGoAttributedFirstThenMainThenTheRest() throws {
        let worker = Self.stack([Self.chain([Self.frame("libsystem_kernel.dylib", Self.kernel, 6620), Self.frame("libsystem_pthread.dylib", Self.pthread, 2252)])])
        let crashed = Self.stack([Self.chain([Self.frame("MetricKitProbe", Self.app, 100), Self.frame("libsystem_pthread.dylib", Self.pthread, 2252)])],
                                 attributed: true)
        let item = try item(Self.payload([Self.diagnostic([worker, Self.mainThread(attributed: false), crashed])]))
        XCTAssertEqual(threads(item).map { $0["attributed"] as? Bool }, [true, false, false])
        XCTAssertEqual(names(item, thread: 0).first, "MetricKitProbe", "the attributed thread first")
        XCTAssertEqual(names(item, thread: 1).last, "dyld", "then the main thread")
        XCTAssertEqual(names(item, thread: 2).first, "libsystem_kernel.dylib")
        // libdyld's start, before iOS 15, is the main thread's too.
        let old = Self.stack([Self.chain([Self.frame("UIKitCore", Self.uikit, 1), Self.frame("libdyld.dylib", Self.dyld, 2)])])
        XCTAssertEqual(names(try self.item(Self.payload([Self.diagnostic([worker, old])]))), ["UIKitCore", "libdyld.dylib"])
    }

    func testAtMost8Threads128FramesAnd64Binaries() throws {
        let many = (0..<12).map { _ in Self.mainThread(attributed: false) }
        XCTAssertEqual(threads(try item(Self.payload([Self.diagnostic(many)]))).count, DiagnosticLimits.threads)

        let deep = Self.chain((0..<200).map { Self.frame("MetricKitProbe", Self.app, $0 * 4) })
        let cut = threads(try item(Self.payload([Self.diagnostic([Self.stack([deep], attributed: true)])])))[0]
        XCTAssertEqual(frames(cut).count, DiagnosticLimits.frames)
        XCTAssertEqual(frames(cut).first?["offset"] as? Int, 0, "the innermost frames are kept")

        // 70 binaries: the thread ends at the 65th's first frame; a later thread at its first new one.
        func uuid(_ i: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", i) }
        let wide = Self.chain((0..<70).map { Self.frame("Lib\($0)", uuid($0), 8) })
        let later = Self.chain([Self.frame("Lib1", uuid(1), 8), Self.frame("Lib69", uuid(69), 8), Self.frame("Lib2", uuid(2), 8)])
        let item = try item(Self.payload([Self.diagnostic([Self.stack([wide], attributed: true), Self.stack([later])])]))
        XCTAssertEqual((item["images"] as? [String: String])?.count, DiagnosticLimits.images)
        XCTAssertEqual(frames(threads(item)[0]).count, 64)
        XCTAssertEqual(names(item, thread: 1), ["Lib1"])
    }

    func testFramesWithoutABinaryOrAnExactOffsetAndAddressAreLeftOut() throws {
        var unnamed = Self.frame("", Self.uikit, 7)
        unnamed["binaryName"] = nil
        let path = Self.chain([
            Self.frame("MetricKitProbe", "not-a-uuid", 1),
            Self.frame("MetricKitProbe", Self.app, -1),
            Self.frame("MetricKitProbe", Self.app, 1.5),
            Self.frame("MetricKitProbe", Self.app, "12"),
            Self.frame("MetricKitProbe", Self.app, 9_007_199_254_740_992),
            Self.frame("MetricKitProbe", Self.app, 8, address: -4),
            Self.frame("MetricKitProbe", Self.app, 8, address: NSNull()),
            Self.frame("MetricKitProbe", Self.app, 22460),
            unnamed,
            Self.frame("dyld", Self.dyld, 19484),
        ])
        let item = try item(Self.payload([Self.diagnostic([Self.stack([path], attributed: true)])]))
        XCTAssertEqual(frames(threads(item)[0]).map { $0["offset"] as? Int }, [22460, 7, 19484])
        XCTAssertEqual((item["images"] as? [String: String])?[Self.uikit.lowercased()], "unknown", "a binary with no name still names the frame")
        // A thread with no frame that can be sent is left out; an item with none isn't made.
        let none = Self.chain([Self.frame("MetricKitProbe", "nope", 1)])
        let reduced = reduce(Self.payload([Self.diagnostic([Self.stack([none], attributed: true), Self.stack([])])]))
        XCTAssertEqual(reduced.count, 1)
        XCTAssertNil(reduced.first?.item, "nothing to send")
        XCTAssertNotNil(reduced.first?.id, "but its id, so it's remembered as seen")
    }

    func testAThreadThatWouldReadRootFirstToTheAPIIsLeftOutAndAReportWithoutItsAttributedThreadIsntSent() throws {
        // A crash inside dyld (dlopen from the app) is innermost first and ends at
        // start: kept. Cut to 128 frames it no longer ends there, and the API would
        // read it as root first and refuse the whole item.
        let short = Self.chain([Self.frame("dyld", Self.dyld, 100), Self.frame("MetricKitProbe", Self.app, 22460), Self.frame("dyld", Self.dyld, 19484)])
        XCTAssertEqual(names(try item(Self.payload([Self.diagnostic([Self.stack([short], attributed: true)])]))), ["dyld", "MetricKitProbe", "dyld"])
        let long = Self.chain([Self.frame("dyld", Self.dyld, 100)] + (0..<200).map { Self.frame("MetricKitProbe", Self.app, $0) }
                              + [Self.frame("dyld", Self.dyld, 19484)])
        // Another thread's is left out.
        let other = try item(Self.payload([Self.diagnostic([Self.mainThread(), Self.stack([long])])]))
        XCTAssertEqual(threads(other).map { $0["attributed"] as? Bool }, [true])
        // The attributed thread's: no item, or the API would name it from another thread.
        let lost = reduce(Self.payload([Self.diagnostic([Self.stack([long], attributed: true), Self.mainThread(attributed: false)])]))
        XCTAssertEqual(lost.count, 1)
        XCTAssertNil(lost.first?.item)
        // So too an attributed thread with no frame that can be sent, or none at all.
        let bad = Self.stack([Self.chain([Self.frame("MetricKitProbe", "not-a-uuid", 1)])], attributed: true)
        XCTAssertNil(reduce(Self.payload([Self.diagnostic([bad, Self.mainThread(attributed: false)])])).first?.item)
        XCTAssertNil(reduce(Self.payload([Self.diagnostic([Self.stack([], attributed: true), Self.mainThread(attributed: false)])])).first?.item)
        // Without the app's frames after it, the API reads no order into it: kept.
        let system = Self.chain([Self.frame("dyld", Self.dyld, 100)] + (0..<200).map { Self.frame("UIKitCore", Self.uikit, $0) }
                                + [Self.frame("dyld", Self.dyld, 19484)])
        XCTAssertEqual(threads(try self.item(Self.payload([Self.diagnostic([Self.stack([system], attributed: true)])]))).count, 1)
    }

    // MARK: A crash's exception

    func testAnObjectiveCExceptionsNameClassAndFormatAndItsMessageOnlyWhenTheProjectTakesIt() throws {
        // As MetricKit writes it: the metadata's `objectiveCexceptionReason`.
        let payload = Self.payload(json: try Self.fixture("framework-shapes"))
        let crash = try XCTUnwrap(reduce(payload).first { $0.kind == .crash }?.item)
        let without = try XCTUnwrap(try sent(crash)["exception"] as? [String: Any])
        XCTAssertEqual(without["name"] as? String, "NSRangeException")
        XCTAssertEqual(without["class_name"] as? String, "NSException")
        XCTAssertEqual(without["format_string"] as? String, "*** index %lu beyond bounds [0 .. %lu]")
        XCTAssertNil(without["composed_message"], "only where the project turns exception messages on")
        XCTAssertEqual(without["termination_reason"] as? String, "Namespace SIGNAL, Code 6")
        XCTAssertEqual(without["type"] as? Int, 10)
        XCTAssertEqual(without["signal"] as? Int, 6)
        let withMessage = try XCTUnwrap(Self.reduce(payload, composed: true).first { $0.kind == .crash }?.item)
        let with = try XCTUnwrap(try sent(withMessage)["exception"] as? [String: Any])
        XCTAssertEqual(with["composed_message"] as? String, "*** index 3 beyond bounds [0 .. 2]")
        let text = String(decoding: try XCTUnwrap(Wire.encode(with)), as: UTF8.self)
        XCTAssertFalse(text.contains("arguments"), "never the format's arguments")
        XCTAssertFalse(text.contains("EXC_CRASH"), "nor the reason's own exception type")
        XCTAssertEqual(Set(with.keys), ["type", "code", "signal", "name", "class_name", "format_string", "composed_message", "termination_reason"])
        // Scrubbed, as every text.
        let reason: [String: Any] = ["exceptionName": "NSRangeException", "composedMessage": "*** index 3 beyond bounds for ana@example.com"]
        let scrubbed = try item(Self.payload([Self.diagnostic([Self.mainThread()], meta: [
            "objectiveCexceptionReason": reason, "terminationReason": "Namespace SIGNAL, Code 6 Abort trap: 6 for ana@example.com"])]), composed: true)
        let exception = try XCTUnwrap(scrubbed["exception"] as? [String: Any])
        XCTAssertEqual(exception["composed_message"] as? String, "*** index 3 beyond bounds for [redacted:email]")
        XCTAssertEqual(exception["termination_reason"] as? String, "Namespace SIGNAL, Code 6 Abort trap: 6 for [redacted:email]")
    }

    func testTheReasonIsReadByThePropertysNameAndBesideTheMetadataToo() throws {
        // MetricKit writes `objectiveCexceptionReason`; `exceptionReason`, the
        // property's name, and the crash's own level are read too, in case.
        let byName = Self.payload([Self.diagnostic([Self.mainThread()], meta: ["signal": 6, "exceptionReason": ["exceptionName": "NSGenericException"]])])
        XCTAssertEqual((try item(byName)["exception"] as? [String: Any])?["name"] as? String, "NSGenericException")
        let beside = Self.payload([Self.diagnostic([Self.mainThread()], meta: ["signal": 6],
                                                   extra: ["objectiveCexceptionReason": ["exceptionName": "NSInternalInconsistencyException"],
                                                           "terminationReason": "Watchdog"])])
        let exception = try XCTUnwrap(try item(beside)["exception"] as? [String: Any])
        XCTAssertEqual(exception["name"] as? String, "NSInternalInconsistencyException")
        XCTAssertEqual(exception["termination_reason"] as? String, "Watchdog")
        let both = Self.payload([Self.diagnostic([Self.mainThread()], meta: ["objectiveCexceptionReason": ["exceptionName": "Written"],
                                                                             "exceptionReason": ["exceptionName": "Property"]])])
        XCTAssertEqual((try item(both)["exception"] as? [String: Any])?["name"] as? String, "Written", "MetricKit's own key first")
    }

    func testExceptionFieldsOutsideTheAPIsRangesAreLeftOutAndLongTextsCut() throws {
        let meta: [String: Any] = ["exceptionType": 300, "exceptionCode": 9_007_199_254_740_993, "signal": -1, "terminationReason": "  ",
                                   "virtualMemoryRegionInfo": String(repeating: "r", count: 3000),
                                   "objectiveCexceptionReason": ["exceptionName": String(repeating: "n", count: 300), "className": 7,
                                                       "formatString": String(repeating: "f", count: 1200)]]
        let exception = try XCTUnwrap(try item(Self.payload([Self.diagnostic([Self.mainThread()], meta: meta)]))["exception"] as? [String: Any])
        XCTAssertEqual(Set(exception.keys), ["vm_region_info", "name", "format_string"])
        XCTAssertEqual((exception["vm_region_info"] as? String)?.count, 2000)
        XCTAssertEqual((exception["name"] as? String)?.count, 200)
        XCTAssertEqual((exception["format_string"] as? String)?.count, 1000)
        XCTAssertEqual(try item(Self.payload([Self.diagnostic([Self.mainThread()], meta: ["exceptionCode": -3])]))["exception"] as? [String: Int],
                       ["code": -3])
        XCTAssertNil(try item(Self.payload([Self.diagnostic([Self.mainThread()])]))["exception"], "none at all: no exception")
    }

    // MARK: The build, the time and the id

    func testAReportFromAnotherBuildTakesItsVersionAndAChannelItCanBackUp() {
        func channel(host: String, testFlight: Any?, build: String = "117") -> (String, String, String) {
            var context = Fixture.context // 2.4 (118), TestFlight
            context.channel = host
            var meta: [String: Any] = ["appVersion": "2.3", "appBuildVersion": build]
            meta["isTestFlightApp"] = testFlight
            let made = Reduction.context(meta, context)
            return (made.appVersion, made.appBuild, made.channel)
        }
        XCTAssertTrue(channel(host: "app_store", testFlight: true) == ("2.3", "117", "testflight"))
        XCTAssertTrue(channel(host: "testflight", testFlight: false) == ("2.3", "117", "unknown"), "TestFlight now, not then")
        XCTAssertTrue(channel(host: "testflight", testFlight: nil) == ("2.3", "117", "unknown"), "below iOS 17 MetricKit can't say")
        XCTAssertTrue(channel(host: "app_store", testFlight: false) == ("2.3", "117", "app_store"))
        XCTAssertTrue(channel(host: "app_store", testFlight: nil) == ("2.3", "117", "app_store"))
        XCTAssertTrue(channel(host: "debug", testFlight: false) == ("2.3", "117", "debug"))
        var same = Fixture.context
        same.channel = "app_store"
        XCTAssertEqual(Reduction.context(["appVersion": "2.4", "appBuildVersion": "118", "isTestFlightApp": true], same).channel, "app_store",
                       "the running build's own channel")
        let empty = Reduction.context(["appVersion": "", "appBuildVersion": 118, "deviceType": "", "osVersion": "iPhone OS (beta)"], Fixture.context)
        XCTAssertEqual(empty.appVersion, "2.4")
        XCTAssertEqual(empty.appBuild, "118")
        XCTAssertEqual(empty.deviceModel, "iPhone17,1")
        XCTAssertEqual(empty.osVersion, "26.6.2")
        XCTAssertEqual(Reduction.context(["osVersion": "iPadOS 18.1 (22B83)"], Fixture.context).osVersion, "18.1")
        XCTAssertEqual(Reduction.context(["appVersion": String(repeating: "9", count: 80)], Fixture.context).appVersion.count, 64)
    }

    func testTheTimeIsTheWindowsStartOnlyWhenTheWindowIsAnHourOrLess() throws {
        let begin = Self.at
        XCTAssertEqual(try item(try Self.probe("probe-fatal-error", begin: begin, end: begin.addingTimeInterval(3600)))["occurred_at"] as? String,
                       "2026-11-02T00:39:00.000Z")
        XCTAssertNil(try item(try Self.probe("probe-fatal-error", begin: begin, end: begin.addingTimeInterval(24 * 3600)))["occurred_at"],
                     "a day's window says nothing about when: arrival time stands")
        XCTAssertNil(try item(try Self.probe("probe-fatal-error", begin: begin, end: begin.addingTimeInterval(-60)))["occurred_at"])
    }

    func testTheClientIdIsTheReportsOwnSameEachTimeAndAValidUUID() throws {
        let first = reduce(try Self.probe("probe-objc-exception")).map(\.id)
        let again = reduce(try Self.probe("probe-objc-exception")).map(\.id)
        XCTAssertEqual(first, again, "handed over again, it's the same item")
        let id = try XCTUnwrap(first.first)
        XCTAssertEqual(id, id.lowercased())
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(Array(id)[14], "8", "version 8 (RFC 9562's for an id made this way), which the API's z.uuid() takes")
        XCTAssertTrue("89ab".contains(Array(id)[19]), "the RFC's variant")
        XCTAssertNotEqual(reduce(try Self.probe("probe-objc-exception", begin: Self.at.addingTimeInterval(60))).first?.id, id, "another minute")
        // Two identical crashes in one payload, or in one minute from two processes, are two items.
        let two = reduce(Self.payload([Self.diagnostic([Self.mainThread()]), Self.diagnostic([Self.mainThread()])]))
        XCTAssertEqual(Set(two.map(\.id)).count, 2)
        let pids = reduce(Self.payload([Self.diagnostic([Self.mainThread()], meta: ["pid": 1])])).first?.id
        XCTAssertNotEqual(pids, reduce(Self.payload([Self.diagnostic([Self.mainThread()], meta: ["pid": 2])])).first?.id)
        XCTAssertNotEqual(reduce(Self.payload([Self.diagnostic([Self.mainThread()])])).first?.id,
                          reduce(Self.payload([Self.diagnostic([Self.mainThread()])], kind: "hangDiagnostics")).first?.id, "a crash isn't a hang")
    }

    // MARK: Payloads that are wrong

    func testAPayloadThatIsntOneGivesNothing() {
        XCTAssertTrue(reduce(Self.payload(json: Data("not json".utf8))).isEmpty)
        XCTAssertTrue(reduce(Self.payload(json: Data("[1, 2]".utf8))).isEmpty)
        XCTAssertTrue(reduce(Self.payload(json: Data())).isEmpty)
        XCTAssertTrue(reduce(Self.payload(json: Data(#"{"crashDiagnostics": {"a": 1}}"#.utf8))).isEmpty)
        // CPU, disk write and launch diagnostics wait for the performance work.
        XCTAssertTrue(reduce(Self.payload([Self.diagnostic([Self.mainThread()])], kind: "cpuExceptionDiagnostics")).isEmpty)
        // A diagnostic that isn't an object is passed over; one without a tree has nothing to send.
        let reduced = reduce(Self.payload(["crash", ["version": "1.0.0"], Self.diagnostic([Self.mainThread()])]))
        XCTAssertEqual(reduced.map { $0.item == nil }, [true, false])
        XCTAssertTrue(reduce(Self.payload([Self.diagnostic([])])).allSatisfy { $0.item == nil })
        XCTAssertTrue(reduce(Self.payload([["callStackTree": ["callStacks": "none"]]])).allSatisfy { $0.item == nil })
    }

    func testOnlyTheReportsTheLibraryAcceptsAreRead() {
        // By kind and pid (Diagnostics' rule): the rest aren't reduced or listed.
        let payload = Self.payload([Self.diagnostic([Self.mainThread()], meta: ["pid": 7]), Self.diagnostic([Self.mainThread()], meta: ["pid": 8])])
        var asked: [Int?] = []
        let reduced = Self.reduce(payload) { kind, pid in
            asked.append(pid)
            return kind == .crash && pid == 8
        }
        XCTAssertEqual(asked, [7, 8])
        XCTAssertEqual(reduced.count, 1)
        XCTAssertTrue(Self.reduce(try! Self.hang()) { kind, _ in kind == .crash }.isEmpty)
    }

    func testATimeThatIsntOneDoesntStopIt() throws {
        let never = Date(timeIntervalSince1970: .infinity)
        let reduced = reduce(try Self.probe("probe-fatal-error", begin: never, end: never))
        XCTAssertEqual(reduced.count, 1)
        XCTAssertNil(try sent(try XCTUnwrap(reduced.first?.item))["occurred_at"])
        XCTAssertEqual(reduce(Self.payload([Self.diagnostic([Self.mainThread()])], begin: Date(timeIntervalSince1970: .nan))).count, 1)
    }

    func testAStackTooDeepForJSONIsStillRead() throws {
        // 400 frames is 800 levels: MetricKit's JSON would come out empty, and
        // JSONSerialization reads 512 at most. The dictionary has no such limit.
        let deep = Self.chain((0..<400).map { Self.frame("MetricKitProbe", Self.app, $0 * 4) } + [Self.frame("dyld", Self.dyld, 19484)])
        let diagnostic = Self.diagnostic([Self.stack([deep], attributed: true), Self.mainThread(attributed: false)])
        let root: [String: Any] = ["crashDiagnostics": [diagnostic]]
        XCTAssertFalse(JSONSerialization.isValidJSONObject(root), "too deep to write as JSON")
        let payload = DiagnosticPayload(begin: Self.at, end: Self.at) { root }
        let reduced = reduce(payload)
        let item = try sent(try XCTUnwrap(reduced.first?.item))
        XCTAssertEqual(frames(threads(item)[0]).count, DiagnosticLimits.frames)
        XCTAssertEqual(frames(threads(item)[0]).prefix(3).map { $0["offset"] as? Int }, [0, 4, 8], "the innermost frames")
        XCTAssertEqual(names(item, thread: 1), ["MetricKitProbe", "UIKitCore", "dyld"], "the other threads whole")
        // Its id is the same each time.
        XCTAssertEqual(reduce(payload).first?.id, reduced.first?.id)
        XCTAssertNotEqual(reduce(DiagnosticPayload(begin: Self.at.addingTimeInterval(60), end: Self.at) { root }).first?.id, reduced.first?.id)
    }

    func testTwoDeepCrashesInOneMinuteWithNoPidAreTwoItems() throws {
        // iOS 16 gives no pid: two stack overflows in one minute, from two
        // launches, differ only in where their binaries were loaded. The id
        // hashes the threads as sent, so the second isn't taken for the first.
        func overflow(slide: Int) -> DiagnosticPayload {
            let deep = Self.chain((0..<400).map { _ in Self.frame("MetricKitProbe", Self.app, 64, address: 4_306_534_464 + slide) }
                                  + [Self.frame("dyld", Self.dyld, 19484, address: 6_491_823_132 + slide)])
            let root: [String: Any] = ["crashDiagnostics": [Self.diagnostic([Self.stack([deep], attributed: true)])]]
            return DiagnosticPayload(begin: Self.at, end: Self.at) { root }
        }
        let first = try XCTUnwrap(reduce(overflow(slide: 0)).first?.id)
        XCTAssertEqual(reduce(overflow(slide: 0)).first?.id, first, "the same report, the same id")
        XCTAssertNotEqual(reduce(overflow(slide: 16384)).first?.id, first)
    }

    func testStep0sCrashesReduceAsKeroseensAPIReducedThem() throws {
        // api-probe-crashes.json is keroseen's own reduction of the same four
        // reports (its packages/api/src/__tests__/fixtures/diagnostics/probe-crashes.json).
        let api = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.fixture("api-probe-crashes")) as? [String: Any])
        let expected = try XCTUnwrap(api["items"] as? [[String: Any]])
        for (i, (name, _, _, _, _, _)) in Self.probes.enumerated() {
            let item = try sent(try XCTUnwrap(reduce(try Self.probe(name)).first?.item))
            XCTAssertEqual(item["threads"] as? NSArray, expected[i]["threads"] as? NSArray, name)
            XCTAssertEqual(item["images"] as? NSDictionary, expected[i]["images"] as? NSDictionary, name)
            XCTAssertEqual(item["app_images"] as? [String], expected[i]["app_images"] as? [String], name)
            var exception = try XCTUnwrap(item["exception"] as? [String: Any])
            var theirs = try XCTUnwrap(expected[i]["exception"] as? [String: Any])
            // The memory region: scrubbed here, so trimmed at its ends.
            XCTAssertEqual((exception.removeValue(forKey: "vm_region_info") as? String) ?? "",
                           ((theirs.removeValue(forKey: "vm_region_info") as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines), name)
            XCTAssertEqual(exception as NSDictionary, theirs as NSDictionary, name)
        }
    }

}
