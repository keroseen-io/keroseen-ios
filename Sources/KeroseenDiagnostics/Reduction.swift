import CommonCrypto
import Foundation
import KeroseenDiagnosticsShim

/// One MetricKit payload as the source hands it over (`MXDiagnosticPayload`):
/// its times and hang durations, and its contents, read only once the library
/// knows it wants them.
final class DiagnosticPayload: @unchecked Sendable {
    /// `timeStampBegin` and `timeStampEnd`, as instants: the payload's own
    /// representation has them in local time with no zone, rounded down to the
    /// minute (step 0 of docs/crash-reports.md, in the keroseen repo).
    let begin: Date
    let end: Date
    /// Each hang's `hangDuration` in milliseconds, in the payload's order: its
    /// representation has it as text, in whole seconds ("5 sec").
    let hangs: [Double]
    /// From MetricKit's past payloads at a start, not delivered as it came.
    let past: Bool
    /// `dictionaryRepresentation()`: the graph `jsonRepresentation()` writes
    /// (dictionaries, arrays, strings and numbers), without its limits. Past
    /// 512 levels of nesting, about 250 frames in one thread, the JSON comes
    /// out empty, and JSONSerialization can't read back much less. Throws
    /// `SerializerThrew` if MetricKit raised an Objective-C exception.
    let read: () throws -> [String: Any]?

    init(begin: Date, end: Date, hangs: [Double] = [], past: Bool = false, read: @escaping () throws -> [String: Any]?) {
        self.begin = begin
        self.end = end
        self.hangs = hangs
        self.past = past
        self.read = read
    }

    /// `payload`'s `dictionaryRepresentation()`, sent by the shim inside @try
    /// (`KeroseenDictionaryRepresentation`): MetricKit's serializer raised an
    /// Objective-C exception on the iOS 26.3 Simulator for made-up call stacks
    /// over about 130 frames deep.
    static func dictionary(of payload: AnyObject) throws -> [String: Any]? {
        var thrown: NSString?
        let value = KeroseenDictionaryRepresentation(payload, &thrown)
        if let thrown { throw SerializerThrew(name: thrown as String) }
        return value as? [String: Any]
    }
}

/// MetricKit's serializer raised an Objective-C exception, by its name.
struct SerializerThrew: Error {
    let name: String
}

/// MetricKit's crash and hang reports, reduced to the API's items
/// (`AppDiagnosticItem`): only what docs/crash-reports.md § 5 lists.
///
/// - Threads: each call stack's heaviest path (the most samples at each
///   level; a crash's stack is a single path), innermost frame first, the
///   attributed thread first, then the main thread (the one ending in dyld's
///   `start`), then the rest in MetricKit's order: 8 threads, 128 frames and
///   64 binaries at most. Empty threads, and frames without a binary UUID or
///   an offset and address JavaScript holds exactly, are left out. A report
///   whose attributed thread can't be sent isn't sent: the API would name it
///   from another thread.
/// - Frames: the binary's UUID, `offsetIntoBinaryTextSegment` and `address`
///   as MetricKit gives them. keroseen's resolver reads every frame but the
///   top one as a return address (offset − 1), and an offset of 2^32 or
///   more as a load address, so neither is done here. A hang's add `samples`.
/// - A crash's exception: type, code and signal, the termination reason and
///   the memory region, and an uncaught Objective-C exception's name, class
///   and format string; its composed message only where the project takes
///   it. Every text is scrubbed (`Scrub`). Never the format's arguments.
/// - A hang's duration.
/// - The build and device the report names (it can be an older build than
///   the one sending it), and the time it gives when that's within an hour.
///   Never the pid, the region format or signposts.
///
/// A crash's stack is innermost first (step 0's four). A hang's tree hasn't
/// been seen from a device yet: a path that starts where a thread starts and
/// doesn't end there is reversed, and when both ends or neither say,
/// `callStackPerThread` decides (false: root first, as Sentry reads it).
enum Reduction {
    /// A report: its kind, its client id (the same each time MetricKit hands
    /// the same report over), and its item, nil when nothing in it can be sent.
    typealias Reduced = (kind: DiagnosticKind, id: String, item: [String: Any]?)

