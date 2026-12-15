import XCTest
@testable import KeroseenDiagnostics

/// The library as an app drives it, against a fake core and a fake API:
/// `record()` and what it captures, its limits, the switches from the
/// project's settings (off deletes what was queued), the app's consent, a
/// refused key, the queue on disk, and each answer of the API.
final class DiagnosticsTests: XCTestCase {
    private var folders: [URL] = []
    /// Where this test's libraries keep the app's answer: one device's.
    private var answer: URL!
    /// This test's API: only its own libraries' posts reach it (FakeAPI).
    private var api: FakeAPI!
    /// The libraries this test made, to finish their posts in `tearDown`.
    private var made: [Diagnostics] = []

    override func setUp() {
        super.setUp()
        answer = Fixture.folder(name).appendingPathComponent("allowed")
        folders.append(answer.deletingLastPathComponent())
        api = FakeAPI()
    }

    /// Nothing of this test's goes on into the next: its libraries' posts in
    /// flight are answered first, and anything later of theirs (a send on a
    /// timer) reaches only this test's closed API, which keeps nothing.
    override func tearDown() {
        for d in made { wait("a post of this test's to be answered", timeout: 30) { d.queue.sync { !d.inFlight } } }
        api.close()
        for file in [answer] + made.map(\.marksFile) { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file!.path) }
        made = [] // a test case lives as long as the run: its libraries mustn't
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        super.tearDown()
    }

    /// A library of its own, on a folder of its own unless `folder` is another
    /// one's (its next launch).
    private func make(_ view: HostView? = Fixture.view(), requireConsent: Bool = false, folder: URL? = nil,
                      source: DiagnosticSource? = nil, subscribes: Bool = true) -> (Diagnostics, FakeCore) {
        let core = FakeCore(view)
        let folder = folder ?? Fixture.folder(name)
        folders.append(folder)
        let diagnostics = Diagnostics(folder: folder, answer: answer, host: core.host, configuration: api.configuration())
        made.append(diagnostics)
        diagnostics.gather = 0.05
        // Never MetricKit's own subscriber here (MetricKitSourceTests has it).
        diagnostics.makeSource = source.map { source in { source } }
        diagnostics.subscribes = subscribes
        diagnostics.start(requireConsent: requireConsent)
        diagnostics.queue.sync {} // start
        diagnostics.queue.sync {} // the first view, applied
        return (diagnostics, core)
    }

    private func files(_ d: Diagnostics) -> [String] { d.queue.sync { d.files().map(\.name) } }

    /// What's on disk, decoded.
    private func queued(_ d: Diagnostics) -> [[String: Any]] {
        files(d).compactMap { name in
            (try? Data(contentsOf: d.folder.appendingPathComponent(name))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
    }

    private func record(_ d: Diagnostics, _ error: Error = TestError(), context: String? = "Checkout", at date: Date = Date(), from: UInt = 0x1000) {
        d.record(Recorded(domain: (error as NSError).domain, code: (error as NSError).code, description: error.localizedDescription, context: context,
                          addresses: [from] + Thread.callStackReturnAddresses.map(\.uintValue), at: date))
    }

    private func posts() -> [FakeAPI.Seen] { api.seen }

    // MARK: record()

    @inline(never)
    private func recordFromHere() {
        KeroseenDiagnostics.record(TestError(), context: "Checkout")
    }

    func testRecordSendsTheErrorItsContextTheNamedScreenAndThisStack() throws {
        let (d, core) = make()
        core.screen = "Checkout › Payment"
        let saved = Diagnostics.shared
        Diagnostics.shared = d
        defer { Diagnostics.shared = saved }
        recordFromHere()

        wait("the post") { posts().count == 1 }
        let post = try XCTUnwrap(posts().first)
        XCTAssertEqual(post.request.url?.absoluteString, "https://api.test.keroseen/base/api/app/diagnostics")
        XCTAssertEqual(post.request.httpMethod, "POST")
        XCTAssertEqual(post.header("X-Keroseen-Key"), "kp_test")
        XCTAssertEqual(post.header("X-Keroseen-Bundle-Id"), "com.acme.shop")
        XCTAssertEqual(post.header("X-Keroseen-SDK"), "ios/0.1.0")
        XCTAssertEqual(post.header("Content-Type"), "application/json")
        XCTAssertNil(post.header("Idempotency-Key"), "each item has its client_id instead")
        XCTAssertEqual(post.items.count, 1)
        let item = try XCTUnwrap(post.items.first)
        XCTAssertEqual(item["kind"] as? String, "handled")
        XCTAssertNotNil(UUID(uuidString: item["client_id"] as? String ?? ""))
        XCTAssertEqual(item["client_id"] as? String, (item["client_id"] as? String)?.lowercased())
        XCTAssertEqual(item["screen"] as? String, "Checkout › Payment")
        let error = try XCTUnwrap(item["error"] as? [String: Any])
        XCTAssertEqual(error["domain"] as? String, "Acme.CheckoutError")
        XCTAssertEqual(error["code"] as? Int, 7)
        XCTAssertEqual(error["context"] as? String, "Checkout")
        XCTAssertEqual(error["description"] as? String, "Card declined for [redacted:email] at https://pay.acme.test/charge",
                       "scrubbed: no email, no query string or fragment")
        XCTAssertFalse(String(decoding: post.body, as: UTF8.self).contains("never sent"), "never userInfo")
        XCTAssertNotNil((item["app_context"] as? [String: Any])?["app_version"])
        let occurred = try XCTUnwrap(item["occurred_at"] as? String)
        XCTAssertTrue(occurred.hasSuffix("Z") && occurred.contains("."), occurred)
        XCTAssertLessThan(abs(try XCTUnwrap(ISO8601DateFormatter.withMilliseconds.date(from: occurred)).timeIntervalSinceNow), 30)

        // The first frame is the caller of record(), not record() itself.
        let threads = try XCTUnwrap(item["threads"] as? [[String: Any]])
        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads.first?["attributed"] as? Bool, true)
        let first = try XCTUnwrap((threads.first?["frames"] as? [[String: Any]])?.first?["address"] as? UInt64)
        var info = Dl_info()
        XCTAssertNotEqual(dladdr(UnsafeRawPointer(bitPattern: UInt(first) - 1), &info), 0)
        let symbol = info.dli_sname.map { String(cString: $0) } ?? ""
        XCTAssertTrue(symbol.contains("recordFromHere"), "the first frame is the app's call, in \(symbol)")
        let images = try XCTUnwrap(item["images"] as? [String: String])
        XCTAssertFalse((item["app_images"] as? [String] ?? []).isEmpty)
        for frame in threads.first?["frames"] as? [[String: Any]] ?? [] { XCTAssertNotNil(images[frame["image"] as? String ?? ""]) }
        wait("the sent item to be deleted") { files(d).isEmpty }
    }

    func testRecordFromAnotherThreadReadsTheScreenOnTheMainOne() throws {
        let (d, core) = make()
        core.screen = "Account"
        let done = expectation(description: "recorded")
        DispatchQueue.global().async {
            self.record(d)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        wait("the post") { posts().count == 1 }
        XCTAssertEqual(posts().first?.items.first?["screen"] as? String, "Account")
    }

    func testRecordsFromAnotherThreadReachTheMainThreadOnlyIfTheyreKept() {
        let (off, offCore) = make(Fixture.view(switches: Diagnostics.Switch.crashes))
        api.reset(fallback: FakeAPI.hold)
        let group = DispatchGroup()
        for i in 0..<100 {
            DispatchQueue.global().async(group: group) { self.record(off, context: "Row \(i)") }
        }
        group.wait()
        drain(off) // every record has been decided on the library's queue
        XCTAssertEqual(off.queue.sync { off.recordedThisLaunch }, 0)
        XCTAssertEqual(offCore.screenReads, 0, "handled errors off: nothing is put on the main thread")

        let (on, onCore) = make()
        for i in 0..<100 {
            DispatchQueue.global().async(group: group) { self.record(on, context: "Row \(i % 30)") }
        }
        group.wait()
        drain(on)
        XCTAssertEqual(on.queue.sync { on.recordedThisLaunch }, 20, "20 admitted on the library's queue; the rest, there too, never reach main")
        wait("the kept ones' screens and files") { onCore.screenReads == 20 && files(on).count == 20 }
        XCTAssertEqual(onCore.screenReads, 20, "only the 20 kept read the screen")
    }

    func testNoScreenAndNothingToSayLeaveTheirKeysOut() throws {
        let (d, _) = make()
        d.record(Recorded(domain: "", code: 1 << 60, description: "  ", context: "  ", addresses: Thread.callStackReturnAddresses.map(\.uintValue), at: Date()))
        wait("the post") { posts().count == 1 }
        let item = try XCTUnwrap(posts().first?.items.first)
        XCTAssertNil(item["screen"])
        let error = try XCTUnwrap(item["error"] as? [String: Any])
        XCTAssertEqual(error["domain"] as? String, "unknown", "the API needs a domain")
        XCTAssertEqual(error["code"] as? Int, (1 << 53) - 1, "a code JavaScript can hold")
        XCTAssertNil(error["description"])
        XCTAssertNil(error["context"])
    }

    func testAStackWithNoFramesKeepsNothing() {
        let (d, _) = make()
        d.record(Recorded(domain: "D", code: 1, description: "x", context: nil, addresses: [1, 2], at: Date()))
        drain(d)
        XCTAssertTrue(files(d).isEmpty)
    }

    // MARK: Limits

    func testTwentyALaunchAndARepeatWithinAMinuteIsntKept() {
        let (d, _) = make(Fixture.view(switches: Fixture.all))
        api.reset(fallback: FakeAPI.hold) // keep them on disk
        let now = Date()
        record(d, at: now)
        record(d, at: now.addingTimeInterval(30)) // the same error, from the same place
        drain(d)
        XCTAssertEqual(files(d).count, 1, "a repeat within a minute isn't kept")
        record(d, context: "Payment", at: now.addingTimeInterval(31))
        record(d, at: now.addingTimeInterval(61)) // over a minute on
        drain(d)
        XCTAssertEqual(files(d).count, 3)
        for i in 0..<30 { record(d, context: "Step \(i)", at: now.addingTimeInterval(62)) }
        drain(d)
        XCTAssertEqual(d.queue.sync { d.recordedThisLaunch }, 20)
        XCTAssertEqual(files(d).count, 20, "20 a launch")
    }

    func testFiftyFilesAtMostAndNoneOverSevenDays() throws {
        let (d, _) = make()
        api.reset(fallback: FakeAPI.hold)
        let start = Date()
        for i in 0..<20 { record(d, context: "A \(i)", at: start.addingTimeInterval(Double(i))) }
        drain(d)
        let fresh = d.queue.sync { d.files() }
        XCTAssertEqual(fresh.count, 20)
        XCTAssertEqual(fresh.map(\.name), fresh.map(\.name).sorted(), "oldest first")
        // Two more launches' worth: the oldest go past 50.
        for launch in 0..<2 {
            let (next, _) = make(folder: d.folder)
            for i in 0..<20 { record(next, context: "B\(launch) \(i)", at: start.addingTimeInterval(100 + Double(launch * 20 + i))) }
            drain(next)
        }
        XCTAssertEqual(d.queue.sync { d.files() }.count, 50)
        XCTAssertFalse(d.queue.sync { d.files() }.map(\.name).contains(fresh[0].name), "the oldest went")
        // Seven days on, everything waiting is over age.
        XCTAssertTrue(d.queue.sync { d.files(now: start.addingTimeInterval(Diagnostics.maxAge + 200)) }.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: d.folder.path).isEmpty, "and deleted")
        // A file that isn't the library's goes too.
        try Data("x".utf8).write(to: d.folder.appendingPathComponent("stray.json"))
        XCTAssertTrue(d.queue.sync { d.files() }.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.folder.appendingPathComponent("stray.json").path))
    }

    // MARK: The project's switches

    func testOffKeepsNothingAndDeletesWhatWasQueued() {
        let (d, core) = make()
        api.reset(fallback: FakeAPI.hold)
        record(d)
        answered(d) // its post went, and the 503 kept it
        XCTAssertEqual(files(d).count, 1)
        XCTAssertEqual(posts().map(\.items.count), [1])
        // The project turns handled errors off (crashes still on).
        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes))
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "what was queued goes")
        record(d, context: "After")
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "and nothing new is kept")
        XCTAssertEqual(d.on & Diagnostics.Switch.handledErrors, 0, "nor sent: handled errors are off")
        XCTAssertEqual(posts().count, 1, "nothing more was sent")
    }

    func testAPausedProjectDeletesWhatWasQueuedAndSendsNothing() {
        let (d, core) = make()
        api.reset(fallback: FakeAPI.hold)
        record(d)
        answered(d) // its post went, and the 503 kept it
        XCTAssertEqual(files(d).count, 1)
        // Paused: core's settings are quiet, not refused, every switch off.
        core.apply(Fixture.view(switches: 0))
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "what was queued goes")
        record(d, context: "While paused")
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "and nothing new is kept")
        XCTAssertEqual(d.on, 0, "nor sent")
        XCTAssertEqual(posts().count, 1, "nothing more was sent")
    }

    func testARefusedKeyKeepsWhatWasQueuedAndSendsItOnceAccepted() {
        let (d, core) = make()
        api.reset(fallback: FakeAPI.hold)
        record(d)
        answered(d) // nothing in flight when the next launch starts
        // A report's 401 sent core quiet: refused, not paused.
        core.apply(Fixture.view(switches: 0, refused: true))
        drain(d)
        XCTAssertEqual(files(d).count, 1, "kept for when the API accepts the key")
        record(d, context: "While refused")
        drain(d)
        XCTAssertEqual(files(d).count, 1, "nothing new is kept")
        // The next launch is accepted.
        api.reset()
        let (next, _) = make(folder: d.folder)
        wait("the kept item to be sent") { posts().count == 1 }
        XCTAssertEqual(posts().first?.items.first.flatMap { ($0["error"] as? [String: Any])?["context"] as? String }, "Checkout")
        wait("then deleted") { files(next).isEmpty }
    }

    func testErrorsBeforeCoreIsReadyWaitInMemoryForItsSwitches() {
        let (d, core) = make(nil)
        api.reset(fallback: FakeAPI.hold)
        record(d)
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "nothing on disk before the switches are known")
        core.apply(nil) // still not ready
        drain(d)
        core.apply(Fixture.view())
        drain(d)
        XCTAssertEqual(files(d).count, 1, "kept once the project says handled errors are on")

        let (off, offCore) = make(nil)
        record(off, context: "Elsewhere")
        drain(off)
        offCore.apply(Fixture.view(switches: Diagnostics.Switch.crashes))
        drain(off)
        XCTAssertTrue(files(off).isEmpty, "an off project drops what waited in memory")
    }

    // MARK: The app's consent

    func testRequireConsentRecordsNothingUntilAllowedAndTheAnswerIsRemembered() {
        let (d, _) = make(requireConsent: true)
        record(d)
        drain(d)
        XCTAssertTrue(files(d).isEmpty)
        XCTAssertEqual(d.on, 0, "nothing can be sent")
        XCTAssertTrue(posts().isEmpty)
        d.setAllowed(true)
        drain(d)
        XCTAssertEqual(try? String(contentsOf: answer, encoding: .utf8), "1")
        record(d, context: "Allowed")
        wait("the post") { posts().count == 1 }

        // The next launch remembers it.
        let (next, _) = make(requireConsent: true)
        record(next, context: "Next launch")
        wait("the next launch's post") { posts().count == 2 }
    }

    func testNotAllowedDeletesWhatWasQueuedAndSendsNothing() {
        let (d, _) = make()
        api.reset(fallback: FakeAPI.hold)
        record(d)
        drain(d)
        XCTAssertEqual(files(d).count, 1)
        d.setAllowed(false)
        drain(d)
        XCTAssertTrue(files(d).isEmpty)
        record(d, context: "After")
        drain(d)
        XCTAssertTrue(files(d).isEmpty)
        XCTAssertEqual(d.on, 0)
        d.setAllowed(true)
        drain(d)
        XCTAssertEqual(d.on, Diagnostics.Switch.handledErrors)
    }

    func testARefusedKeyWithoutConsentDeletesWhatAnEarlierLaunchQueued() {
        let (d, _) = make()
        api.reset(fallback: FakeAPI.hold)
        record(d)
        drain(d)
        XCTAssertEqual(files(d).count, 1)
        // An update asks for consent first; this launch's key is refused.
        let (next, _) = make(Fixture.view(switches: 0, refused: true), requireConsent: true, folder: d.folder)
        drain(next)
        XCTAssertTrue(files(next).isEmpty, "no consent: nothing is kept, even for a refused key")
    }

    func testTheFolderIsExcludedFromBackups() throws {
        let (d, _) = make()
        api.reset(fallback: FakeAPI.hold)
        record(d)
        drain(d)
        XCTAssertEqual(try d.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testNotAllowedBeforeCoreIsReadyDropsWhatWaited() {
        let (d, core) = make(nil)
        record(d)
        drain(d)
        d.setAllowed(false)
        core.apply(Fixture.view())
        drain(d)
        XCTAssertTrue(files(d).isEmpty)
    }

    func testRecordBeforeStartAndStartTwiceDoNothing() {
        let core = FakeCore(Fixture.view())
        let folder = Fixture.folder(name)
        folders.append(folder)
        let d = Diagnostics(folder: folder, answer: answer, host: core.host, configuration: api.configuration())
        made.append(d)
        record(d)
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "not started")
        d.start(requireConsent: true)
        d.start(requireConsent: false)
        record(d)
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "consent is still required")
    }

    func testConsentIsRequiredIfAnyStartAsksForIt() {
        let (d, _) = make(requireConsent: false)
        api.reset(fallback: FakeAPI.hold)
        record(d)
        drain(d)
        XCTAssertEqual(files(d).count, 1)
        d.start(requireConsent: true) // another caller's
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "no one has agreed: what was waiting goes")
        XCTAssertEqual(d.on, 0)
        d.setAllowed(true)
        drain(d)
        XCTAssertEqual(d.on, Diagnostics.Switch.handledErrors)
    }

    /// The same before core is ready: an error recorded while no consent was
    /// required doesn't wait in memory for a yes given later.
    func testConsentRequiredBeforeCoreIsReadyDropsWhatWaitsInMemory() throws {
        let (d, core) = make(nil, requireConsent: false)
        record(d, context: "BeforeConsentWasRequired")
        drain(d)
        d.start(requireConsent: true) // another caller's
        d.setAllowed(true)
        core.apply(Fixture.view())
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "dropped when consent became required")
        XCTAssertTrue(posts().isEmpty)
        record(d, context: "Agreed")
        wait("the post") { posts().count == 1 }
        let error = try XCTUnwrap(posts().first?.items.first?["error"] as? [String: Any])
        XCTAssertEqual(error["context"] as? String, "Agreed")
    }

    // MARK: An answer that can't be read yet

    private func lockAnswer(_ locked: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: locked ? 0 : 0o600], ofItemAtPath: answer.path)
        if locked { XCTAssertThrowsError(try Data(contentsOf: answer)) }
    }

    /// The file has no protection class, so a launch before the device's
    /// first unlock reads it (a device check: RELEASING.md). If it can't be
    /// read all the same (here, permission to read it is taken away), a kept
    /// "no" isn't taken for none: nothing is collected, and nothing that was
    /// kept is touched, until it can be.
    func testAKeptNoThatCantBeReadIsntTakenForNone() throws {
        let source = FakeSource()
        let (first, _) = make(Fixture.view(switches: Fixture.all), source: FakeSource())
        first.setAllowed(false)
        drain(first)
        XCTAssertEqual(try String(contentsOf: answer, encoding: .utf8), "0")
        // The case this is for: no consent is required, so no answer would be a yes.
        try lockAnswer(true)
        let (d, core) = make(Fixture.view(switches: Fixture.all), source: source)
        record(d)
        drain(d)
        XCTAssertEqual(d.on, 0)
        XCTAssertEqual(source.starts, 0)
        XCTAssertNil(since)
        XCTAssertTrue(files(d).isEmpty)
        XCTAssertTrue(posts().isEmpty)

        // Readable again: it's read at core's next settings, and it's still no.
        try lockAnswer(false)
        core.apply(Fixture.view(switches: Fixture.all))
        record(d)
        drain(d)
        XCTAssertEqual(d.on, 0)
        XCTAssertEqual(source.starts, 0)
        XCTAssertTrue(files(d).isEmpty)
        XCTAssertTrue(posts().isEmpty)
    }

    func testAKeptYesThatCantBeReadWaitsAndLosesNothing() throws {
        api.reset(fallback: FakeAPI.hold)
        let (first, _) = make(Fixture.view(switches: Fixture.all), requireConsent: true, source: FakeSource())
        first.setAllowed(true)
        record(first)
        drain(first)
        answered(first)
        let kept = files(first), started = try XCTUnwrap(since)
        XCTAssertEqual(kept.count, 1)
        let posted = posts().count

        try lockAnswer(true)
        let source = FakeSource()
        let (d, core) = make(Fixture.view(switches: Fixture.all), requireConsent: true, folder: first.folder, source: source)
        record(d, context: "Locked")
        drain(d)
        XCTAssertEqual(d.on, 0)
        XCTAssertEqual(source.starts, 0)
        XCTAssertEqual(files(d), kept, "what was queued stays, and nothing joins it")
        XCTAssertEqual(since, started, "collecting since then, still")
        XCTAssertEqual(posts().count, posted)

        try lockAnswer(false)
        api.reset()
        core.apply(Fixture.view(switches: Fixture.all))
        drain(d)
        XCTAssertEqual(source.starts, 1)
        wait("what was queued") { posts().count == 1 }
        XCTAssertEqual(posts().first?.items.count, 1)
    }

    func testTheAppsAnswerNowIsEnoughWhenTheKeptOneCantBeRead() throws {
        let (first, _) = make()
        first.setAllowed(true)
        drain(first)
        try lockAnswer(true)
        let (d, _) = make(requireConsent: true)
        XCTAssertEqual(d.on, 0)
        d.setAllowed(true)
        drain(d)
        XCTAssertEqual(d.on, Diagnostics.Switch.handledErrors)
        d.setAllowed(false)
        drain(d)
        XCTAssertEqual(d.on, 0)
        try lockAnswer(false) // replacing a file keeps its permissions
        XCTAssertEqual(try String(contentsOf: answer, encoding: .utf8), "0", "and kept in place of it")
    }

    func testAnAnswerThatIsntOneIsNo() throws {
        try FileManager.default.createDirectory(at: answer.deletingLastPathComponent(), withIntermediateDirectories: true)
        for text in ["", "yes", "\u{FF}"] {
            try Data(text.utf8).write(to: answer)
            let (d, _) = make()
            XCTAssertEqual(d.on, 0, text)
        }
    }

    /// Beside the SDK's folder: backups leave that out, and the answer has to
    /// outlast a restore, as a preference would.
    func testTheAnswerIsKeptWhereBackupsKeepIt() {
        let answer = Diagnostics.standardAnswer(), folder = Diagnostics.standardFolder()
        XCTAssertEqual(answer.lastPathComponent, "io.keroseen.diagnostics.allowed")
        XCTAssertFalse(answer.path.hasPrefix(folder.deletingLastPathComponent().path + "/"))
        XCTAssertTrue(folder.path.hasPrefix(answer.deletingLastPathComponent().path + "/"))
    }

    // MARK: Marks that can't be read yet

    private func lockMarks(_ d: Diagnostics, _ locked: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: locked ? 0 : 0o600], ofItemAtPath: d.marksFile.path)
        if locked { XCTAssertThrowsError(try Data(contentsOf: d.marksFile)) }
    }

    /// The marks for MetricKit's reports have no protection class either, so
    /// a launch before the device's first unlock reads them (a device check:
    /// RELEASING.md). If they can't be read all the same, "collecting since"
    /// isn't made again from now, which would refuse every report from before
    /// it: nothing is collected, sent or touched until they can be read, at
    /// core's next view (or the foreground: DiagnosticsEngineTests).
    func testMarksThatCantBeReadArentStartedAgainAndNothingIsCollectedMeanwhile() throws {
        api.reset(fallback: FakeAPI.hold)
        let (first, _) = make(Fixture.view(switches: Fixture.all), source: FakeSource())
        record(first)
        drain(first)
        answered(first)
        let kept = files(first), started = try XCTUnwrap(since)
        XCTAssertEqual(kept.count, 1)
        let posted = posts().count

        // A crash in this launch, handed over at the next, launched before the first unlock.
        let crashed = Date()
        try lockMarks(first, true)
        let source = FakeSource()
        let (d, core) = make(Fixture.view(switches: Fixture.all), folder: first.folder, source: source)
        record(d, context: "Locked")
        drain(d)
        XCTAssertEqual(d.on, 0)
        XCTAssertEqual(source.starts, 0, "MetricKit isn't subscribed to")
        XCTAssertEqual(files(d), kept, "what was queued stays, and nothing joins it")
        XCTAssertEqual(posts().count, posted, "nor is it sent")
        try lockMarks(d, false)
        XCTAssertEqual(since, started, "not made again from now")

        core.apply(Fixture.view(switches: Fixture.all))
        drain(d)
        XCTAssertEqual(source.starts, 1)
        XCTAssertEqual(since, started, "collecting since then, still")
        XCTAssertEqual(pids, [String(pid)])
        source.deliver?(try crash(at: crashed))
        drain(d)
        XCTAssertEqual(queued(d).map { $0["kind"] as? String }, ["handled", "crash"], "the crash from before is kept")
    }

    func testTheAppsNoDeletesWhatsQueuedWhileTheMarksCantBeRead() throws {
        api.reset(fallback: FakeAPI.hold)
        let (first, _) = make()
        record(first)
        drain(first)
        answered(first)
        XCTAssertEqual(files(first).count, 1)
        try mark(Diagnostics.seenKey, [String](), in: first.folder)
        try lockMarks(first, true)
        let (d, _) = make(folder: first.folder)
        XCTAssertEqual(d.on, 0)
        XCTAssertEqual(files(d).count, 1, "kept while the marks can't be read")
        d.setAllowed(false)
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "the app's no wins")
    }

    /// A "no" while the marks can't be read, then a "yes" before they can:
    /// once they're read, collecting begins again from then, so a crash from
    /// before the "no" (which the old mark would let through) isn't kept.
    func testANoWhileTheMarksCantBeReadEndsCollectingSinceOnceTheyAre() throws {
        api.reset(fallback: FakeAPI.hold)
        let (first, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), source: FakeSource())
        let started = try XCTUnwrap(since)
        try lockMarks(first, true)
        let source = FakeSource()
        let (d, core) = make(Fixture.view(switches: Diagnostics.Switch.crashes), folder: first.folder, source: source)
        d.setAllowed(false)
        drain(d)
        let saidNo = Date().timeIntervalSince1970
        d.setAllowed(true)
        drain(d)
        XCTAssertEqual(source.starts, 0)
        try lockMarks(d, false)
        XCTAssertEqual(since, started, "untouched while they couldn't be read")

        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes))
        drain(d)
        XCTAssertEqual(source.starts, 1)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(since), saidNo, "collecting since the yes, not from before the no")
        XCTAssertEqual(pids, [String(pid)])
        source.deliver?(crash(pid: nil, at: started))
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "a crash from before the no isn't kept")
    }

    /// JSON can't hold an infinite number, which JSONSerialization reads from
    /// `-1e999` and would raise an exception writing back: such marks aren't
    /// written (debug builds say so), and the app goes on.
    /// The "no" ends "collecting since" once: the next view keeps the new one.
    func testANoWhileTheMarksCantBeReadEndsCollectingSinceOnlyOnce() throws {
        api.reset(fallback: FakeAPI.hold)
        let (first, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), source: FakeSource())
        try lockMarks(first, true)
        let (d, core) = make(Fixture.view(switches: Diagnostics.Switch.crashes), folder: first.folder, source: FakeSource())
        d.setAllowed(false)
        d.setAllowed(true)
        drain(d)
        try lockMarks(d, false)
        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes))
        drain(d)
        let again = try XCTUnwrap(since)
        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes))
        drain(d)
        XCTAssertEqual(since, again, "a later pass keeps it")
        XCTAssertEqual(pids, [String(pid)])
    }

    func testMarksJSONCantHoldArentWrittenBack() throws {
        let folder = Fixture.folder(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = #"{"since.crash":-1e999}"#
        try Data(text.utf8).write(to: folder.appendingPathComponent(".marks"))
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), folder: folder, source: FakeSource())
        XCTAssertEqual(d.on, Diagnostics.Switch.crashes)
        XCTAssertEqual(try String(contentsOf: d.marksFile, encoding: .utf8), text, "not written")
    }

    func testMarksThatArentAnObjectStartAgain() throws {
        for text in ["", "[1]", "{", "null"] {
            let folder = Fixture.folder(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: folder.appendingPathComponent(".marks"))
            let before = Date().timeIntervalSince1970
            let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), folder: folder, source: FakeSource())
            XCTAssertEqual(d.on, Diagnostics.Switch.crashes, text)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(since, text), before, text)
        }
    }

    /// In the library's folder, which backups leave out (MetricKit's reports
    /// are the device's), and not an item to send or delete.
    func testTheMarksAreInTheLibrarysFolderAndArentAnItem() {
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), source: FakeSource())
        XCTAssertEqual(d.marksFile, d.folder.appendingPathComponent(".marks"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: d.marksFile.path))
        XCTAssertTrue(files(d).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: d.marksFile.path), "listing the queue leaves it")
        XCTAssertEqual(Diagnostics().marksFile, Diagnostics.standardFolder().appendingPathComponent(".marks"))
    }

    /// A Simulator has no data protection, so only the source can hold that
    /// the answer and the marks are written with no protection class, which
    /// a launch before the device's first unlock needs (RELEASING.md has the
    /// device check).
    func testTheAnswerAndTheMarksAreWrittenWithNoProtectionClass() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/KeroseenDiagnostics/Diagnostics.swift"), encoding: .utf8)
        let writes = source.components(separatedBy: "\n").filter { $0.contains(".write(to: answer") || $0.contains(".write(to: marksFile") }
        XCTAssertEqual(writes.count, 2, "the answer's write and the marks' write")
        for line in writes { XCTAssertTrue(line.contains("options: [.atomic, .noFileProtection]"), line) }
    }

    // MARK: Sending and the answers

    func testTenItemsAPostAndTheRestInTheNext() {
        let (d, _) = make()
        api.reset(fallback: FakeAPI.hold)
        for i in 0..<12 { record(d, context: "E\(i)") }
        drain(d)
        XCTAssertEqual(files(d).count, 12)
        answered(d) // its post went and was kept: nothing in flight when the next launch starts
        api.reset()
        let (next, _) = make(folder: d.folder)
        wait("two posts") { posts().count == 2 }
        XCTAssertEqual(posts().map(\.items.count), [10, 2])
        wait("all deleted") { files(next).isEmpty }
    }

    func testAPostKeepsUnder256KB() throws {
        let (d, _) = make()
        api.reset(fallback: FakeAPI.hold)
        drain(d)
        // Items of 100 KB each (a crash with many long names, step 7's size).
        let folder = d.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<3 {
            var item = Wire.item(clientId: UUID().uuidString.lowercased(), kind: .handled, context: Fixture.context, occurredAt: nil,
                                 images: ["229b9090-251a-38e3-998f-b2d5ac07e9e4": "App"], appImages: ["App"],
                                 threads: [Wire.thread(attributed: true, frames: [Wire.frame(image: "229b9090-251a-38e3-998f-b2d5ac07e9e4", offset: 1, address: 2)])],
                                 fields: ["error": Wire.error(domain: "D", code: 1, description: nil, context: nil)])
            item["screen"] = String(repeating: "x", count: 100 * 1024)
            try XCTUnwrap(Wire.encode(item)).write(to: folder.appendingPathComponent("\(Int64(Date().timeIntervalSince1970 * 1000) + Int64(i))-handled-\(UUID().uuidString)"))
        }
        api.reset()
        let (next, _) = make(folder: folder)
        wait("two posts") { posts().count == 2 }
        XCTAssertEqual(posts().map(\.items.count), [2, 1])
        XCTAssertTrue(posts().allSatisfy { $0.body.count <= 256 * 1024 })
        wait("all sent") { files(next).isEmpty }
    }

    func testA202DeletesWhatItTookAndWhatItDropped() {
        let (d, _) = make()
        api.reset(.status(202, #"{"accepted":[],"dropped":[{"index":0,"client_id":null,"reason":"invalid","issues":[{"path":"x","message":"y"}]}]}"#))
        record(d)
        wait("the post") { posts().count == 1 }
        wait("deleted, though dropped: it would be refused again") { files(d).isEmpty }
    }

    func testRefusalsThatWouldComeAgainDeleteTheItems() {
        for status in [400, 403, 404, 415] {
            let (d, _) = make()
            api.reset(.status(status, #"{"error":"no","code":"invalid_diagnostic"}"#))
            record(d, context: "\(status)")
            wait("the post") { posts().count == 1 }
            wait("deleted after a \(status)") { files(d).isEmpty }
            answered(d)
            XCTAssertEqual(posts().count, 1, "not sent again: nothing is left to send")
        }
    }

    func testA401KeepsTheItemsAndSendsCoreQuiet() {
        let (d, core) = make()
        api.reset(.status(401, #"{"error":"Unknown project key","code":"app_key_invalid"}"#))
        record(d)
        wait("the post") { posts().count == 1 }
        wait("core told") { core.refusals == 1 }
        XCTAssertEqual(files(d).count, 1, "kept, for 7 days")
        record(d, context: "After the 401")
        drain(d)
        XCTAssertEqual(files(d).count, 1, "nor kept")
        XCTAssertEqual(d.on, 0, "nothing more is sent while refused")
        XCTAssertEqual(posts().count, 1)
        // Core's next settings (it went quiet, refused) keep it so; a later accepted
        // view lets it go.
        core.apply(Fixture.view(switches: 0, refused: true))
        drain(d)
        XCTAssertEqual(files(d).count, 1)
        core.apply(Fixture.view())
        wait("sent once accepted") { posts().count == 2 }
    }

    func testA413SendsOnlyTheAttributedThreadOnceThenGivesUp() throws {
        let (d, core) = make()
        api.reset(.status(413, #"{"error":"too large","code":"upload_too_large"}"#), .status(413))
        let folder = d.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let uuid = "229b9090-251a-38e3-998f-b2d5ac07e9e4"
        let frame = Wire.frame(image: uuid, offset: 1, address: 2)
        let crash = Wire.item(clientId: UUID().uuidString.lowercased(), kind: .crash, context: Fixture.context, occurredAt: nil,
                              images: [uuid: "App"], appImages: ["App"],
                              threads: [Wire.thread(attributed: true, frames: [frame]), Wire.thread(attributed: false, frames: [frame])],
                              fields: ["exception": ["type": 1, "signal": 11]])
        try XCTUnwrap(Wire.encode(crash)).write(to: folder.appendingPathComponent("\(Int64(Date().timeIntervalSince1970 * 1000))-crash-\(UUID().uuidString)"))
        core.apply(Fixture.view(switches: Fixture.all))
        wait("two posts") { posts().count == 2 }
        XCTAssertEqual((posts().first?.items.first?["threads"] as? [Any])?.count, 2)
        XCTAssertEqual((posts().last?.items.first?["threads"] as? [Any])?.count, 1, "only the attributed thread, once")
        wait("given up") { files(d).isEmpty }
    }

    func testA429WaitsForRetryAfterAndA5xxBacksOff() throws {
        let (d, _) = make()
        api.reset(.status(429, #"{"error":"slow down","code":"rate_limited"}"#, headers: ["Retry-After": "120"]))
        record(d)
        answered(d)
        let wait429 = try XCTUnwrap(d.queue.sync { d.notBefore })
        XCTAssertEqual(wait429.timeIntervalSinceNow, 120, accuracy: 5)
        XCTAssertEqual(files(d).count, 1, "kept")
        record(d, context: "Another")
        drain(d)
        // Its send runs on a timer within the gather, finds Retry-After not up,
        // and waits for it.
        wait("the next send to wait for Retry-After") { d.queue.sync { (d.nextSend?.timeIntervalSinceNow ?? 0) > 60 } }
        XCTAssertEqual(posts().count, 1, "nothing is sent before Retry-After")

        let (e, _) = make()
        api.reset(.status(500))
        record(e, context: "Server down")
        answered(e)
        let backoff = try XCTUnwrap(e.queue.sync { e.notBefore })
        XCTAssertGreaterThan(backoff.timeIntervalSinceNow, 1)
        XCTAssertLessThan(backoff.timeIntervalSinceNow, 6, "5 s at first, with jitter")
        wait("retried after the backoff") { posts().count == 2 }
        wait("sent") { files(e).isEmpty }
    }

    func testOfflineTriesAgainWithinAMinuteAndKeepsTheItems() throws {
        let (d, _) = make()
        api.reset(.offline, .offline)
        record(d)
        answered(d)
        XCTAssertEqual(files(d).count, 1)
        let next = try XCTUnwrap(d.queue.sync { d.notBefore })
        XCTAssertLessThanOrEqual(next.timeIntervalSinceNow, 60, "no answer isn't the server's: within a minute")
    }

    func testAFailureWithAWayToTheNetworkBacksOff() throws {
        let (d, _) = make()
        var tls = FakeAPI.Reply()
        tls.failure = .secureConnectionFailed
        api.reset(tls)
        record(d)
        answered(d)
        XCTAssertEqual(files(d).count, 1)
        XCTAssertNotNil(d.queue.sync { d.notBefore }, "backed off (5 s at first, doubling to an hour)")
        wait("tried again") { posts().count == 2 }
    }

    func testA503BacksOffAtLeastAsLongAsItsRetryAfter() throws {
        let (d, _) = make()
        api.reset(.status(503, #"{"error":"later"}"#, headers: ["Retry-After": "60"]))
        record(d)
        answered(d)
        let next = try XCTUnwrap(d.queue.sync { d.notBefore })
        XCTAssertEqual(next.timeIntervalSinceNow, 60, accuracy: 5)
        XCTAssertEqual(files(d).count, 1, "the same post goes again later")
    }

    func testWifiOnlyKeepsThePostOffCellular() {
        let (d, _) = make(Fixture.view(wifiOnly: true))
        record(d)
        wait("the post") { posts().count == 1 }
        XCTAssertEqual(posts().first?.request.allowsExpensiveNetworkAccess, false)
        let (e, _) = make()
        record(e)
        wait("the other post") { posts().count == 2 }
        XCTAssertEqual(posts().last?.request.allowsExpensiveNetworkAccess, true)
    }

    func testSwitchingOffMidPostDropsItsAnswer() {
        let (d, core) = make()
        // A reply that doesn't come before the post is cancelled.
        var slow = FakeAPI.hold
        slow.delay = 60
        api.reset(fallback: slow)
        record(d)
        wait("the post") { posts().count == 1 }
        core.apply(Fixture.view(switches: 0))
        // The post is cancelled, and its answer (the cancellation) reaches the library.
        answered(d)
        XCTAssertTrue(files(d).isEmpty)
        XCTAssertNil(d.queue.sync { d.notBefore }, "the cancelled post's answer isn't acted on")
    }

    // MARK: The source (MetricKit)

    /// MetricKit as a test plays it: hands over the payloads it's given, even
    /// after `stop` (MetricKit's queue may still be delivering).
    final class FakeSource: DiagnosticSource, @unchecked Sendable {
        var deliver: (@Sendable (DiagnosticPayload) -> Void)?
        var starts = 0
        var stops = 0
        func start(deliver: @escaping @Sendable (DiagnosticPayload) -> Void) {
            starts += 1
            self.deliver = deliver
        }
        func stop() { stops += 1 }
    }

    /// One of step 0's crashes, as if it happened at `at`.
    private func crash(_ name: String = "probe-out-of-bounds", at: Date = Date()) throws -> DiagnosticPayload {
        try ReductionTests.probe(name, begin: at)
    }

    /// The marks as a library wrote them, the last one made unless it's said.
    private func written(_ folder: URL? = nil) -> [String: Any] {
        let file = folder?.appendingPathComponent(".marks") ?? made.last?.marksFile
        return file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    /// The reading marker, as a folder's marks hold it now.
    private static func marker(_ folder: URL) -> Double? {
        let data = try? Data(contentsOf: folder.appendingPathComponent(".marks"))
        return (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?[Diagnostics.readingKey] as? Double
    }
    /// One mark in a folder's file, as an earlier launch would have written it.
    private func mark(_ key: String, _ value: Any, in folder: URL) throws {
        var all = written(folder)
        all[key] = value
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: all).write(to: folder.appendingPathComponent(".marks"))
    }
    private var seen: [String] { written()[Diagnostics.seenKey] as? [String] ?? [] }
    private var since: Double? { written()[Diagnostics.sinceKey + "crash"] as? Double }
    private var hangSince: Double? { written()[Diagnostics.sinceKey + "hang"] as? Double }
    private var pids: [String] { written()[Diagnostics.pidsKey + "crash"] as? [String] ?? [] }
    private var skipPast: Double? { written()[Diagnostics.skipPastKey] as? Double }
    private let pid = Int(ProcessInfo.processInfo.processIdentifier)

    /// A crash on the main thread at `at`, from the launch with `pid`.
    private func crash(pid: Int?, at: TimeInterval) -> DiagnosticPayload {
        var meta: [String: Any] = ["signal": 5]
        meta["pid"] = pid
        return ReductionTests.payload([ReductionTests.diagnostic([ReductionTests.mainThread()], meta: meta)], begin: Date(timeIntervalSince1970: at))
    }

    func testTheSourceRunsOnlyWhileCrashesOrHangsAreOnAndTheAppAllowsIt() {
        let source = FakeSource()
        let (d, core) = make(Fixture.view(switches: Diagnostics.Switch.handledErrors), source: source)
        drain(d)
        XCTAssertEqual(source.starts, 0, "handled errors alone don't subscribe")
        core.apply(Fixture.view(switches: Diagnostics.Switch.hangs))
        drain(d)
        XCTAssertEqual(source.starts, 1)
        XCTAssertTrue(d.queue.sync { d.source } === source)
        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes | Diagnostics.Switch.hangs))
        drain(d)
        XCTAssertEqual(source.starts, 1, "once")
        core.apply(Fixture.view(switches: 0)) // paused
        drain(d)
        XCTAssertEqual(source.stops, 1, "off removes the subscriber")
        XCTAssertNil(d.queue.sync { d.source })
        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes))
        drain(d)
        d.setAllowed(false)
        drain(d)
        XCTAssertEqual(source.stops, 2, "the app's switch removes it too")
        d.setAllowed(true)
        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes, refused: true))
        drain(d)
        XCTAssertEqual(source.stops, 3, "and a refused key")
    }

    func testBelowiOS16Point1NothingSubscribesAndHandledErrorsStillWork() throws {
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Fixture.all), source: source, subscribes: false)
        drain(d)
        XCTAssertEqual(source.starts, 0, "on iOS 16.0 a second subscriber can crash the app")
        XCTAssertNil(d.queue.sync { d.source })
        record(d)
        wait("the post") { posts().count == 1 }
        answered(d)
        XCTAssertEqual(posts().first?.items.first?["kind"] as? String, "handled")
    }

    func testACrashGoesFromMetricKitsPayloadToTheAPI() throws {
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), source: source)
        let payload = try crash()
        source.deliver?(payload)
        wait("the post") { posts().count == 1 }
        answered(d)
        XCTAssertTrue(files(d).isEmpty, "deleted after the 202")
        let post = try XCTUnwrap(posts().first)
        XCTAssertEqual(post.request.url?.path, "/base/api/app/diagnostics")
        XCTAssertEqual(post.header("X-Keroseen-Key"), "kp_test")
        let item = try XCTUnwrap(post.items.first)
        let expected = try XCTUnwrap(ReductionTests.reduce(payload, appImages: Symbolizer.appImages()).first?.item)
        XCTAssertEqual(String(decoding: try XCTUnwrap(Wire.encode(item)), as: UTF8.self),
                       String(decoding: try XCTUnwrap(Wire.encode(expected)), as: UTF8.self), "the reduction, as it was kept on disk")
        XCTAssertEqual(item["kind"] as? String, "crash")
        XCTAssertEqual((item["threads"] as? [Any])?.count, 2)
        XCTAssertEqual((item["exception"] as? [String: Any])?["signal"] as? Int, 5)
        XCTAssertFalse((item["app_images"] as? [String] ?? []).isEmpty)
    }

    func testAReportFromBeforeTheAppAllowedCollectingIsNeverSent() throws {
        api.reset(fallback: FakeAPI.hold)
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), requireConsent: true, source: source)
        drain(d)
        XCTAssertEqual(source.starts, 0, "not until the app allows it")
        XCTAssertNil(since)
        let before = Date()
        d.setAllowed(true)
        drain(d)
        XCTAssertEqual(source.starts, 1)
        let started = try XCTUnwrap(since)
        XCTAssertGreaterThanOrEqual(started, before.timeIntervalSince1970)
        // MetricKit hands over a crash from before (its time is the minute it began).
        source.deliver?(try crash(at: before.addingTimeInterval(-60)))
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "from while the app's users hadn't said yes")
        source.deliver?(try crash(at: Date()))
        drain(d)
        XCTAssertEqual(files(d).count, 1)

        // The next launch: collecting since then, so this launch's crash, handed over then, is kept.
        let between = Date()
        let next = FakeSource()
        let (n, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), requireConsent: true, folder: d.folder, source: next)
        drain(n)
        XCTAssertEqual(since, started, "kept across launches")
        next.deliver?(try crash("probe-fatal-error", at: between))
        drain(n)
        XCTAssertEqual(files(n).count, 2)

        // The app's users say no, then yes: what happened between is never sent.
        n.setAllowed(false)
        drain(n)
        XCTAssertNil(since)
        XCTAssertTrue(files(n).isEmpty)
        n.setAllowed(true)
        drain(n)
        next.deliver?(try crash("probe-force-unwrap", at: between))
        drain(n)
        XCTAssertTrue(files(n).isEmpty)
    }

    func testTheProjectTurningCrashReportsOffEndsCollectingToo() throws {
        api.reset(fallback: FakeAPI.hold)
        let source = FakeSource()
        let (d, core) = make(nil, source: source)
        d.setAllowed(true)
        drain(d)
        XCTAssertNil(since, "unknown until core's ready")
        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes))
        drain(d)
        XCTAssertNotNil(since)
        let off = Date()
        core.apply(Fixture.view(switches: Diagnostics.Switch.handledErrors))
        drain(d)
        XCTAssertNil(since)
        XCTAssertTrue(pids.isEmpty, "the launches collected in go with it")
        core.apply(Fixture.view(switches: Diagnostics.Switch.hangs))
        drain(d)
        XCTAssertNil(since, "each kind its own")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(hangSince), off.timeIntervalSince1970)
        core.apply(Fixture.view(switches: Diagnostics.Switch.hangs | Diagnostics.Switch.crashes))
        drain(d)
        source.deliver?(try crash(at: off))
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "from while the project had crash reports off")
        // A refused key is a break too: nothing is collected while it lasts.
        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes, refused: true))
        drain(d)
        XCTAssertNil(since)
    }

    func testTheLaunchesKeptAreTheLast8() throws {
        let folder = Fixture.folder(name)
        try mark(Diagnostics.sinceKey + "crash", Date().timeIntervalSince1970 - 3600, in: folder)
        try mark(Diagnostics.pidsKey + "crash", (1...8).map(String.init), in: folder)
        _ = make(Fixture.view(switches: Diagnostics.Switch.crashes), folder: folder, source: FakeSource())
        XCTAssertEqual(pids, (2...8).map(String.init) + [String(pid)], "this launch's in, the oldest out")
    }

    func testInTheMinuteCollectingBeganOnlyAReportFromALaunchThatWasCollectingIsKept() throws {
        api.reset(fallback: FakeAPI.hold)
        // Collecting began 30 s into a minute, in the launch with pid 4242.
        let minute = (Date().timeIntervalSince1970 / 60).rounded(.down) * 60 - 600
        let folder = Fixture.folder(name)
        try mark(Diagnostics.sinceKey + "crash", minute + 30, in: folder)
        try mark(Diagnostics.pidsKey + "crash", ["4242"], in: folder)
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), folder: folder, source: source)
        XCTAssertEqual(since, minute + 30, "kept across launches")
        XCTAssertEqual(pids, ["4242", String(pid)], "and this launch is one it's collected in")
        // That launch crashed 20 s later: MetricKit says it began at the minute.
        source.deliver?(crash(pid: 4242, at: minute))
        drain(d)
        XCTAssertEqual(files(d).count, 1)
        // A launch before collecting began, in the same minute; one MetricKit gives no pid (iOS 16);
        // and the same pid reused by a launch a minute before.
        source.deliver?(crash(pid: 4100, at: minute))
        source.deliver?(crash(pid: nil, at: minute))
        source.deliver?(crash(pid: 4242, at: minute - 60))
        drain(d)
        XCTAssertEqual(files(d).count, 1, "none of those")
        // From the next minute on, any launch's.
        source.deliver?(crash(pid: 4100, at: minute + 60))
        drain(d)
        XCTAssertEqual(files(d).count, 2)
    }

    func testAHangInTheMinuteCollectingBeganNeedsItsTimeNotItsPid() throws {
        api.reset(fallback: FakeAPI.hold)
        // Collecting began 40 s into a minute in this very launch, after a hang
        // at 20 s while it was off: MetricKit stamps both the minute's start.
        let minute = (Date().timeIntervalSince1970 / 60).rounded(.down) * 60 - 600
        let folder = Fixture.folder(name)
        try mark(Diagnostics.sinceKey + "crash", minute + 40, in: folder)
        try mark(Diagnostics.sinceKey + "hang", minute + 40, in: folder)
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes | Diagnostics.Switch.hangs), folder: folder, source: source)
        XCTAssertEqual(pids, [String(pid)])
        let hang = ReductionTests.payload([ReductionTests.diagnostic([ReductionTests.mainThread()], meta: ["pid": pid])], kind: "hangDiagnostics",
                                          begin: Date(timeIntervalSince1970: minute))
        source.deliver?(hang)
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "this launch's pid doesn't vouch for a hang: the launch went on, collecting or not")
        // A crash ends its launch, so its pid does.
        source.deliver?(crash(pid: pid, at: minute))
        drain(d)
        XCTAssertEqual(queued(d).map { $0["kind"] as? String }, ["crash"])
    }

    func testEachKindIsCollectedFromWhenItWasTurnedOn() throws {
        api.reset(fallback: FakeAPI.hold)
        let longAgo = Date().timeIntervalSince1970 - 3600
        let folder = Fixture.folder(name)
        try mark(Diagnostics.sinceKey + "crash", longAgo, in: folder)
        let source = FakeSource()
        let (d, core) = make(Fixture.view(switches: Diagnostics.Switch.crashes), folder: folder, source: source)
        XCTAssertEqual(since, longAgo)
        XCTAssertNil(hangSince)
        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes | Diagnostics.Switch.hangs))
        drain(d)
        XCTAssertNotNil(hangSince)
        // A crash and a hang from 2 minutes ago: crashes were on then, hangs weren't.
        let hang = try XCTUnwrap(JSONSerialization.jsonObject(with: ReductionTests.fixture("hang-documented")) as? [String: Any])
        let both: [String: Any] = ["crashDiagnostics": [ReductionTests.diagnostic([ReductionTests.mainThread()])],
                                   "hangDiagnostics": hang["hangDiagnostics"] ?? []]
        source.deliver?(DiagnosticPayload(begin: Date().addingTimeInterval(-120), end: Date().addingTimeInterval(-120), hangs: [20_000]) { both })
        drain(d)
        XCTAssertEqual(queued(d).map { $0["kind"] as? String }, ["crash"])
    }

    func testAReportIsSeenOnlyOnceItsOnDisk() throws {
        api.reset(fallback: FakeAPI.hold)
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), source: source)
        // The queue's folder can't be made: a file is in its place (the folder
        // was made at the start, for the marks).
        try FileManager.default.removeItem(at: d.folder)
        XCTAssertTrue(FileManager.default.createFile(atPath: d.folder.path, contents: Data()))
        let payload = try crash()
        source.deliver?(payload)
        drain(d)
        XCTAssertTrue(seen.isEmpty, "not written, so not seen: it's kept when it comes again")
        try FileManager.default.removeItem(at: d.folder)
        source.deliver?(payload)
        drain(d)
        XCTAssertEqual(files(d).count, 1)
        XCTAssertEqual(seen.count, 1)
    }

    func testAPayloadFromBeforeCollectingIsntEvenRead() throws {
        api.reset(fallback: FakeAPI.hold)
        final class Reads: @unchecked Sendable { var count = 0 }
        let reads = Reads()
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes | Diagnostics.Switch.hangs), source: source)
        let old = Date().addingTimeInterval(-3600)
        source.deliver?(DiagnosticPayload(begin: old, end: old) {
            reads.count += 1
            return ["crashDiagnostics": [ReductionTests.diagnostic([ReductionTests.mainThread()])]]
        })
        source.deliver?(DiagnosticPayload(begin: Date(timeIntervalSince1970: .nan), end: Date()) {
            reads.count += 1
            return nil
        })
        drain(d)
        XCTAssertEqual(reads.count, 0, "nothing in it could be kept")
        XCTAssertTrue(files(d).isEmpty)
    }

    func testAPayloadMetricKitCantSerializeIsDroppedAndTheRestGoOn() throws {
        api.reset(fallback: FakeAPI.hold)
        final class Reads: @unchecked Sendable { var count = 0 }
        let reads = Reads()
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), source: source)
        // MetricKit's serializer raises an Objective-C exception (here Foundation's own).
        let thrown = DiagnosticPayload(begin: Date(), end: Date()) {
            reads.count += 1
            return try DiagnosticPayload.dictionary(of: MetricKitSourceTests.FakePayload { NSArray().object(at: 3) as? NSDictionary })
        }
        source.deliver?(thrown)
        source.deliver?(try crash())
        drain(d)
        XCTAssertEqual(reads.count, 1)
        XCTAssertEqual(files(d).count, 1, "the next payload still goes")
        XCTAssertEqual(seen.count, 1, "only the one read: a payload that can't be read has no reports to remember")
        XCTAssertNil(Self.marker(d.folder), "the reading marker is gone")
        // Handed over again (the past payloads at the next start): caught again, nothing sent.
        source.deliver?(thrown)
        drain(d)
        XCTAssertEqual(reads.count, 2)
        XCTAssertEqual(files(d).count, 1)
    }

    func testAfterReadingDidntFinishPastPayloadsFromThenOrBeforeArentReadAndTheRestAre() throws {
        api.reset(fallback: FakeAPI.hold)
        final class Reads: @unchecked Sendable { var at: [TimeInterval] = []; var marker: [Double?] = [] }
        let reads = Reads()
        let now = (Date().timeIntervalSince1970 / 60).rounded(.down) * 60
        let folder = Fixture.folder(name)
        try mark(Diagnostics.sinceKey + "crash", now - 3600, in: folder)
        // The app ended reading the payload that began 10 minutes ago: the marker holds its time.
        try mark(Diagnostics.readingKey, now - 600, in: folder)
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), folder: folder, source: source)
        drain(d)
        XCTAssertEqual(skipPast, now - 600)
        XCTAssertNil(Self.marker(folder), "the marker is cleared")
        XCTAssertTrue(files(d).isEmpty, "it's no item, and isn't sent as one")
        func payload(_ at: TimeInterval, past: Bool = true) -> DiagnosticPayload {
            let crash = self.crash(pid: nil, at: at)
            return DiagnosticPayload(begin: crash.begin, end: crash.end, past: past) {
                reads.at.append(at)
                reads.marker.append(Self.marker(folder))
                return try crash.read()
            }
        }
        // Among the past payloads, that one and older aren't read; newer ones are.
        for at in [now - 660, now - 600, now - 540] { source.deliver?(payload(at)) }
        // Delivered as they come, they're first hand-overs: read, whatever their time.
        source.deliver?(payload(now - 600 - 0.5, past: false))
        source.deliver?(payload(now, past: false))
        drain(d)
        XCTAssertEqual(reads.at, [now - 540, now - 600.5, now])
        XCTAssertEqual(files(d).count, 3)
        // The marker held each payload's time while it was read, in whole seconds
        // rounded up (so it reads back at or after it), and nothing after.
        XCTAssertEqual(reads.marker, [now - 540, now - 600, now])
        XCTAssertNil(Self.marker(folder))
        // Later starts too; a later marker for an older payload doesn't lower it.
        try mark(Diagnostics.readingKey, now - 900, in: folder)
        let next = FakeSource()
        let (n, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), folder: folder, source: next)
        next.deliver?(payload(now - 600))
        next.deliver?(payload(now - 480))
        drain(n)
        XCTAssertEqual(skipPast, now - 600)
        XCTAssertEqual(reads.at, [now - 540, now - 600.5, now, now - 480])
    }

    func testAMarkerForAFractionalTimeSkipsThatPayloadAtTheNextStart() throws {
        api.reset(fallback: FakeAPI.hold)
        final class Reads: @unchecked Sendable { var count = 0; var marker: Double? }
        let reads = Reads()
        let at = Date().timeIntervalSince1970 - 0.37
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), source: source)
        let crash = self.crash(pid: nil, at: at + 120)
        func payload() -> DiagnosticPayload {
            DiagnosticPayload(begin: Date(timeIntervalSince1970: at + 120), end: Date(timeIntervalSince1970: at + 120), past: true) {
                reads.count += 1
                reads.marker = Self.marker(d.folder)
                return try crash.read()
            }
        }
        source.deliver?(payload())
        drain(d)
        // Say the app ended there: the marker, as it was, is left at the next start.
        let marker = try XCTUnwrap(reads.marker)
        XCTAssertGreaterThanOrEqual(marker, at + 120, "at or after the payload's time")
        try mark(Diagnostics.readingKey, marker, in: d.folder)
        let next = FakeSource()
        let (n, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), folder: d.folder, source: next)
        next.deliver?(payload())
        drain(n)
        XCTAssertEqual(reads.count, 1, "not read again")
    }

    func testEachReportIsKeptOnceHoweverOftenMetricKitHandsItOver() throws {
        api.reset(fallback: FakeAPI.hold)
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes | Diagnostics.Switch.hangs), source: source)
        let at = Date()
        let crash = try crash(at: at)
        source.deliver?(crash)
        source.deliver?(crash) // delivered, then among the past payloads
        source.deliver?(try ReductionTests.hang(begin: at))
        drain(d)
        XCTAssertEqual(files(d).count, 2)
        XCTAssertEqual(seen.count, 2)
        // The next launch reads the past payloads again.
        let next = FakeSource()
        let (n, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes | Diagnostics.Switch.hangs), folder: d.folder, source: next)
        next.deliver?(crash)
        drain(n)
        XCTAssertEqual(files(n).count, 2, "nothing new")
        XCTAssertEqual(seen.count, 2)
    }

    func testAKindThatsOffIsntKeptNowOrWhenItsTurnedOn() throws {
        api.reset(fallback: FakeAPI.hold)
        let source = FakeSource()
        let (d, core) = make(Fixture.view(switches: Diagnostics.Switch.crashes), source: source)
        let hang = try ReductionTests.hang(begin: Date())
        source.deliver?(hang)
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "hangs are off")
        XCTAssertTrue(seen.isEmpty, "not collected, so not seen either")
        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes | Diagnostics.Switch.hangs))
        drain(d)
        source.deliver?(hang)
        drain(d)
        XCTAssertTrue(files(d).isEmpty, "not when hangs are turned on either")
        source.deliver?(try ReductionTests.hang(begin: Date().addingTimeInterval(60)))
        drain(d)
        XCTAssertEqual(files(d).count, 1, "a new one is")
    }

    func testAPayloadHandedOverAsTheSourceStopsIsntKept() throws {
        api.reset(fallback: FakeAPI.hold)
        let source = FakeSource()
        let (d, core) = make(Fixture.view(switches: Diagnostics.Switch.crashes), source: source)
        // In flight on the library's queue as the project turns crash reports off.
        source.deliver?(try crash(at: Date()))
        core.apply(Fixture.view(switches: Diagnostics.Switch.handledErrors))
        drain(d)
        XCTAssertEqual(source.stops, 1)
        XCTAssertTrue(files(d).isEmpty, "kept, then deleted with the rest of its kind")
        // After the stop, from MetricKit's queue.
        source.deliver?(try crash("probe-fatal-error", at: Date()))
        drain(d)
        XCTAssertTrue(files(d).isEmpty)
        // As the app withdraws consent, likewise.
        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes))
        drain(d)
        source.deliver?(try crash("probe-force-unwrap", at: Date()))
        d.setAllowed(false)
        source.deliver?(try crash("probe-objc-exception", at: Date()))
        drain(d)
        XCTAssertTrue(files(d).isEmpty)
        XCTAssertEqual(source.stops, 2)
    }

    func testAPayloadThatCantBeReadKeepsNothing() throws {
        api.reset(fallback: FakeAPI.hold)
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes | Diagnostics.Switch.hangs), source: source)
        source.deliver?(ReductionTests.payload(json: Data("{\"crashDiagnostics\": [".utf8), begin: Date()))
        source.deliver?(DiagnosticPayload(begin: Date(), end: Date()) { nil })
        // A crash with no frame that can be sent: seen, nothing queued.
        source.deliver?(ReductionTests.payload([ReductionTests.diagnostic([])], begin: Date()))
        drain(d)
        XCTAssertTrue(files(d).isEmpty)
        XCTAssertEqual(seen.count, 1)
    }

    func testTheComposedMessageOnlyGoesWhereTheProjectTakesIt() throws {
        api.reset(fallback: FakeAPI.hold)
        let source = FakeSource()
        let (d, core) = make(Fixture.view(switches: Diagnostics.Switch.crashes), source: source)
        func objc(_ at: Date) -> DiagnosticPayload {
            ReductionTests.payload([ReductionTests.diagnostic([ReductionTests.mainThread()], meta: [
                "exceptionType": 10, "signal": 6,
                "objectiveCexceptionReason": ["exceptionName": "NSInvalidArgumentException", "composedMessage": "Ana's order 42 is nil"],
            ])], begin: at)
        }
        source.deliver?(objc(Date()))
        drain(d)
        let first = try XCTUnwrap(queued(d).first?["exception"] as? [String: Any])
        XCTAssertNil(first["composed_message"], "the composed message only goes where the project takes it")
        XCTAssertEqual(first["name"] as? String, "NSInvalidArgumentException")

        core.apply(Fixture.view(switches: Diagnostics.Switch.crashes | Diagnostics.Switch.exceptionMessages))
        drain(d)
        source.deliver?(objc(Date().addingTimeInterval(60)))
        drain(d)
        XCTAssertTrue(queued(d).contains { ($0["exception"] as? [String: Any])?["composed_message"] as? String == "Ana's order 42 is nil" })
    }

    func testTheSeenListKeepsTheNewest256() throws {
        api.reset(fallback: FakeAPI.hold)
        let folder = Fixture.folder(name)
        try mark(Diagnostics.seenKey, (0..<300).map { "old-\($0)" }, in: folder)
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), folder: folder, source: source)
        let payload = try crash()
        source.deliver?(payload)
        drain(d)
        XCTAssertEqual(files(d).count, 1)
        XCTAssertEqual(seen.count, Diagnostics.seenMax)
        XCTAssertFalse(seen.contains("old-44"), "the oldest go")
        XCTAssertTrue(seen.contains("old-45"))
        let id = try XCTUnwrap(ReductionTests.reduce(payload).first?.id)
        XCTAssertEqual(seen.last, id)
    }

    func testA413SendsACrashOnceMoreWithOnlyItsAttributedThread() throws {
        api.reset(.status(413, #"{"error":"too large","code":"upload_too_large"}"#))
        let source = FakeSource()
        let (d, _) = make(Fixture.view(switches: Diagnostics.Switch.crashes), source: source)
        source.deliver?(try crash())
        answered(d, 2)
        let posts = posts()
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual((posts[0].items.first?["threads"] as? [Any])?.count, 2)
        let trimmed = try XCTUnwrap(posts[1].items.first?["threads"] as? [[String: Any]])
        XCTAssertEqual(trimmed.count, 1)
        XCTAssertEqual(trimmed.first?["attributed"] as? Bool, true)
        XCTAssertEqual(posts[1].items.first?["client_id"] as? String, posts[0].items.first?["client_id"] as? String)
        XCTAssertTrue(files(d).isEmpty)
    }
}

private extension ISO8601DateFormatter {
    static let withMilliseconds: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
