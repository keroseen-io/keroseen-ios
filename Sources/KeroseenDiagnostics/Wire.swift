import Foundation

// What KeroseenDiagnostics sends to `POST /api/app/diagnostics`, key for key:
// `AppDiagnosticItem` in keroseen's `packages/shared/src/types/diagnostics.ts`,
// validated strictly by the API's `packages/api/src/contracts/diagnostics.ts`
// (an unknown key makes the item invalid). Every key is spelled out here.
// Items are built as JSON objects and written by JSONSerialization with
// sorted keys: the form the queue keeps on disk, and a post joins. A nil is
// left out, which the API takes as it takes null. (Codable types cost the
// library about 15 KB more code.) WireTests hold the bytes to a golden copy
// that the API's own schema parses (scripts/check-diagnostics-contract.sh).

/// A diagnostic's kind (`AppDiagnosticKind`): its group's type on the Errors tab.
enum DiagnosticKind: String, CaseIterable, Sendable {
    case crash, hang, handled
}

/// The build and device an item came from (`AppDiagnosticContext`): never the
/// locale, the pid or anything about the person (the API refuses an item with
/// `locale` or `pid`).
struct DiagnosticContext: Sendable {
    var appName: String?
    var appVersion: String
    var appBuild: String
    /// `debug`, `testflight`, `app_store` or `unknown`, as core's reports say.
    var channel: String
    /// The model identifier (`iPhone17,1`), as MetricKit gives it.
    var deviceModel: String
    var osName: String
    var osVersion: String
    var sdkVersion: String
}

enum Wire {
    /// A frame (`AppDiagnosticFrame`): its binary's UUID (a key of the item's
    /// `images`), the offset into that binary, and the address in the process.
    /// A hang's frames (step 7) add `samples`.
    static func frame(image: String, offset: UInt64, address: UInt64) -> [String: Any] {
        ["image": image, "offset": offset, "address": address]
    }

    /// A thread (`AppDiagnosticThread`), its frames innermost first.
    static func thread(attributed: Bool, frames: [[String: Any]]) -> [String: Any] {
        ["attributed": attributed, "frames": frames]
    }

    /// A handled error's `error` (`AppDiagnosticError`): never `userInfo`.
    static func error(domain: String, code: Int, description: String?, context: String?) -> [String: Any] {
        var error: [String: Any] = ["domain": domain, "code": code]
        error["description"] = description
        error["context"] = context
        return error
    }

    /// One item (`AppDiagnosticItem`).
    /// - Parameters:
    ///   - clientId: a UUID, lower case: a retry with it adds nothing.
    ///   - occurredAt: ISO 8601 with an offset (`Z`).
    ///   - images: every binary a frame names, UUID (lower case) → name.
    ///   - appImages: the binaries in the app's bundle: these decide which
    ///     frames are the app's own, for grouping.
    ///   - threads: the attributed one first.
    ///   - fields: the kind's own: a handled error's `error` and `screen`; a
    ///     crash's `exception`, a hang's `hang_duration_ms` (step 7).
    static func item(clientId: String, kind: DiagnosticKind, context: DiagnosticContext, occurredAt: String?, images: [String: String],
                     appImages: [String], threads: [[String: Any]], fields: [String: Any]) -> [String: Any] {
        var app: [String: Any] = ["app_version": context.appVersion, "app_build": context.appBuild, "channel": context.channel,
                                  "device_model": context.deviceModel, "os_name": context.osName, "os_version": context.osVersion,
                                  "sdk_version": context.sdkVersion]
        app["app_name"] = context.appName
        var item: [String: Any] = ["client_id": clientId, "kind": kind.rawValue, "app_context": app, "images": images,
                                   "app_images": appImages, "threads": threads]
        item["occurred_at"] = occurredAt
        item.merge(fields) { $1 }
        return item
    }

    /// The JSON as it's kept and sent: sorted keys, slashes as they are.
    static func encode(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// `item`, changed: for a `413` (only the attributed thread) and a
    /// composed message the project doesn't take. Unchanged if it can't be read.
    static func edit(_ item: Data, _ change: (inout [String: Any]) -> Void) -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: item)) as? [String: Any] else { return item }
        change(&object)
        return encode(object) ?? item
    }
}

/// The API's caps (`APP_DIAGNOSTICS_LIMITS` and the schema's string lengths),
/// counted in UTF-16 code units as JavaScript counts them.
enum DiagnosticLimits {
    static let itemsPerPost = 10
    static let postBytes = 256 * 1024
    static let threads = 8
    static let frames = 128
    static let images = 64
    static let name = 255
    static let domain = 200
    static let description = 1000
    static let context = 200
    static let screen = 200
    /// An integer JavaScript holds exactly.
    static let safeInteger = (1 << 53) - 1
}

extension String {
    /// At most `n` UTF-16 code units, cut between characters.
    func cut(_ n: Int) -> String {
        guard utf16.count > n else { return self }
        var out = ""
        var count = 0
        for ch in self {
            let w = ch.utf16.count
            if count + w > n { break }
            out.append(ch)
            count += w
        }
        return out
    }
}

/// What the library does with one post's answer: the API's table
/// (docs/api-reference.md › iOS crash reports: ingest).
enum PostOutcome: Equatable {
    /// `202`, or a refusal that would be repeated: delete the post's items.
    case delete
    /// `401`: the key or bundle ID is refused. Keep the items (7 days at
    /// most), send nothing, and send core quiet too.
    case quiet
    /// `413`: drop every thread but the attributed one and send once more.
    case trim
    /// `429`: wait as long as `Retry-After` says.
    case wait(TimeInterval)
    /// A `5xx` or `408`: back off, at least as long as its `Retry-After` says.
    case backoff(atLeast: TimeInterval)
    /// No way to the network (offline, or not on Wi-Fi with `wifiOnly`): try
    /// again soon, which costs nothing while there's none.
    case offline

    /// `noPath`: there was no answer because there was no network to send on
    /// (`URLError`'s not-connected codes). Another failure with no answer (DNS,
    /// TLS, a timeout) backs off as a server error does.
    static func decide(status: Int?, retryAfter: String?, trimmed: Bool, noPath: Bool = false) -> PostOutcome {
        guard let status else { return noPath ? .offline : .backoff(atLeast: 0) }
        let after = retryAfter.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }.map { min(max($0, 1), 24 * 60 * 60) }
        switch status {
        case 202: return .delete
        case 401: return .quiet
        case 413: return trimmed ? .delete : .trim
        case 429: return .wait(after ?? 60)
        case 408, 500...599: return .backoff(atLeast: after ?? 0)
        // A 400 (`invalid_diagnostic`), a 404 (an API without the route, or
        // with crash reports off) and the other refusals would come again.
        case 400...499: return .delete
        // Another 2xx, a 1xx or 3xx (redirects are refused): something in front
        // of the API answered, not the API.
        default: return .backoff(atLeast: 0)
        }
    }

    /// Whether a `URLError` means there was no way to the network. A switch,
    /// not a `Set`: a set of codes costs the library a KB more.
    static func isNoPath(_ code: URLError.Code) -> Bool {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive, .networkConnectionLost: return true
        default: return false
        }
    }

    /// 5 s, doubling to an hour, each scaled by 0.5 to 1 so phones coming back
    /// online don't retry together: core's report queue's backoff.
    static func backoff(attempt: Int, random: Double) -> TimeInterval {
        let raw = min(60 * 60, 5 * pow(2, Double(max(0, min(attempt - 1, 20)))))
        return raw * (0.5 + 0.5 * min(max(random, 0), 1))
    }
}
