import Foundation
import os

/// Where crash and hang reports come from: MetricKit's subscriber
/// (`MetricKitSource`; docs/crash-reports.md in the keroseen repo). The
/// library makes one (`Diagnostics.makeSource`) while the project has crashes
/// or hangs on and the app allows collection, on iOS 16.1 or later (on 16.0 a
/// second MetricKit subscriber in the app can crash it), and stops it,
/// removing its subscriber, as soon as any of that ends. A source hands over
/// each payload as it came, on any thread, even during or after `stop`; the
/// library reduces it (`Reduction`) on its queue and keeps, by their kinds'
/// switches, the reports it hasn't seen from while it was collecting.
protocol DiagnosticSource: AnyObject {
    /// Hands over what MetricKit delivered before (`pastDiagnosticPayloads`,
    /// oldest first), then each payload as it comes.
    func start(deliver: @escaping @Sendable (DiagnosticPayload) -> Void)
    func stop()
}

/// A handled error as `record` read it on the caller's thread.
final class Recorded: Sendable {
    let domain: String
    let code: Int
    let description: String
    let context: String?
    /// Return addresses, innermost first, from the caller of `record` on.
    let addresses: [UInt]
    let at: Date

    init(domain: String, code: Int, description: String, context: String?, addresses: [UInt], at: Date) {
        self.domain = domain
        self.code = code
        self.description = description
        self.context = context
        self.addresses = addresses
        self.at = at
    }
}

/// KeroseenDiagnostics' state and work, on one serial queue: what the project
/// and the app allow, what's waiting in memory and on disk, and sending it.
/// Nothing here runs on the main thread but the host's calls.
final class Diagnostics: @unchecked Sendable {
    /// The app's. Tests swap in their own, and put it back.
    nonisolated(unsafe) static var shared = Diagnostics()

    /// The bits of `HostView.switches`, in core's order
    /// (`AppRemoteConfig.diagnosticsSwitches`).
    enum Switch {
        static let crashes = 1
        static let hangs = 2
        static let handledErrors = 4
        static let exceptionMessages = 8

        static func of(_ kind: DiagnosticKind) -> Int {
            switch kind {
            case .crash: return crashes
            case .hang: return hangs
            case .handled: return handledErrors
            }
        }
    }

    /// Handled errors kept a launch.
    static let perLaunch = 20
    /// A repeat of the same error (domain, code, context and call site) this
    /// soon after it isn't kept again.
    static let repeatWindow: TimeInterval = 60
    /// Files waiting on disk, and how long one waits.
    static let maxFiles = 50
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60
    /// The marks for MetricKit's reports, none of them sent, kept across
    /// launches in `marksFile`, a JSON object (read with `value(forKey:)`: no
    /// key starts with "@"), with `seenKey`, `skipPastKey` and `readingKey`.
    /// Since when each kind (`since.crash`, `since.hang`) has been collected
    /// without a break (seconds since 1970), and the pids of the launches it
    /// was collected in since then (`pids.crash`, the last 8). MetricKit hands
    /// a report over at a later launch, and one from before that is never
    /// sent, so a crash from while the app's users or the project said no
    /// stays unsent once they say yes. A report's time is rounded down to the
    /// minute, so one in the minute collecting began is kept only if its pid
    /// is one of those launches'.
    static let sinceKey = "since."
    static let pidsKey = "pids."
    /// The client ids of the reports MetricKit has handed over, oldest first:
    /// each is kept once, however often it comes (past payloads come again at
    /// each start). The newest 256; the API also takes an id once in 14 days.
    static let seenKey = "seen"
    static let seenMax = 256
    /// A past payload that began at or before this time (seconds since 1970,
    /// rounded up) isn't read: reading one that began then didn't finish (the
    /// app ended inside MetricKit's serializer, or the reduction). Past
    /// payloads come oldest first, so the ones before it were read (and their
    /// reports kept), and newer ones still are. A payload delivered as it comes
    /// is a first hand-over, so it's always read: the one that ended the app
    /// can only come back among the past payloads.
    static let skipPastKey = "skipPast"

