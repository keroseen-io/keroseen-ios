import Foundation

/// Why a report was dropped rather than sent.
public enum KeroseenDropReason: Sendable, Equatable {
    /// `400`: the API refused the report as invalid.
    case invalid(code: String?)
    /// `402 feedback_limit`: the plan's monthly reports are used up.
    case planLimit
    /// `402 storage_limit`: the organisation's storage is full.
    case storageLimit
    /// `413 upload_too_large`: still too large after the recording was taken out.
    case tooLarge
    /// `415 unsupported_media_type`: a file isn't the type its part needs.
    case unsupportedMedia
    /// Another `4xx` the contract doesn't name (for example `404`).
    case refused(status: Int)
    /// Waited in the queue longer than the queue's maximum age.
    case expired
    /// The queue was full (by count or by size) and this was the oldest.
    case queueFull
    /// Its files were missing or unreadable on disk.
    case unreadable
}

/// What the queue does with one upload's answer. This is the contract's
/// status table, kept as a pure function so every row is unit-tested.
enum UploadDecision: Equatable, Sendable {
    case sent(AppReportCreated?)
    case drop(KeroseenDropReason)
    case goQuiet
    case retryWithoutVideo
    case retryAfter(TimeInterval)
    case retryWithBackoff(reason: String)
}

enum ResponsePolicy {
    /// The `code` of each refusal (`APP_ERROR_CODES` in the API's contract).
    enum Code {
        static let appKeyInvalid = "app_key_invalid"
        static let bundleNotAllowed = "bundle_not_allowed"
        static let invalidReport = "invalid_report"
        static let feedbackLimit = "feedback_limit"
        static let storageLimit = "storage_limit"
        static let uploadTooLarge = "upload_too_large"
        static let unsupportedMediaType = "unsupported_media_type"
        static let rateLimited = "rate_limited"
    }

    /// When `429` comes without a usable `Retry-After`.
    static let defaultRetryAfter: TimeInterval = 60
    /// A `Retry-After` is honoured up to a day.
    static let maxRetryAfter: TimeInterval = 24 * 60 * 60

    static func decide(_ result: HTTPResult, hasVideo: Bool, now: Date = Date()) -> UploadDecision {
        switch result {
        case let .failure(message):
            return .retryWithBackoff(reason: message)
        case let .response(status, retryAfter, body):
            // A refusal is acted on by its `code`; the status is the fallback
            // for answers without one (a proxy, an older API).
            if status >= 400, let code = (try? WireJSON.decoder().decode(APIErrorBody.self, from: body))?.code {
                switch code {
                case Code.invalidReport: return .drop(.invalid(code: code))
                case Code.appKeyInvalid, Code.bundleNotAllowed: return .goQuiet
                case Code.feedbackLimit: return .drop(.planLimit)
                case Code.storageLimit: return .drop(.storageLimit)
                case Code.uploadTooLarge: return hasVideo ? .retryWithoutVideo : .drop(.tooLarge)
                case Code.unsupportedMediaType: return .drop(.unsupportedMedia)
                case Code.rateLimited: return .retryAfter(parseRetryAfter(retryAfter, now: now) ?? defaultRetryAfter)
                default: break
                }
            }
            switch status {
            case 201:
                // Also a replay of the first report (`Idempotency-Replayed: true`).
                return .sent(try? WireJSON.decoder().decode(AppReportCreated.self, from: body))
            case 200:
                // A retry with the same Idempotency-Key returns the first
                // report. A 200 that isn't one is something in front of the
                // API (a captive portal, an access page): try again later.
                if let created = try? WireJSON.decoder().decode(AppReportCreated.self, from: body) {
                    return .sent(created)
                }
                return .retryWithBackoff(reason: "200 without a report")
            case 400:
                let code = (try? WireJSON.decoder().decode(APIErrorBody.self, from: body))?.code
                return .drop(.invalid(code: code))
            case 401:
                return .goQuiet
            case 402:
                return .drop(.planLimit)
            case 413:
                return hasVideo ? .retryWithoutVideo : .drop(.tooLarge)
            case 415:
                return .drop(.unsupportedMedia)
            case 429:
                return .retryAfter(parseRetryAfter(retryAfter, now: now) ?? defaultRetryAfter)
            case 408, 500...599:
                return .retryWithBackoff(reason: "status \(status)")
            case 400...499:
                return .drop(.refused(status: status))
            default:
                // 1xx, 3xx (redirects are refused) and anything odd: the
                // report wasn't received.
                return .retryWithBackoff(reason: "status \(status)")
            }
        }
    }

    /// `Retry-After` as delta-seconds or an HTTP date, clamped to 1 s…1 day.
    static func parseRetryAfter(_ value: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = value?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let seconds = Double(raw), seconds.isFinite, seconds >= 0 {
            return min(max(seconds, 1), maxRetryAfter)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            return min(max(date.timeIntervalSince(now), 1), maxRetryAfter)
        }
        return nil
    }
}

/// Exponential backoff with jitter: 5 s, 10 s, 20 s… up to an hour, each
/// scaled by a random factor between 0.5 and 1 so a fleet of phones coming
/// back online doesn't retry in step.
enum Backoff {
    static let base: TimeInterval = 5
    static let cap: TimeInterval = 60 * 60

    static func delay(attempt: Int, random: Double) -> TimeInterval {
        let exponent = Double(max(0, min(attempt - 1, 20)))
        let raw = min(cap, base * pow(2, exponent))
        let factor = 0.5 + 0.5 * min(max(random, 0), 1)
        return raw * factor
    }
}