    /// The payload's reports that `accept` takes (by kind and pid, before
    /// anything else is read), from its contents, `root`.
    static func items(_ root: [String: Any], of payload: DiagnosticPayload, context host: DiagnosticContext, appImages: [String], composed: Bool,
                      accept: (DiagnosticKind, Int?) -> Bool) -> [Reduced] {
        let window = payload.end.timeIntervalSince(payload.begin)
        let occurredAt = window >= 0 && window <= 60 * 60 ? Diagnostics.iso.string(from: payload.begin) : nil
        func seconds(_ date: Date) -> String { String(Int64(exactly: date.timeIntervalSince1970.rounded(.down)) ?? 0) }
        var out: [Reduced] = []
        for kind in [DiagnosticKind.crash, .hang] {
            let list = root[kind == .crash ? "crashDiagnostics" : "hangDiagnostics"] as? [Any] ?? []
            for (index, entry) in list.enumerated() {
                guard let diagnostic = entry as? [String: Any] else { continue }
                let meta = diagnostic["diagnosticMetaData"] as? [String: Any] ?? [:]
                let pid = meta["pid"] as? Int
                guard accept(kind, pid) else { continue }
                let (threads, images) = threads(diagnostic["callStackTree"] as? [String: Any] ?? [:], appImages: appImages, hang: kind == .hang)
                let id = clientId(kind.rawValue + " " + String(index) + " " + seconds(payload.begin) + " " + seconds(payload.end) + " "
                                  + (pid.map(String.init) ?? "") + " ", threads)
                guard !threads.isEmpty else {
                    out.append((kind, id, nil))
                    continue
                }
                var fields: [String: Any] = [:]
                if kind == .crash {
                    fields["exception"] = exception({ meta[$0] ?? diagnostic[$0] }, composed: composed)
                } else if index < payload.hangs.count, payload.hangs[index].isFinite {
                    fields["hang_duration_ms"] = min(max(payload.hangs[index], 0), 24 * 60 * 60 * 1000)
                }
                out.append((kind, id, Wire.item(clientId: id, kind: kind, context: context(meta, host), occurredAt: occurredAt, images: images,
                                                appImages: appImages, threads: threads, fields: fields)))
            }
        }
        return out
    }

    // MARK: Threads

    /// The tree's threads for the wire, and the binaries their frames name.
    /// None if an attributed thread can't be sent.
    static func threads(_ tree: [String: Any], appImages: [String], hang: Bool) -> (threads: [[String: Any]], images: [String: String]) {
        let rootFirst = tree["callStackPerThread"] as? Bool == false
        var attributed: [[[String: Any]]] = []
        var main: [[[String: Any]]] = []
        var rest: [[[String: Any]]] = []
        var lost = false
        for case let stack as [String: Any] in tree["callStacks"] as? [Any] ?? [] {
            let isAttributed = stack["threadAttributed"] as? Bool == true
            var path = heaviest(stack["callStackRootFrames"])
            guard let first = path.first.map(name), let last = path.last.map(name) else {
                lost = lost || isAttributed
                continue
            }
            // A crash's is innermost first as MetricKit gives it, wherever it's cut.
            if hang, isThreadRoot(first) ? !isThreadRoot(last) || rootFirst : !isThreadRoot(last) && rootFirst { path.reverse() }
            if isAttributed {
                attributed.append(path)
            } else if isEntry(name(path[path.count - 1])) {
                main.append(path)
            } else {
                rest.append(path)
            }
        }
        var images: [String: String] = [:]
        var threads: [[String: Any]] = []
        for (i, path) in (attributed + main + rest).enumerated() where threads.count < DiagnosticLimits.threads {
            var frames: [[String: Any]] = []
            for frame in path where frames.count < DiagnosticLimits.frames {
                guard let uuid = (frame["binaryUUID"] as? String).flatMap(UUID.init(uuidString:))?.uuidString.lowercased(),
                      let offset = frame["offsetIntoBinaryTextSegment"] as? Int, let address = frame["address"] as? Int,
                      offset >= 0, offset <= DiagnosticLimits.safeInteger, address >= 0, address <= DiagnosticLimits.safeInteger else { continue }
                if images[uuid] == nil {
                    // Past the API's 64 binaries, a thread ends at the first frame of another.
                    if images.count == DiagnosticLimits.images { break }
                    images[uuid] = (name(frame) ?? "unknown").cut(DiagnosticLimits.name)
                }
                var wire = Wire.frame(image: uuid, offset: UInt64(offset), address: UInt64(address))
                if hang, let samples = frame["sampleCount"] as? Int, samples > 0 { wire["samples"] = min(samples, 1_000_000) }
                frames.append(wire)
            }
            // Cut short, a thread that starts where the process does would read as
            // root first to the API, which refuses the whole item: left out instead.
            func named(_ f: [String: Any]) -> String? { (f["image"] as? String).flatMap { images[$0] } }
            guard let top = frames.first, let bottom = frames.last,
                  !(isEntry(named(top)) && !isThreadRoot(named(bottom)) && frames.dropFirst().contains(where: { f in appImages.contains { $0 == named(f) } }))
            else {
                lost = lost || i < attributed.count
                continue
            }
            threads.append(Wire.thread(attributed: i < attributed.count, frames: frames))
        }
        return (lost ? [] : threads, images)
    }