    let queue = DispatchQueue(label: "io.keroseen.diagnostics", qos: .utility)
    let folder: URL
    /// The app's answer (`setCollectionAllowed`), kept across launches: "1" or
    /// "0". A file, not the app's preferences, which answer nil for a key
    /// they can't read (a process launched before the device's first unlock)
    /// as for one never set. It has no protection class, so it can be read and
    /// written then, and any error but a missing file means it isn't known.
    let answer: URL
    /// The marks (`sinceKey`): `.marks` in the library's folder, which
    /// backups leave out, kept as the answer is.
    let marksFile: URL
    private let host: Host
    private let configuration: URLSessionConfiguration
    /// Made at the first post, on `queue`: nothing at launch.
    private lazy var session: URLSession = {
        let c = configuration
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 5 * 60
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c, delegate: RefuseRedirects(), delegateQueue: nil)
    }()
    private let symbolizer = Symbolizer()
    /// MetricKit's subscriber. Tests put in their own, or none.
    var makeSource: (() -> DiagnosticSource)? = { MetricKitSource() }
    /// Whether this iOS may have the subscriber (16.1 or later). Tests play an older one.
    var subscribes: Bool = {
        if #available(iOS 16.1, *) { return true }
        return false
    }()
    /// A new item waits this long for others to go in the same post.
    var gather: TimeInterval = 2

    // Everything below is on `queue`.
    private(set) var started = false
    private var requireConsent = false
    private var allowed: Bool?
    /// The answer was read, or there's none, or the app has given one since.
    private var answerKnown = false
    /// The marks as read (empty if there were none), nil until they can be.
    private(set) var marks: NSMutableDictionary?
    /// The app said no (`setAllowed(false)`): at the next pass over the marks,
    /// which may be once they can be read, `since` and `pids` go.
    private var stopped = false
    /// What the app allows: its answer, else what `requireConsent` says. Nil
    /// while a kept answer or the marks can't be read: nothing is collected,
    /// sent, deleted or marked (a crash from before a "collecting since" made
    /// now would be refused) until they can.
    private var mayCollect: Bool? { answerKnown && marks != nil ? allowed ?? !requireConsent : nil }
    private(set) var view: HostView?
    /// The API refused the key or bundle ID to the library's own post: as
    /// `view.refused`, until core's next view says.
    private var refusedHere = false
    /// Handled errors from before core was ready, decided once it is.
    private var pending: [(Recorded, String?)] = []
    private(set) var recordedThisLaunch = 0
    /// The errors kept lately, for the minute's repeats (20 at most).
    private var lastSeen: [(key: String, at: Date)] = []
    private var appImages: [String]?
    private(set) var source: DiagnosticSource?
    private var task: URLSessionDataTask?
    /// Counts posts, so a cancelled one's answer is known for what it is.
    private var posts = 0
    private var attempt = 0
    private(set) var notBefore: Date?
    /// The one send waiting on a timer, and when it fires.
    private var timer: (item: DispatchWorkItem, at: Date)?
    /// When the send on a timer fires, if one does.
    var nextSend: Date? { timer?.at }
    /// Posts answered (or failed, or cancelled): what tests wait on.
    private(set) var answers = 0
    /// A post is out and not yet answered: a test waits for it before it ends.
    var inFlight: Bool { task != nil }

    init(folder: URL = Diagnostics.standardFolder(), answer: URL = Diagnostics.standardAnswer(), host: Host = .live,
         configuration: URLSessionConfiguration = .ephemeral) {
        self.folder = folder
        self.answer = answer
        marksFile = folder.appendingPathComponent(".marks")
        self.host = host
        self.configuration = configuration
    }

    /// `Application Support/io.keroseen.sdk/diagnostics`, beside core's files.
    static func standardFolder() -> URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("io.keroseen.sdk/diagnostics", isDirectory: true)
    }

    /// `Application Support/io.keroseen.diagnostics.allowed`: beside the SDK's
    /// folder, which backups leave out, so a restored device keeps the answer.
    static func standardAnswer() -> URL {
        standardFolder().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("io.keroseen.diagnostics.allowed")
    }

    // MARK: The app's calls

    func start(requireConsent: Bool) {
        queue.async { [self] in
            guard !started else {
                log("KeroseenDiagnostics.start(requireConsent:) was called more than once; consent is required if any call asks for it.")
                guard requireConsent, !self.requireConsent else { return }
                self.requireConsent = true
                return refresh()
            }
            started = true
            self.requireConsent = requireConsent
            readKept()
            host.connect { [weak self] view in
                guard let self else { return }
                self.queue.async { self.update(view) }
            }
        }
    }

    /// The answer and the marks, each until it's been read: a missing file
    /// is none, any other error means it can't be read yet.
    private func readKept() {
        if !answerKnown {
            do {
                allowed = try String(contentsOf: answer, encoding: .isoLatin1) == "1"
                answerKnown = true
            } catch {
                answerKnown = (error as NSError).code == NSFileReadNoSuchFileError
                if !answerKnown { log("KeroseenDiagnostics can't read the app's answer yet, so it collects nothing until it can.") }
            }
        }
        guard marks == nil else { return }
        do {
            let data = try Data(contentsOf: marksFile)
            // Marks that aren't an object start again: that only refuses more.
            marks = (try? JSONSerialization.jsonObject(with: data, options: .mutableContainers)) as? NSMutableDictionary ?? NSMutableDictionary()
        } catch {
            if (error as NSError).code == NSFileReadNoSuchFileError { marks = NSMutableDictionary() } else {
                log("KeroseenDiagnostics can't read its marks for MetricKit's reports yet, so it collects nothing until it can.")
            }
        }
    }

    /// Written as the answer is, with no protection class, after each change.
    /// Not inlined into its callers.
    @inline(never)
    private func keepMarks() {
        guard let marks, JSONSerialization.isValidJSONObject(marks), let data = try? JSONSerialization.data(withJSONObject: marks) else {
            return log("KeroseenDiagnostics couldn't keep its marks for MetricKit's reports, so they hold for this launch only.")
        }
        makeFolder()
        do { try data.write(to: marksFile, options: [.atomic, .noFileProtection]) } catch {
            log("KeroseenDiagnostics couldn't keep its marks for MetricKit's reports, so they hold for this launch only.")
        }
    }

    func setAllowed(_ value: Bool) {
        queue.async { [self] in
            allowed = value
            answerKnown = true
            do {
                try FileManager.default.createDirectory(at: answer.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Not Data(_.utf8), whose generic copy is 1.3 KB of code.
                try (value ? "1" : "0").data(using: .utf8)?.write(to: answer, options: [.atomic, .noFileProtection])
            } catch { log("KeroseenDiagnostics couldn't keep the app's answer, so it holds for this launch only.") }
            // Deleted even while the marks can't be read: the app's "no" wins,
            // and ends "collecting since" once they're read (`stopped`).
            if !value {
                delete { _ in true }
                stopped = true
            }
            refresh()
        }
    }

    /// Decides on the library's queue, then reads the screen on the main
    /// actor for an error it keeps: at once if this is it, else with one hop,
    /// so an app recording from a loop elsewhere doesn't flood the main thread.
    func record(_ recorded: Recorded) {
        if Thread.isMainThread {
            let screen = MainActor.assumeIsolated { host.screen() }
            return queue.async { if self.admit(recorded) { self.keep(recorded, screen: screen) } }
        }
        queue.async {
            guard self.admit(recorded) else { return }
            DispatchQueue.main.async {
                let screen = MainActor.assumeIsolated { self.host.screen() }
                self.queue.async { self.keep(recorded, screen: screen) }
            }
        }
    }

    // MARK: What's allowed

    /// The kinds that may be collected and sent now: the project's switches,
    /// while the key isn't refused and the app allows collection.
    var on: Int {
        guard let view, !view.refused, !refusedHere, mayCollect == true else { return 0 }
        return view.switches
    }

    /// Each of core's views, and when the app comes to the foreground or the
    /// network returns (with the view as it is): what couldn't be read
    /// before the device's first unlock is read again then.
    private func update(_ view: HostView?) {
        // Core isn't ready yet: what's waiting keeps waiting.
        guard let view else { return }
        self.view = view
        refusedHere = false
        readKept()
        refresh()
    }

    /// Applies the switches: a kind that's off loses what it queued, the
    /// source runs only while crashes or hangs are on, and what's waiting goes.
    private func refresh() {
        guard let mayCollect, let marks else { return }
        let on = self.on
        let reports = on & (Switch.crashes | Switch.hangs) != 0
        // Collecting since (`sinceKey`), and in this launch: unknown until core's
        // ready, unless the app says no.
        if view != nil || !mayCollect {
            let pid = String(ProcessInfo.processInfo.processIdentifier) as NSString
            for kind in [DiagnosticKind.crash, .hang] {
                let since = Self.sinceKey + kind.rawValue, pids = Self.pidsKey + kind.rawValue
                if on & Switch.of(kind) == 0 || stopped, marks.value(forKey: since) != nil {
                    marks.setValue(nil, forKey: since)
                    marks.setValue(nil, forKey: pids)
                    keepMarks()
                }
                guard on & Switch.of(kind) != 0 else { continue }
                if marks.value(forKey: since) == nil {
                    marks.setValue(Date().timeIntervalSince1970, forKey: since)
                    keepMarks()
                }
                guard kind == .crash else { continue }
                let launches = marks.value(forKey: pids) as? NSMutableArray ?? NSMutableArray()
                if !launches.contains(pid) {
                    launches.add(pid)
                    if launches.count > 8 { launches.removeObject(at: 0) }
                    marks.setValue(launches, forKey: pids)
                    keepMarks()
                }
            }
            stopped = false
        }
        if reports { startSource() } else { stopSource() }
        if on == 0 { cancelPost() }
        // Core isn't ready: what's waiting keeps waiting, unless the app
        // doesn't allow collection (a second `start` can require consent).
        // The key or bundle ID is refused: what's queued waits (7 days at
        // most) for a launch the API accepts, and nothing more is collected,
        // unless the app doesn't allow collection, which deletes it all.
        guard let view else {
            if !mayCollect { pending.removeAll() }
            return
        }
        if mayCollect, view.refused || refusedHere { return pending.removeAll() }
        delete { on & Switch.of($0) == 0 }
        let waiting = pending
        pending.removeAll()
        if on & Switch.handledErrors != 0 {
            for (recorded, screen) in waiting { enqueue(recorded, screen: screen) }
        }
        send()
    }

    // MARK: Handled errors

    /// The cheap gates, before the screen is read: started, allowed, the
    /// project's switch, the minute's repeats and the launch's 20.
    private func admit(_ recorded: Recorded) -> Bool {
        guard started, mayCollect == true else { return false }
        if view != nil, on & Switch.handledErrors == 0 { return false }
        let key = recorded.domain + "|" + String(recorded.code) + "|" + (recorded.context ?? "") + "|" + String(recorded.addresses.first ?? 0)
        lastSeen.removeAll { abs(recorded.at.timeIntervalSince($0.at)) >= Self.repeatWindow }
        if lastSeen.contains(where: { $0.key == key }) { return false }
        guard recordedThisLaunch < Self.perLaunch else {
            log("KeroseenDiagnostics keeps 20 handled errors a launch.")
            return false
        }
        lastSeen.append((key, recorded.at))
        recordedThisLaunch += 1
        return true
    }

    /// An admitted error: held until core is ready, else queued. Its switch is
    /// checked again (it may have changed while the screen was read). Not
    /// inlined: a copy in `record`'s closure was 0.4 KB.
    @inline(never)
    private func keep(_ recorded: Recorded, screen: String?) {
        guard view != nil else { return pending.append((recorded, screen)) }
        guard on & Switch.handledErrors != 0 else { return }
        enqueue(recorded, screen: screen)
        schedule(after: gather)
    }

    private func enqueue(_ recorded: Recorded, screen: String?) {
        guard let view else { return }
        let (frames, images) = symbolizer.frames(recorded.addresses)
        guard !frames.isEmpty else { return }
        if appImages == nil { appImages = Symbolizer.appImages() }
        let safe = DiagnosticLimits.safeInteger
        var fields: [String: Any] = [
            "error": Wire.error(domain: (recorded.domain.isEmpty ? "unknown" : recorded.domain).cut(DiagnosticLimits.domain),
                               code: min(max(recorded.code, -safe), safe),
                               description: Scrub.text(recorded.description, max: DiagnosticLimits.description),
                               context: Scrub.text(recorded.context, max: DiagnosticLimits.context)),
        ]
        fields["screen"] = screen.flatMap { $0.isEmpty ? nil : $0.cut(DiagnosticLimits.screen) }
        let item = Wire.item(clientId: UUID().uuidString.lowercased(), kind: .handled, context: view.context,
                             occurredAt: Self.iso.string(from: recorded.at), images: images, appImages: appImages ?? [],
                             threads: [Wire.thread(attributed: true, frames: frames)], fields: fields)
        if let data = Wire.encode(item) { write(data, kind: .handled, at: recorded.at) }
    }

    /// ISO 8601 with milliseconds and `Z`, as core's reports write times.
    nonisolated(unsafe) static let iso: ISO8601DateFormatter = { // used on `queue` only
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    // MARK: The source (MetricKit)

    private func startSource() {
        guard source == nil, let make = makeSource else { return }
        guard subscribes else { return log("Crash and hang reports need iOS 16.1 or later; handled errors still work.") }
        let made = make()
        source = made
        // Reading a payload didn't finish (the app ended inside MetricKit's
        // serializer, where no catch helps, or the reduction): payloads that
        // began at or before that one aren't read again, so it can't end there
        // at every start. Newer ones still are.
        if let marks, let at = marks.value(forKey: Self.readingKey) as? Double {
            marks.setValue(max(marks.value(forKey: Self.skipPastKey) as? Double ?? 0, at), forKey: Self.skipPastKey)
            marks.setValue(nil, forKey: Self.readingKey)
            keepMarks()
            log("Reading a MetricKit payload didn't finish, so payloads from then or before won't be read again.")
        }
        #if DEBUG
        (made as? MetricKitSource)?.log = { [weak self] in self?.log($0) }
        #endif
        made.start { [weak self] payload in
            guard let self else { return }
            self.queue.async { self.deliver(payload) }
        }
    }

    /// While a payload is read and reduced (only then), its `timeStampBegin`,
    /// a mark too: if the app ends there it stays, and the next start skips
    /// payloads from then or before (`skipPastKey`). In the marks rather than
    /// a file of its own: 1.2 KB of code less, for two writes of the marks
    /// (about 10 KB with a full seen list) each time a payload is read.
    static let readingKey = "reading"

    private func stopSource() {
        source?.stop()
        source = nil
    }

    /// A source's payload: its reports from while the library was collecting
    /// them, each once, by its kind's switch now (a payload handed over during
    /// or after `stop` finds them off). The composed message only if the
    /// project takes it now; if it's switched off later, the API drops it.
    private func deliver(_ payload: DiagnosticPayload) {
        let on = self.on
        let at = payload.begin.timeIntervalSince1970
        guard on & (Switch.crashes | Switch.hangs) != 0, let view, let marks else { return }
        // A report from while it was collecting (`sinceKey`): its time is the
        // minute it began, so in the minute collecting began, one of its launches'.
        func since(_ kind: DiagnosticKind) -> Double? {
            guard on & Switch.of(kind) != 0, at.isFinite, let since = marks.value(forKey: Self.sinceKey + kind.rawValue) as? Double,
                  at >= (since / 60).rounded(.down) * 60 else { return nil }
            return since
        }
        // A crash's pid ties it to its launch, which ended with it. A hang's
        // launch went on, so a hang needs a time at or after `since`.
        func accepts(_ kind: DiagnosticKind, _ pid: Int?) -> Bool {
            guard let since = since(kind),
                  at >= since || kind == .crash && pid.map({ (marks.value(forKey: Self.pidsKey + "crash") as? NSArray)?.contains(String($0)) }) == true
            else {
                log("A \(kind.rawValue) report from before KeroseenDiagnostics was collecting them wasn't kept.")
                return false
            }
            return true
        }
        // Not even read if it can't hold one (most of the past payloads at each start).
        guard since(.crash) != nil || since(.hang) != nil else {
            return log("A crash or hang report from before KeroseenDiagnostics was collecting them wasn't kept.")
        }
        guard !payload.past || at > marks.value(forKey: Self.skipPastKey) as? Double ?? 0 else {
            return log("A MetricKit payload from when reading one didn't finish wasn't read.")
        }
        // The marker, with this payload's time, spans only MetricKit's
        // serializer and the reduction. A payload MetricKit can't serialize is
        // dropped, and tried again when it comes again (its reports have no id
        // without their contents).
        let reports: [Reduction.Reduced]
        do {
            // Whole seconds, rounded up: at or after the payload's time.
            marks.setValue(at.rounded(.up), forKey: Self.readingKey)
            keepMarks()
            defer {
                marks.setValue(nil, forKey: Self.readingKey)
                keepMarks()
            }
            guard let root = try payload.read() else { return log("keroseen couldn't read a MetricKit payload.") }
            if appImages == nil { appImages = Symbolizer.appImages() }
            reports = Reduction.items(root, of: payload, context: view.context, appImages: appImages ?? [], composed: on & Switch.exceptionMessages != 0,
                                      accept: accepts)
        } catch {
            return log("MetricKit couldn't write a payload out (\((error as? SerializerThrew)?.name ?? "")), so it was dropped.")
        }
        let seen = marks.value(forKey: Self.seenKey) as? NSMutableArray ?? NSMutableArray()
        let before = seen.count
        var kept = false
        for report in reports where !seen.contains(report.id) {
            guard let item = report.item else {
                seen.add(report.id)
                log("A \(report.kind.rawValue) report from MetricKit had no frame keroseen could send.")
                continue
            }
            // Seen once it's on disk. One that couldn't be written (before the
            // device's first unlock its file can't be made) comes again with
            // the past payloads at the next launch: nothing hands it over again
            // in this one (starting the source again for it didn't fit the
            // footprint budget; RELEASING.md).
            guard let data = Wire.encode(item), write(data, kind: report.kind, at: Date()) else { continue }
            seen.add(report.id)
            kept = true
        }
        if seen.count != before {
            while seen.count > Self.seenMax { seen.removeObject(at: 0) }
            marks.setValue(seen, forKey: Self.seenKey)
            keepMarks()
        }
        if kept { schedule(after: gather) }
    }

    // MARK: The queue on disk

    /// One file per item, its JSON as sent, named `<ms>-<kind>-<uuid>`
    /// so its age and kind come from the name: no file dates are read.
    @discardableResult
    private func write(_ data: Data, kind: DiagnosticKind, at date: Date) -> Bool {
        makeFolder()
        let name = String(Int64(date.timeIntervalSince1970 * 1000)) + "-" + kind.rawValue + "-" + UUID().uuidString
        let written = (try? data.write(to: folder.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
        for old in files().dropLast(Self.maxFiles) { remove(old.name) }
        return written
    }

    /// Each file has its own protection. The folder is excluded from backups,
    /// as core's is (in case core couldn't make its own).
    private func makeFolder() {
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = folder
        try? url.setResourceValues(values)
    }

    /// The queued files, oldest first, with their kinds. A file over 7 days
    /// old, or one that isn't the library's, is deleted on the way.
    func files(now: Date = Date()) -> [(name: String, kind: DiagnosticKind)] {
        var out: [(name: String, kind: DiagnosticKind)] = []
        let all = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // `.marks` is the library's own, not an item.
        for name in (all as NSArray).sortedArray(using: #selector(NSString.compare(_:))) as? [String] ?? [] where !name.hasPrefix(".") {
            let parts = name.components(separatedBy: "-")
            guard parts.count > 2, let ms = Double(parts[0]), let kind = DiagnosticKind(rawValue: parts[1]),
                  now.timeIntervalSince1970 - ms / 1000 < Self.maxAge else {
                remove(name)
                continue
            }
            out.append((name, kind))
        }
        return out
    }

    private func remove(_ name: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }

    private func delete(where kind: (DiagnosticKind) -> Bool) {
        for file in files() where kind(file.kind) { remove(file.name) }
    }

    // MARK: Sending

    /// One send on a timer at a time: the soonest asked for.
    private func schedule(after seconds: TimeInterval) {
        let at = Date().addingTimeInterval(max(seconds, 0))
        if let timer, timer.at <= at { return }
        timer?.item.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.timer = nil
            self?.send()
        }
        timer = (item, at)
        queue.asyncAfter(deadline: .now() + max(seconds, 0), execute: item)
    }

    /// Sends the oldest waiting items the project takes, up to 10 and 256 KB a
    /// post, if nothing's in flight and no wait is due.
    func send() {
        guard task == nil, let view, on != 0 else { return }
        if let notBefore, notBefore > Date() { return schedule(after: notBefore.timeIntervalSinceNow) }
        var items: [Data] = []
        var names: [String] = []
        var bytes = 12 // {"items":[]}
        for file in files() where on & Switch.of(file.kind) != 0 {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(file.name)) else { continue }
            if !items.isEmpty, bytes + data.count + 1 > DiagnosticLimits.postBytes { break }
            items.append(data)
            names.append(file.name)
            bytes += data.count + 1
            if items.count == DiagnosticLimits.itemsPerPost { break }
        }
        guard !items.isEmpty else { return }
        post(items, names: names, trimmed: false, view: view)
    }

    /// `{"items":[…]}` from items already encoded.
    static func body(_ items: [Data]) -> Data {
        var body = #"{"items":["#.data(using: .utf8)!
        for (i, item) in items.enumerated() {
            if i > 0 { body.append(UInt8(ascii: ",")) }
            body.append(item)
        }
        body.append("]}".data(using: .utf8)!)
        return body
    }

    private func post(_ items: [Data], names: [String], trimmed: Bool, view: HostView) {
        var url = view.base
        for part in ["api", "app", "diagnostics"] { url.appendPathComponent(part) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(view.key, forHTTPHeaderField: "X-Keroseen-Key")
        request.setValue(view.bundleId, forHTTPHeaderField: "X-Keroseen-Bundle-Id")
        request.setValue(view.sdk, forHTTPHeaderField: "X-Keroseen-SDK")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Wi-Fi only (the app's `queue.wifiOnly`): not over cellular or a hotspot.
        request.allowsExpensiveNetworkAccess = !view.wifiOnly
        request.httpBody = Self.body(items)
        posts += 1
        let post = posts
        let sent = session.dataTask(with: request) { [weak self] data, response, error in
            let http = response as? HTTPURLResponse
            let noPath = (error as? URLError).map { PostOutcome.isNoPath($0.code) } ?? false
            let outcome = PostOutcome.decide(status: http?.statusCode, retryAfter: http?.value(forHTTPHeaderField: "Retry-After"),
                                             trimmed: trimmed, noPath: noPath)
            guard let self else { return }
            self.queue.async {
                self.answers += 1
                // A post cancelled since (switched off) is over: its files are gone.
                guard self.task != nil, self.posts == post else { return }
                self.task = nil
                self.answered(outcome, data: data, items: items, names: names, view: view)
            }
        }
        task = sent
        sent.resume()
    }

    private func answered(_ outcome: PostOutcome, data: Data?, items: [Data], names: [String], view: HostView) {
        switch outcome {
        case .delete:
            for name in names { remove(name) }
            attempt = 0
            notBefore = nil
            #if DEBUG
            // What the API didn't take, and why (a 202's `dropped`), for the developer.
            let answer = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            if let dropped = answer?["dropped"] as? [Any], !dropped.isEmpty {
                log("keroseen didn't take some diagnostics: \(dropped)")
            } else if answer?["accepted"] == nil {
                log("keroseen refused the diagnostics; they were deleted.")
            }
            #endif
            send()
        case .quiet:
            // Core goes quiet too, and tells the library through the seam; until
            // then nothing more is sent.
            refusedHere = true
            DispatchQueue.main.async { MainActor.assumeIsolated { self.host.refuse() } }
        case .trim:
            post(items.map { Wire.edit($0) { $0["threads"] = ($0["threads"] as? [Any])?.prefix(1).map { $0 } } }, names: names, trimmed: true, view: view)
        case let .wait(seconds):
            notBefore = Date().addingTimeInterval(seconds)
            schedule(after: seconds)
        case let .backoff(atLeast):
            // 5 s doubling to an hour, or longer if the server asks (a 503's
            // Retry-After), so an outage isn't resent every minute.
            attempt += 1
            let delay = max(atLeast, PostOutcome.backoff(attempt: attempt, random: .random(in: 0...1)))
            notBefore = Date().addingTimeInterval(delay)
            schedule(after: delay)
        case .offline:
            // No network, or not on Wi-Fi with `wifiOnly`: tried again within a
            // minute, which costs nothing while the network says no.
            attempt += 1
            let delay = min(60, PostOutcome.backoff(attempt: attempt, random: .random(in: 0...1)))
            notBefore = Date().addingTimeInterval(delay)
            schedule(after: delay)
        }
    }

    private func cancelPost() {
        task?.cancel()
        task = nil
        posts += 1
    }

    // MARK: Debug builds

    /// In debug builds, unless the app turned keroseen's logging off.
    private func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        guard view?.debugLogging ?? true else { return }
        let text = message()
        Logger(subsystem: "io.keroseen.sdk", category: "diagnostics").notice("[keroseen] \(text, privacy: .public)")
        #endif
    }
}

/// Never follows a redirect: a login page in front of an API (Cloudflare
/// Access on staging, a captive portal) isn't mistaken for an answer.
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
