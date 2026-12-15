import XCTest
@testable import Keroseen

/// The offline queue against every answer in the contract's table, with a
/// mock `URLProtocol` standing in for the API.
final class QueueTests: XCTestCase {
    var h: QueueHarness!
    var clock: TestClock { h.clock }
    var recorder: EventRecorder { h.recorder }
    var directory: URL { h.directory.appendingPathComponent("queue", isDirectory: true) }

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        h = QueueHarness(name)
    }

    override func tearDown() {
        h.cleanUp()
        super.tearDown()
    }

    func makeQueue(limits: ReportQueue.Limits = .init()) async -> ReportQueue {
        let client = APIClient(base: URL(string: "https://api.test.keroseen")!, projectKey: "kp_test", bundleId: "com.example.app",
                               configuration: MockURLProtocol.configuration())
        let clock = self.clock
        let queue = ReportQueue(directory: directory, client: client, limits: limits, now: { clock.now }, random: { 0.5 }, autoSchedule: false)
        await recorder.listen(to: queue.events)
        return queue
    }

    func prepared(video: Bool = false, audio: Bool = false, attachments: Int = 0, recordingSeconds: Double? = nil) throws -> PreparedReport {
        try h.prepared(video: video, audio: audio, attachments: attachments, recordingSeconds: recordingSeconds)
    }

    static let created = QueueHarness.created

    // MARK: 201

    func test201SendsTheReportWithItsHeadersAndRemovesIt() async throws {
        MockURLProtocol.enqueue(.json(201, Self.created))
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared())
        await queue.processDue()

        let seen = try XCTUnwrap(MockURLProtocol.seen.first)
        XCTAssertEqual(MockURLProtocol.seen.count, 1)
        XCTAssertEqual(seen.request.httpMethod, "POST")
        XCTAssertEqual(seen.request.url?.absoluteString, "https://api.test.keroseen/api/app/reports")
        XCTAssertEqual(seen.header("X-Keroseen-Key"), "kp_test")
        XCTAssertEqual(seen.header("X-Keroseen-Bundle-Id"), "com.example.app")
        XCTAssertEqual(seen.header("X-Keroseen-SDK"), "ios/\(Keroseen.sdkVersion)")
        XCTAssertEqual(seen.header("Idempotency-Key"), report.id.uuidString.lowercased())
        XCTAssertTrue(seen.header("Content-Type")?.hasPrefix("multipart/form-data; boundary=") ?? false)

        let reports = await queue.reports
        XCTAssertTrue(reports.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(left, [], "the report's folder is deleted")
        let events = await recorder.wait(for: 3)
        XCTAssertEqual(events, [
            .queued(reportID: report.id),
            .sending(reportID: report.id, attempt: 1),
            .sent(reportID: report.id, report: KeroseenSentReport(id: "pin-1", number: 42, createdAt: "2026-10-30T00:00:00.000Z")),
        ])
    }

    func test201WithAnOddBodyStillCountsAsSent() async throws {
        MockURLProtocol.enqueue(.status(201))
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared())
        await queue.processDue()
        let events = await recorder.wait(for: 3)
        XCTAssertEqual(events.last, .sent(reportID: report.id, report: nil))
    }

    func test200ReplayOfTheFirstReportIsSent() async throws {
        MockURLProtocol.enqueue(.json(200, Self.created))
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared())
        await queue.processDue()
        let events = await recorder.wait(for: 3)
        XCTAssertEqual(events.last, .sent(reportID: report.id, report: KeroseenSentReport(id: "pin-1", number: 42, createdAt: "2026-10-30T00:00:00.000Z")))
    }

    func test200WithoutAReportIsNotSent() async throws {
        MockURLProtocol.enqueue(MockURLProtocol.Reply(status: 200, headers: ["Content-Type": "text/html"], body: Data("<html>Sign in</html>".utf8)))
        let queue = await makeQueue()
        _ = try await queue.enqueue(prepared())
        await queue.processDue()
        let reports = await queue.reports
        XCTAssertEqual(reports.count, 1, "an access page in front of the API isn't an answer")
        XCTAssertEqual(reports.first?.waiting, .server)
    }

    // MARK: 4xx

    func test400DropsTheReport() async throws {
        MockURLProtocol.enqueue(.json(400, ["error": "Invalid", "code": "invalid_report", "issues": [["path": ["comment"]]]]))
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared())
        await queue.processDue()
        let reports = await queue.reports
        XCTAssertTrue(reports.isEmpty)
        let events = await recorder.wait(for: 3)
        XCTAssertEqual(events.last, .dropped(reportID: report.id, reason: .invalid(code: "invalid_report")))
    }

    func test401PausesTheQueueAndKeepsTheReport() async throws {
        MockURLProtocol.enqueue(.json(401, ["error": "Unknown key", "code": "app_key_invalid"]))
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared())
        clock.advance(1)
        let second = try await queue.enqueue(prepared())
        await queue.processDue()
        XCTAssertEqual(MockURLProtocol.seen.count, 1, "quiet after the first 401: nothing else is sent")
        let paused = await queue.paused
        XCTAssertTrue(paused)
        let reports = await queue.reports
        XCTAssertEqual(Set(reports.map(\.id)), [report.id, second.id])
        let events = await recorder.wait(for: 4)
        XCTAssertTrue(events.contains(.paused(reportID: report.id)))

        // The next launch tries again, with the same Idempotency-Key.
        MockURLProtocol.reset([.json(201, Self.created), .json(201, Self.created)])
        let relaunched = await makeQueue()
        await relaunched.load()
        await relaunched.processDue()
        XCTAssertEqual(MockURLProtocol.seen.map { $0.header("Idempotency-Key") }, [report.id, second.id].map { $0.uuidString.lowercased() })
    }

    func test402DropsAndSaysWhy() async throws {
        MockURLProtocol.enqueue(.json(402, ["error": "Monthly feedback limit reached.", "code": "feedback_limit"]))
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared())
        await queue.processDue()
        let events = await recorder.wait(for: 3)
        XCTAssertEqual(events.last, .dropped(reportID: report.id, reason: .planLimit))
        let reports = await queue.reports
        XCTAssertTrue(reports.isEmpty, "never retried forever")
    }

    func test413DropsTheVideoAndRetriesOnce() async throws {
        MockURLProtocol.enqueue(.status(413), .json(201, Self.created))
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared(video: true, audio: true, recordingSeconds: 42))
        await queue.processDue()

        XCTAssertEqual(MockURLProtocol.seen.count, 2)
        let keys = MockURLProtocol.seen.map { $0.header("Idempotency-Key") }
        XCTAssertEqual(keys[0], keys[1], "the retry is the same report")
        let events = await recorder.wait(for: 5)
        XCTAssertEqual(events, [
            .queued(reportID: report.id),
            .sending(reportID: report.id, attempt: 1),
            .willRetry(reportID: report.id, after: 0),
            .sending(reportID: report.id, attempt: 2),
            .sent(reportID: report.id, report: KeroseenSentReport(id: "pin-1", number: 42, createdAt: "2026-10-30T00:00:00.000Z")),
        ])
    }

    func test413WithoutAVideoDrops() async throws {
        MockURLProtocol.enqueue(.status(413))
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared(audio: true))
        await queue.processDue()
        XCTAssertEqual(MockURLProtocol.seen.count, 1)
        let events = await recorder.wait(for: 3)
        XCTAssertEqual(events.last, .dropped(reportID: report.id, reason: .tooLarge))
    }

    func test413TwiceDrops() async throws {
        MockURLProtocol.enqueue(.status(413), .status(413))
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared(video: true, recordingSeconds: 10))
        await queue.processDue()
        XCTAssertEqual(MockURLProtocol.seen.count, 2)
        let events = await recorder.wait(for: 5)
        XCTAssertEqual(events.last, .dropped(reportID: report.id, reason: .tooLarge))
    }

    func testOtherClientErrorsDrop() async throws {
        for (index, status) in [403, 404, 409, 422].enumerated() {
            MockURLProtocol.reset([.status(status)])
            let queue = await makeQueue()
            let report = try await queue.enqueue(prepared())
            await queue.processDue()
            let reports = await queue.reports
            XCTAssertTrue(reports.isEmpty, "\(status)")
            let events = await recorder.wait(for: 3 * (index + 1))
            XCTAssertTrue(events.contains(.dropped(reportID: report.id, reason: .refused(status: status))), "\(status)")
        }
    }

    // MARK: 429

    func test429WaitsForRetryAfter() async throws {
        MockURLProtocol.enqueue(.status(429, headers: ["Retry-After": "120"]), .json(201, Self.created))
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared())
        await queue.processDue()
        var reports = await queue.reports
        XCTAssertEqual(reports.first?.nextAttemptAt, clock.now.addingTimeInterval(120))
        XCTAssertEqual(reports.first?.waiting, .rateLimit)

        clock.advance(119)
        await queue.processDue()
        XCTAssertEqual(MockURLProtocol.seen.count, 1, "not before Retry-After")
        clock.advance(2)
        await queue.processDue()
        XCTAssertEqual(MockURLProtocol.seen.count, 2)
        reports = await queue.reports
        XCTAssertTrue(reports.isEmpty)
        let events = await recorder.wait(for: 5)
        XCTAssertTrue(events.contains(.willRetry(reportID: report.id, after: 120)))
    }

    func test429WithAnHTTPDateOrNothing() async throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let date = formatter.string(from: clock.now.addingTimeInterval(300))
        XCTAssertEqual(ResponsePolicy.parseRetryAfter(date, now: clock.now), 300)
        XCTAssertNil(ResponsePolicy.parseRetryAfter("soon", now: clock.now))
        XCTAssertEqual(ResponsePolicy.parseRetryAfter("0", now: clock.now), 1)
        XCTAssertEqual(ResponsePolicy.parseRetryAfter("999999", now: clock.now), 86400)

        MockURLProtocol.enqueue(.status(429))
        let queue = await makeQueue()
        _ = try await queue.enqueue(prepared())
        await queue.processDue()
        let reports = await queue.reports
        XCTAssertEqual(reports.first?.nextAttemptAt, clock.now.addingTimeInterval(ResponsePolicy.defaultRetryAfter))
    }

    // MARK: 5xx and no network

    func test5xxBacksOffExponentiallyWithJitter() async throws {
        MockURLProtocol.enqueue(.status(503), .status(500), .status(502))
        let queue = await makeQueue()
        _ = try await queue.enqueue(prepared())
        var expected: [TimeInterval] = []
        for attempt in 1...3 {
            let before = clock.now
            await queue.processDue()
            let reports = await queue.reports
            let next = try XCTUnwrap(reports.first?.nextAttemptAt)
            expected.append(Backoff.delay(attempt: attempt, random: 0.5))
            XCTAssertEqual(next.timeIntervalSince(before), expected.last!, accuracy: 0.001)
            XCTAssertEqual(reports.first?.waiting, .server)
            clock.advance(next.timeIntervalSince(before) + 0.1)
        }
        XCTAssertEqual(expected, [3.75, 7.5, 15])
        XCTAssertEqual(MockURLProtocol.seen.count, 3)
        let reports = await queue.reports
        XCTAssertEqual(reports.count, 1, "kept until it's received")
    }

    func testBackoffIsCappedAndJittered() {
        XCTAssertEqual(Backoff.delay(attempt: 1, random: 1), 5)
        XCTAssertEqual(Backoff.delay(attempt: 1, random: 0), 2.5)
        XCTAssertEqual(Backoff.delay(attempt: 30, random: 1), 3600)
        XCTAssertEqual(Backoff.delay(attempt: 30, random: 0), 1800)
    }

    func testNoNetworkKeepsItAndRetriesWhenTheNetworkReturns() async throws {
        MockURLProtocol.enqueue(.offline(), .json(201, Self.created))
        let queue = await makeQueue()
        _ = try await queue.enqueue(prepared())
        await queue.processDue()
        var reports = await queue.reports
        XCTAssertEqual(reports.first?.waiting, .network)
        XCTAssertGreaterThan(reports.first!.nextAttemptAt, clock.now)

        await queue.setNetworkAllowed(false)
        await queue.processDue()
        XCTAssertEqual(MockURLProtocol.seen.count, 1, "nothing is sent while offline")

        await queue.setNetworkAllowed(true) // NWPathMonitor says we're back
        reports = await queue.reports
        XCTAssertEqual(reports.first?.nextAttemptAt, clock.now, "tried at once, not after the backoff")
        await queue.processDue()
        reports = await queue.reports
        XCTAssertTrue(reports.isEmpty)
        XCTAssertEqual(MockURLProtocol.seen.count, 2)
    }

    func testWiFiOnlyWaitsOffCellular() {
        let cellular = NetworkStatus(connected: true, type: .cellular, expensive: true, constrained: false)
        let hotspot = NetworkStatus(connected: true, type: .wifi, expensive: true, constrained: false)
        let wifi = NetworkStatus(connected: true, type: .wifi, expensive: false, constrained: false)
        let wired = NetworkStatus(connected: true, type: .wired, expensive: false, constrained: false)
        let offline = NetworkStatus(connected: false, type: .none, expensive: false, constrained: false)
        XCTAssertTrue(cellular.allows(wifiOnly: false))
        XCTAssertFalse(cellular.allows(wifiOnly: true))
        XCTAssertFalse(hotspot.allows(wifiOnly: true))
        XCTAssertTrue(wifi.allows(wifiOnly: true))
        XCTAssertTrue(wired.allows(wifiOnly: true))
        XCTAssertFalse(offline.allows(wifiOnly: false))
    }

    // MARK: Disk and bounds

    func testTheQueueSurvivesARelaunch() async throws {
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared(video: true, audio: true, attachments: 2))
        let relaunched = await makeQueue()
        await relaunched.load()
        let reports = await relaunched.reports
        XCTAssertEqual(reports.map(\.id), [report.id])
        XCTAssertEqual(reports.first?.attachments.count, 2)
        XCTAssertNotNil(reports.first?.video)
        XCTAssertNotNil(reports.first?.audio)
    }

    func testARelaunchLoadsReportsOldestFirst() async throws {
        let queue = await makeQueue()
        var ids: [UUID] = []
        for _ in 0..<6 {
            ids.append(try await queue.enqueue(prepared()).id)
            clock.advance(1)
        }
        let relaunched = await makeQueue()
        await relaunched.load()
        let reports = await relaunched.reports
        XCTAssertEqual(reports.map(\.id), ids)
    }

    func testHalfWrittenAndCorruptReportsAreCleanedUp() async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory.appendingPathComponent(".tmp-abc"), withIntermediateDirectories: true)
        let broken = UUID()
        try fm.createDirectory(at: directory.appendingPathComponent(broken.uuidString), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: directory.appendingPathComponent(broken.uuidString).appendingPathComponent("meta.json"))
        let queue = await makeQueue()
        await queue.load()
        let reports = await queue.reports
        XCTAssertTrue(reports.isEmpty)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), [])
        let events = await recorder.wait(for: 1)
        XCTAssertEqual(events, [.dropped(reportID: broken, reason: .unreadable)])
    }

    /// Before the device's first unlock a report's files can't be opened (a
    /// Simulator has no data protection: taking away permission to read its
    /// record stands in). It's kept, with no event, and loaded once it can be
    /// read, once, and sent.
    func testAReportThatCantBeReadYetIsKeptAndLoadedLater() async throws {
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared())
        let meta = directory.appendingPathComponent(report.id.uuidString).appendingPathComponent("meta.json").path
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: meta)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta) }
        XCTAssertThrowsError(try Data(contentsOf: URL(fileURLWithPath: meta)))

        // The first queue's `queued` event arrives through its stream: wait
        // for it before clearing, or a slow runner records it after the clear.
        let first = await recorder.wait(for: 1)
        XCTAssertEqual(first, [.queued(reportID: report.id)])
        await recorder.clear()
        let relaunched = await makeQueue()
        await relaunched.load()
        var reports = await relaunched.reports
        XCTAssertTrue(reports.isEmpty)
        let locked = await relaunched.locked
        XCTAssertTrue(locked)
        XCTAssertTrue(fm.fileExists(atPath: meta), "kept on disk")
        await relaunched.setNetworkAllowed(true) // still locked
        reports = await relaunched.reports
        XCTAssertTrue(reports.isEmpty)
        let none = await recorder.wait(for: 1)
        XCTAssertEqual(none, [], "nothing dropped")

        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta)
        MockURLProtocol.enqueue(.json(201, Self.created))
        await relaunched.setNetworkAllowed(true)
        await relaunched.setNetworkAllowed(true) // loaded once, not again
        reports = await relaunched.reports
        XCTAssertEqual(reports.map(\.id), [report.id])
        let unlocked = await relaunched.locked
        XCTAssertFalse(unlocked)
        await relaunched.processDue()
        XCTAssertEqual(MockURLProtocol.seen.count, 1, "sent once")
        let events = await recorder.wait(for: 2)
        XCTAssertEqual(events.last, .sent(reportID: report.id, report: QueueHarness.sentReport))
    }

    /// Loaded later, it still counts against the queue's limits: the oldest goes.
    func testAReportLoadedLaterKeepsTheQueuesLimits() async throws {
        let queue = await makeQueue()
        let old = try await queue.enqueue(prepared())
        let meta = directory.appendingPathComponent(old.id.uuidString).appendingPathComponent("meta.json").path
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: meta)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta) }
        let relaunched = await makeQueue(limits: .init(maxReports: 1, maxBytes: 100_000_000, maxAge: 86400))
        await relaunched.load()
        clock.advance(1)
        let new = try await relaunched.enqueue(prepared())
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta)
        await relaunched.setNetworkAllowed(true)
        let reports = await relaunched.reports
        XCTAssertEqual(reports.map(\.id), [new.id])
        let events = await recorder.wait(for: 3)
        XCTAssertTrue(events.contains(.dropped(reportID: old.id, reason: .queueFull)))
        XCTAssertFalse(fm.fileExists(atPath: meta))
    }

    /// And its age: one past the limit by the time it can be read is dropped
    /// as expired then, unsent.
    func testAReportLoadedLaterPastTheAgeLimitExpiresThen() async throws {
        let limits = ReportQueue.Limits(maxReports: 10, maxBytes: 100_000_000, maxAge: 7 * 86400)
        let queue = await makeQueue(limits: limits)
        let old = try await queue.enqueue(prepared())
        let meta = directory.appendingPathComponent(old.id.uuidString).appendingPathComponent("meta.json").path
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: meta)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta) }
        _ = await recorder.wait(for: 1)
        await recorder.clear()
        let relaunched = await makeQueue(limits: limits)
        await relaunched.load()
        clock.advance(7 * 86400 + 1)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta)
        await relaunched.setNetworkAllowed(true)
        let reports = await relaunched.reports
        XCTAssertTrue(reports.isEmpty)
        await relaunched.processDue()
        XCTAssertTrue(MockURLProtocol.seen.isEmpty)
        let events = await recorder.wait(for: 1)
        XCTAssertEqual(events, [.dropped(reportID: old.id, reason: .expired)])
        XCTAssertFalse(fm.fileExists(atPath: meta))
    }

    /// One that becomes readable while another is being sent: loaded once
    /// (the one in flight isn't loaded again), and sent after it.
    func testAReportLoadedWhileAnotherIsBeingSentIsSentAfterItOnce() async throws {
        let queue = await makeQueue()
        let first = try await queue.enqueue(prepared())
        clock.advance(1)
        let second = try await queue.enqueue(prepared())
        let meta = directory.appendingPathComponent(second.id.uuidString).appendingPathComponent("meta.json").path
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: meta)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta) }
        let relaunched = await makeQueue()
        await relaunched.load()
        var reports = await relaunched.reports
        XCTAssertEqual(reports.map(\.id), [first.id])

        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        var held = MockURLProtocol.Reply.json(201, Self.created)
        held.gate = gate
        MockURLProtocol.enqueue(held, .json(201, Self.created))
        let sending = Task { await relaunched.processDue() }
        let deadline = Date().addingTimeInterval(10)
        while MockURLProtocol.seen.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(MockURLProtocol.seen.count, 1, "the first is in flight")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta)
        await relaunched.setNetworkAllowed(nil) // the app comes to the foreground
        reports = await relaunched.reports
        XCTAssertEqual(reports.map(\.id), [first.id, second.id], "the one in flight isn't loaded again")
        gate.signal()
        await sending.value
        XCTAssertEqual(MockURLProtocol.seen.map { $0.header("Idempotency-Key") }, [first.id, second.id].map { $0.uuidString.lowercased() })
        reports = await relaunched.reports
        XCTAssertTrue(reports.isEmpty)
    }

    /// Only the SDK writes in the queue's folder, but an entry there that isn't
    /// a folder is no report's: deleted at the load, not taken for a report
    /// that can't be read yet (which would load the folder again at every
    /// foreground and network change).
    func testAStrayFileInTheQueuesFolderIsDeletedNotTakenForALock() async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let stray = directory.appendingPathComponent("stray")
        try Data("x".utf8).write(to: stray)
        let queue = await makeQueue()
        await queue.load()
        let locked = await queue.locked
        XCTAssertFalse(locked)
        XCTAssertFalse(fm.fileExists(atPath: stray.path))
        let none = await recorder.wait(for: 1)
        XCTAssertEqual(none, [], "no report was dropped")
    }

    /// A report's folder with no record, or a record and no `data.json`, is
    /// broken, not locked: deleted at once (any other error is a lock).
    func testAReportWithoutItsRecordOrItsDataIsDeleted() async throws {
        let queue = await makeQueue()
        let noRecord = try await queue.enqueue(prepared())
        let noData = try await queue.enqueue(prepared())
        let fm = FileManager.default
        try fm.removeItem(at: directory.appendingPathComponent(noRecord.id.uuidString).appendingPathComponent("meta.json"))
        try fm.removeItem(at: directory.appendingPathComponent(noData.id.uuidString).appendingPathComponent("data.json"))
        _ = await recorder.wait(for: 2)
        await recorder.clear()
        let relaunched = await makeQueue()
        await relaunched.load()
        let reports = await relaunched.reports
        XCTAssertTrue(reports.isEmpty)
        let locked = await relaunched.locked
        XCTAssertFalse(locked)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), [])
        let events = await recorder.wait(for: 2)
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.contains(.dropped(reportID: noRecord.id, reason: .unreadable)))
        XCTAssertTrue(events.contains(.dropped(reportID: noData.id, reason: .unreadable)))
    }

    func testTheQueueIsBoundedByCount() async throws {
        let queue = await makeQueue(limits: .init(maxReports: 2, maxBytes: 100_000_000, maxAge: 86400))
        let first = try await queue.enqueue(prepared())
        clock.advance(1)
        let second = try await queue.enqueue(prepared())
        clock.advance(1)
        let third = try await queue.enqueue(prepared())
        let reports = await queue.reports
        XCTAssertEqual(reports.map(\.id), [second.id, third.id])
        let events = await recorder.wait(for: 4)
        XCTAssertTrue(events.contains(.dropped(reportID: first.id, reason: .queueFull)))
    }

    func testTheQueueIsBoundedByBytes() async throws {
        let queue = await makeQueue(limits: .init(maxReports: 10, maxBytes: 3000, maxAge: 86400))
        let first = try await queue.enqueue(prepared(video: true))
        clock.advance(1)
        let second = try await queue.enqueue(prepared(video: true))
        let reports = await queue.reports
        XCTAssertEqual(reports.map(\.id), [second.id])
        let total = await queue.totalBytes
        XCTAssertLessThanOrEqual(total, 3000)
        let events = await recorder.wait(for: 3)
        XCTAssertTrue(events.contains(.dropped(reportID: first.id, reason: .queueFull)))
    }

    func testOldReportsExpire() async throws {
        let queue = await makeQueue(limits: .init(maxReports: 10, maxBytes: 100_000_000, maxAge: 7 * 86400))
        await queue.setNetworkAllowed(false)
        let report = try await queue.enqueue(prepared())
        clock.advance(7 * 86400 + 1)
        await queue.setNetworkAllowed(true)
        await queue.processDue()
        XCTAssertEqual(MockURLProtocol.seen.count, 0)
        let events = await recorder.wait(for: 2)
        XCTAssertEqual(events.last, .dropped(reportID: report.id, reason: .expired))
    }

    func testPausedQueueSendsNothingUntilResumed() async throws {
        MockURLProtocol.enqueue(.json(201, Self.created))
        let queue = await makeQueue()
        await queue.setPaused(true)
        _ = try await queue.enqueue(prepared())
        await queue.processDue()
        XCTAssertEqual(MockURLProtocol.seen.count, 0)
        await queue.setPaused(false)
        await queue.processDue()
        XCTAssertEqual(MockURLProtocol.seen.count, 1)
    }

    // MARK: Codes (the SDK acts on `code` first)

    private func outcome(_ reply: MockURLProtocol.Reply, video: Bool = false) async throws -> (UUID, [KeroseenReportEvent]) {
        MockURLProtocol.reset([reply, .json(201, Self.created)])
        let queue = await makeQueue()
        let report = try await queue.enqueue(prepared(video: video, recordingSeconds: video ? 10 : nil))
        await queue.processDue()
        let events = await recorder.wait(for: 3)
        return (report.id, events.filter { $0.reportID == report.id })
    }

    func testStorageLimitDrops() async throws {
        let (id, events) = try await outcome(.json(402, ["error": "Storage full", "code": "storage_limit"]))
        XCTAssertEqual(events.last, .dropped(reportID: id, reason: .storageLimit))
    }

    func testUnsupportedMediaDrops() async throws {
        let (id, events) = try await outcome(.json(415, ["error": "Not a JPEG", "code": "unsupported_media_type"]))
        XCTAssertEqual(events.last, .dropped(reportID: id, reason: .unsupportedMedia))
    }

    func testUploadTooLargeDropsTheVideoFirst() async throws {
        let (id, events) = try await outcome(.json(413, ["error": "Too large", "code": "upload_too_large"]), video: true)
        _ = await recorder.wait(for: 5)
        XCTAssertTrue(events.contains(.willRetry(reportID: id, after: 0)))
        XCTAssertEqual(MockURLProtocol.seen.count, 2)
    }

    func testBundleNotAllowedGoesQuiet() async throws {
        let (id, events) = try await outcome(.json(401, ["error": "Not this app", "code": "bundle_not_allowed"]))
        XCTAssertEqual(events.last, .paused(reportID: id))
    }

    func testRateLimitedWaitsAnHour() async throws {
        MockURLProtocol.reset([.json(429, ["error": "Slow down", "code": "rate_limited"], headers: ["Retry-After": "3600"])])
        let queue = await makeQueue()
        _ = try await queue.enqueue(prepared())
        await queue.processDue()
        let reports = await queue.reports
        XCTAssertEqual(reports.first?.nextAttemptAt, clock.now.addingTimeInterval(3600))
    }

    func testAReplayedReportIsSent() async throws {
        let (id, events) = try await outcome(.json(201, Self.created, headers: ["Idempotency-Replayed": "true"]))
        XCTAssertEqual(events.last, .sent(reportID: id, report: QueueHarness.sentReport))
    }

    func testAnUnknownCodeFallsBackToTheStatus() async throws {
        let (_, events) = try await outcome(.json(503, ["error": "Down", "code": "maintenance"]))
        XCTAssertTrue(events.contains { if case .willRetry = $0 { return true }; return false })
    }

    func testThePolicyReadsCodesBeforeStatuses() {
        func body(_ code: String) -> Data { try! JSONSerialization.data(withJSONObject: ["error": "x", "code": code]) }
        XCTAssertEqual(ResponsePolicy.decide(.response(status: 402, retryAfter: nil, body: body("feedback_limit")), hasVideo: false), .drop(.planLimit))
        XCTAssertEqual(ResponsePolicy.decide(.response(status: 402, retryAfter: nil, body: body("storage_limit")), hasVideo: false), .drop(.storageLimit))
        XCTAssertEqual(ResponsePolicy.decide(.response(status: 402, retryAfter: nil, body: Data()), hasVideo: false), .drop(.planLimit))
        XCTAssertEqual(ResponsePolicy.decide(.response(status: 413, retryAfter: nil, body: body("upload_too_large")), hasVideo: true), .retryWithoutVideo)
        XCTAssertEqual(ResponsePolicy.decide(.response(status: 413, retryAfter: nil, body: body("upload_too_large")), hasVideo: false), .drop(.tooLarge))
        XCTAssertEqual(ResponsePolicy.decide(.response(status: 413, retryAfter: nil, body: Data("<html>".utf8)), hasVideo: true), .retryWithoutVideo, "a proxy's 413")
        XCTAssertEqual(ResponsePolicy.decide(.response(status: 401, retryAfter: nil, body: Data()), hasVideo: false), .goQuiet)
        XCTAssertEqual(ResponsePolicy.decide(.response(status: 429, retryAfter: "900", body: body("rate_limited")), hasVideo: false), .retryAfter(900))
        XCTAssertEqual(ResponsePolicy.decide(.response(status: 400, retryAfter: nil, body: body("invalid_report")), hasVideo: false), .drop(.invalid(code: "invalid_report")))
    }
}