    /// The path with the most samples at each level (the first of equals),
    /// from the roots down: a crash's stack has one frame at each.
    static func heaviest(_ roots: Any?) -> [[String: Any]] {
        var path: [[String: Any]] = []
        var level = roots as? [Any]
        while let frames = level {
            var best: [String: Any]?
            var weight = Int.min
            for case let frame as [String: Any] in frames {
                let samples = frame["sampleCount"] as? Int ?? 0
                if samples > weight {
                    best = frame
                    weight = samples
                }
            }
            guard let best else { break }
            path.append(best)
            level = best["subFrames"] as? [Any]
        }
        return path
    }

    static func name(_ frame: [String: Any]) -> String? {
        (frame["binaryName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Where the process starts (dyld's `start`; libdyld's before iOS 15).
    static func isEntry(_ name: String?) -> Bool { name == "dyld" || name == "libdyld.dylib" }

    /// Where a thread starts: the process's entry, or `thread_start`.
    static func isThreadRoot(_ name: String?) -> Bool { isEntry(name) || name == "libsystem_pthread.dylib" }

    // MARK: The rest of the item

    /// A crash's `exception`, from its metadata (`field`), or nil if it has none.
    static func exception(_ field: (String) -> Any?, composed: Bool) -> [String: Any]? {
        var exception: [String: Any] = [:]
        let safe = DiagnosticLimits.safeInteger
        for (key, from, low, high) in [("type", "exceptionType", 0, 255), ("code", "exceptionCode", -safe, safe), ("signal", "signal", 0, 255)] {
            if let value = field(from) as? Int, value >= low, value <= high { exception[key] = value }
        }
        // An uncaught Objective-C exception's, iOS 17 and later: the metadata's
        // `objectiveCexceptionReason`, as MetricKit writes it (its
        // `-[MXCrashDiagnostic toDictionary]`), else `exceptionReason`, the
        // property's name. No device has delivered one yet (step 0's had none).
        let reason = (field("objectiveCexceptionReason") ?? field("exceptionReason")) as? [String: Any]
        for (key, from, max, inReason) in [("termination_reason", "terminationReason", 1000, false), ("vm_region_info", "virtualMemoryRegionInfo", 2000, false),
                                           ("name", "exceptionName", 200, true), ("class_name", "className", 200, true),
                                           ("format_string", "formatString", 1000, true), ("composed_message", "composedMessage", 1000, true)]
        where composed || key != "composed_message" {
            if let text = Scrub.text((inReason ? reason?[from] : field(from)) as? String, max: max) { exception[key] = text }
        }
        return exception.isEmpty ? nil : exception
    }

    /// The build and device the report names, else the running app's. A
    /// report from another build takes MetricKit's TestFlight flag (iOS 17
    /// and later) for its channel, else the running app's, unless that's
    /// TestFlight, which the report says it wasn't (or can't say): unknown.
    static func context(_ meta: [String: Any], _ host: DiagnosticContext) -> DiagnosticContext {
        func text(_ key: String, _ max: Int) -> String? { (meta[key] as? String).flatMap { $0.isEmpty ? nil : $0.cut(max) } }
        var context = host
        context.appVersion = text("appVersion", 64) ?? host.appVersion
        context.appBuild = text("appBuildVersion", 64) ?? host.appBuild
        if context.appVersion != host.appVersion || context.appBuild != host.appBuild {
            context.channel = meta["isTestFlightApp"] as? Bool == true ? "testflight" : host.channel == "testflight" ? "unknown" : host.channel
        }
        context.deviceModel = text("deviceType", 100) ?? host.deviceModel
        // "iPhone OS 26.6.2 (23G90)": the version only, as UIDevice gives it.
        if let os = text("osVersion", 200)?.components(separatedBy: " ").first(where: { $0.first?.isNumber == true }) {
            context.osVersion = os.cut(64)
        }
        return context
    }

    /// A UUID from the report itself (SHA-256, version 8), so the same report
    /// handed over again (`pastDiagnosticPayloads`, the next launch) is the
    /// same item, which the API takes once: its kind, place, times and pid, and
    /// its threads as they're sent (always shallow enough to write, however
    /// deep the tree; their addresses tell two launches' crashes apart).
    static func clientId(_ head: String, _ threads: [[String: Any]]) -> String {
        var data = head.data(using: .utf8) ?? Data()
        data.append((try? JSONSerialization.data(withJSONObject: threads, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data())
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG($0.count), &digest) }
        digest[6] = digest[6] & 0x0F | 0x80
        digest[8] = digest[8] & 0x3F | 0x80
        return NSUUID(uuidBytes: digest).uuidString.lowercased()
    }
}
