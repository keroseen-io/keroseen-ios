import Foundation

/// A file that goes with a queued report.
struct StoredFile: Codable, Sendable {
    /// Its name inside the report's folder.
    var file: String
    /// The filename sent in the multipart part.
    var filename: String
    var contentType: String
}

/// One report waiting in the queue (`meta.json` in its folder).
struct QueuedReport: Codable, Sendable {
    enum Waiting: String, Codable, Sendable { case none, network, server, rateLimit, quiet }

    /// Also the `Idempotency-Key` of every attempt.
    var id: UUID
    var createdAt: Date
    var attempts: Int
    var nextAttemptAt: Date
    var waiting: Waiting
    var videoDropped: Bool
    /// Nil when the reporter switched the screenshot off.
    var screenshot: StoredFile?
    var video: StoredFile?
    var audio: StoredFile?
    var attachments: [StoredFile]
    var bytes: Int

    var hasVideo: Bool { video != nil && !videoDropped }
}

/// A finished report, ready to be written to the queue.
struct PreparedReport: Sendable {
    struct Attachment: Sendable {
        var data: Data
        var filename: String
        var contentType: String
    }

    var id: UUID = UUID()
    var input: AppReportInput
    /// Nil when the reporter switched the screenshot off: no part is sent.
    var screenshotJPEG: Data?
    /// Moved into the queue (not copied).
    var videoURL: URL?
    var audioURL: URL?
    var attachments: [Attachment] = []
}

/// Lets the queue keep uploading for a while after the app goes to the
/// background (`UIApplication.beginBackgroundTask`).
protocol BackgroundTasking: Sendable {
    func begin(onExpire: @escaping @Sendable () -> Void) async -> Int?
    func end(_ token: Int?) async
}

struct NoBackgroundTasks: BackgroundTasking {
    func begin(onExpire: @escaping @Sendable () -> Void) async -> Int? { nil }
    func end(_ token: Int?) async {}
}

/// The offline queue: on disk, bounded by count, bytes and age, sending one
/// report at a time and acting on each answer as the contract's table says
/// (`ResponsePolicy`).
actor ReportQueue {
    struct Limits: Sendable, Equatable {
        var maxReports: Int = 20
        var maxBytes: Int = 150 * 1024 * 1024
        var maxAge: TimeInterval = 7 * 24 * 60 * 60
    }

    nonisolated let events: AsyncStream<KeroseenReportEvent>
    private let sink: AsyncStream<KeroseenReportEvent>.Continuation

    private let directory: URL
    private let client: APIClient
    private let limits: Limits
    private let now: @Sendable () -> Date
    private let random: @Sendable () -> Double
    private let background: BackgroundTasking
    /// Off in tests, which step the queue with `processDue()`.
    private let autoSchedule: Bool

    private(set) var reports: [QueuedReport] = []
    /// A report's files couldn't be read at the last load (the app was
    /// launched before the device's first unlock): they're loaded again later.
    private(set) var locked = false
    private(set) var paused = false
    private(set) var networkAllowed = true
    private var processing = false
    private var sendingID: UUID?
    private var processTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?

    init(directory: URL,
         client: APIClient,
         limits: Limits = Limits(),
         now: @escaping @Sendable () -> Date = { Date() },
         random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) },
         background: BackgroundTasking = NoBackgroundTasks(),
         autoSchedule: Bool = true) {
        self.directory = directory
        self.client = client
        self.limits = limits
        self.now = now
        self.random = random
        self.background = background
        self.autoSchedule = autoSchedule
        (events, sink) = AsyncStream.makeStream(of: KeroseenReportEvent.self)
    }

    // MARK: Loading

    /// Reads the queue from disk (at start, off the main thread), adding the
    /// reports it doesn't have. Only a report whose record is missing or
    /// broken is deleted: one that can't be read yet (before the device's
    /// first unlock its files can't be opened) stays, for the next load.
    func load() {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let entries = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var loaded = reports
        locked = false
        for folder in entries {
            let name = folder.lastPathComponent
            if name.hasPrefix(".") {
                try? fm.removeItem(at: folder) // half-written by a crash
                continue
            }
            if loaded.contains(where: { $0.id.uuidString == name }) { continue }
            var data = Data()
            do { data = try Data(contentsOf: folder.appendingPathComponent("meta.json")) } catch {
                // Only a missing record, or an entry not named as a report is
                // (a stray file, say), is broken; any other error is a lock.
                if (error as NSError).code != NSFileReadNoSuchFileError, UUID(uuidString: name) != nil {
                    locked = true
                    continue
                }
            }
            guard var report = try? JSONDecoder().decode(QueuedReport.self, from: data),
                  fm.fileExists(atPath: folder.appendingPathComponent("data.json").path) else {
                try? fm.removeItem(at: folder)
                if let id = UUID(uuidString: name) { sink.yield(.dropped(reportID: id, reason: .unreadable)) }
                continue
            }
            if report.waiting == .quiet { report.waiting = .none }
            // Oldest first. A sort of these would be 4 KB of code for 20 reports.
            let at = loaded.firstIndex { $0.createdAt > report.createdAt } ?? loaded.endIndex
            loaded.insert(report, at: at)
        }
        reports = loaded
        expireOld()
    }

    // MARK: Adding

    /// Writes a report to disk and starts sending it.
    @discardableResult
    func enqueue(_ prepared: PreparedReport) throws -> QueuedReport {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = prepared.id
        let staging = directory.appendingPathComponent(".tmp-\(id.uuidString)", isDirectory: true)
        let final = folder(id)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            var bytes = 0
            let json = try WireJSON.encoder().encode(prepared.input)
            try json.writeProtected(to: staging.appendingPathComponent("data.json"))
            bytes += json.count

            var screenshot: StoredFile?
            if let jpeg = prepared.screenshotJPEG {
                try jpeg.writeProtected(to: staging.appendingPathComponent("screenshot.jpg"))
                bytes += jpeg.count
                screenshot = StoredFile(file: "screenshot.jpg", filename: "screenshot.jpg", contentType: "image/jpeg")
            }

            var video: StoredFile?
            if let url = prepared.videoURL {
                try fm.moveItem(at: url, to: staging.appendingPathComponent("video.mp4"))
                bytes += fileSize(staging.appendingPathComponent("video.mp4"))
                video = StoredFile(file: "video.mp4", filename: "recording.mp4", contentType: "video/mp4")
            }
            var audio: StoredFile?
            if let url = prepared.audioURL {
                try fm.moveItem(at: url, to: staging.appendingPathComponent("audio.m4a"))
                bytes += fileSize(staging.appendingPathComponent("audio.m4a"))
                audio = StoredFile(file: "audio.m4a", filename: "voice.m4a", contentType: "audio/mp4")
            }
            var attachments: [StoredFile] = []
            for (index, attachment) in prepared.attachments.prefix(5).enumerated() {
                let file = "attachment-\(index)"
                try attachment.data.writeProtected(to: staging.appendingPathComponent(file))
                bytes += attachment.data.count
                attachments.append(StoredFile(file: file, filename: attachment.filename, contentType: attachment.contentType))
            }

            let created = now()
            let report = QueuedReport(id: id, createdAt: created, attempts: 0, nextAttemptAt: created, waiting: .none,
                                      videoDropped: false, screenshot: screenshot, video: video, audio: audio,
                                      attachments: attachments, bytes: bytes)
            try JSONEncoder().encode(report).writeProtected(to: staging.appendingPathComponent("meta.json"))
            try? fm.removeItem(at: final)
            try fm.moveItem(at: staging, to: final)

            reports.append(report)
            sink.yield(.queued(reportID: id))
            enforceBounds(keeping: id)
            kick()
            return report
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    // MARK: Switches

    /// From `NWPathMonitor` (and the Wi-Fi-only option), and nil, as it is,
    /// when the app comes to the foreground. When the network comes back,
    /// reports waiting for it are tried at once; so are those that couldn't be
    /// read before.
    func setNetworkAllowed(_ value: Bool?) {
        let allowed = value ?? networkAllowed
        let cameBack = allowed && !networkAllowed
        networkAllowed = allowed
        if cameBack {
            let t = now()
            for i in reports.indices where reports[i].waiting == .network {
                reports[i].nextAttemptAt = t
            }
        }
        if allowed {
            if locked {
                load()
                if let newest = reports.last { enforceBounds(keeping: newest.id) }
            }
            kick()
        } else { wakeTask?.cancel() }
    }

    /// Quiet mode (`401`, or `enabled: false`): nothing is sent.
    func setPaused(_ value: Bool) {
        paused = value
        if value {
            wakeTask?.cancel()
        } else {
            kick()
        }
    }

    // MARK: Sending

    /// Starts processing if it isn't running.
    func kick() {
        guard autoSchedule, processTask == nil else { return }
        processTask = Task { [weak self] in
            await self?.processDue()
            await self?.processingFinished()
        }
    }

    private func processingFinished() {
        processTask = nil
        scheduleWake()
    }

    /// Sends every report that is due, one at a time, then returns.
    func processDue() async {
        guard !processing else { return }
        expireOld()
        guard !paused, networkAllowed, nextDue() != nil else { return }
        processing = true
        let token = await background.begin(onExpire: { [weak self] in
            Task { await self?.cancelInFlight() }
        })
        while !paused, networkAllowed, !Task.isCancelled, let report = nextDue() {
            await send(report)
        }
        await background.end(token)
        processing = false
    }

    private func cancelInFlight() {
        processTask?.cancel()
    }

    private func nextDue() -> QueuedReport? {
        let t = now()
        // Earliest due first; oldest first among equals, so reports go in order.
        return reports.filter { $0.nextAttemptAt <= t }.min {
            ($0.nextAttemptAt, $0.createdAt) < ($1.nextAttemptAt, $1.createdAt)
        }
    }

    private func send(_ queued: QueuedReport) async {
        var report = queued
        let dir = folder(report.id)
        report.attempts += 1
        sendingID = report.id
        defer { sendingID = nil }
        sink.yield(.sending(reportID: report.id, attempt: report.attempts))

        let body = dir.appendingPathComponent("body.multipart")
        let form: MultipartForm
        do {
            form = try buildForm(report, in: dir)
        } catch {
            remove(report.id, reason: .unreadable) // its files are gone
            return
        }
        do {
            try form.write(to: body)
        } catch {
            // Most likely a full disk: try again later rather than lose it.
            try? FileManager.default.removeItem(at: body)
            let delay = Backoff.delay(attempt: report.attempts, random: random())
            report.nextAttemptAt = now().addingTimeInterval(delay)
            report.waiting = .server
            save(report)
            sink.yield(.willRetry(reportID: report.id, after: delay))
            return
        }
        let result = await client.uploadReport(bodyFile: body, contentType: form.contentType, idempotencyKey: report.id)
        try? FileManager.default.removeItem(at: body)
        guard reports.contains(where: { $0.id == report.id }) else { return } // evicted meanwhile

        let t = now()
        switch ResponsePolicy.decide(result, hasVideo: report.hasVideo, now: t) {
        case let .sent(created):
            try? FileManager.default.removeItem(at: dir)
            reports.removeAll { $0.id == report.id }
            let sent = created.map { KeroseenSentReport(id: $0.id, number: $0.publicNumber, createdAt: $0.createdAt) }
            sink.yield(.sent(reportID: report.id, report: sent))
        case let .drop(reason):
            remove(report.id, reason: reason)
        case .goQuiet:
            paused = true
            report.waiting = .quiet
            report.nextAttemptAt = t
            save(report)
            sink.yield(.paused(reportID: report.id))
        case .retryWithoutVideo:
            dropVideo(&report, in: dir)
            report.nextAttemptAt = t
            report.waiting = .none
            save(report)
            sink.yield(.willRetry(reportID: report.id, after: 0))
        case let .retryAfter(seconds):
            report.nextAttemptAt = t.addingTimeInterval(seconds)
            report.waiting = .rateLimit
            save(report)
            sink.yield(.willRetry(reportID: report.id, after: seconds))
        case .retryWithBackoff:
            let delay = Backoff.delay(attempt: report.attempts, random: random())
            report.nextAttemptAt = t.addingTimeInterval(delay)
            if case .failure = result { report.waiting = .network } else { report.waiting = .server }
            save(report)
            sink.yield(.willRetry(reportID: report.id, after: delay))
        }
    }

    func buildForm(_ report: QueuedReport, in dir: URL) throws -> MultipartForm {
        var form = MultipartForm()
        let data = try Data(contentsOf: dir.appendingPathComponent("data.json"))
        guard let json = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        form.parts.append(.field(name: "data", value: json))
        func file(_ name: String, _ stored: StoredFile) throws {
            let url = dir.appendingPathComponent(stored.file)
            guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileNoSuchFile) }
            form.parts.append(.file(name: name, filename: stored.filename, contentType: stored.contentType, url: url))
        }
        if let screenshot = report.screenshot { try file("screenshot", screenshot) }
        if report.hasVideo, let video = report.video { try file("video", video) }
        if let audio = report.audio { try file("audio", audio) }
        for attachment in report.attachments { try file("attachments", attachment) }
        return form
    }

    /// `413`: take the recording out (and its length out of `data`) and try once more.
    private func dropVideo(_ report: inout QueuedReport, in dir: URL) {
        if let video = report.video {
            let url = dir.appendingPathComponent(video.file)
            report.bytes -= fileSize(url)
            try? FileManager.default.removeItem(at: url)
        }
        report.videoDropped = true
        let dataURL = dir.appendingPathComponent("data.json")
        if let data = try? Data(contentsOf: dataURL), var input = try? JSONDecoder().decode(AppReportInput.self, from: data) {
            input.recordingSeconds = nil
            if let json = try? WireJSON.encoder().encode(input) { try? json.writeProtected(to: dataURL) }
        }
    }

    // MARK: Bounds

    private func enforceBounds(keeping newID: UUID) {
        while reports.count > limits.maxReports || reports.reduce(0, { $0 + $1.bytes }) > limits.maxBytes {
            guard let oldest = reports.first(where: { $0.id != sendingID && $0.id != newID }) ?? reports.first(where: { $0.id != sendingID }) else { break }
            remove(oldest.id, reason: .queueFull)
        }
    }

    private func expireOld() {
        let cutoff = now().addingTimeInterval(-limits.maxAge)
        for report in reports where report.createdAt < cutoff && report.id != sendingID {
            remove(report.id, reason: .expired)
        }
    }

    private func remove(_ id: UUID, reason: KeroseenDropReason) {
        try? FileManager.default.removeItem(at: folder(id))
        reports.removeAll { $0.id == id }
        sink.yield(.dropped(reportID: id, reason: reason))
    }

    // MARK: Scheduling

    private func scheduleWake() {
        wakeTask?.cancel()
        guard autoSchedule, !paused, networkAllowed, let next = reports.map(\.nextAttemptAt).min() else { return }
        let delay = max(0.25, next.timeIntervalSince(now()))
        wakeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.kick()
        }
    }

    // MARK: Disk

    private func folder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }

    private func save(_ report: QueuedReport) {
        if let i = reports.firstIndex(where: { $0.id == report.id }) { reports[i] = report }
        if let data = try? JSONEncoder().encode(report) {
            try? data.writeProtected(to: folder(report.id).appendingPathComponent("meta.json"))
        }
    }

    private func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    var totalBytes: Int { reports.reduce(0) { $0 + $1.bytes } }
}
