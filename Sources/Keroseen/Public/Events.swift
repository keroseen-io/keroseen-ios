import Foundation

/// A report keroseen accepted.
public struct KeroseenSentReport: Sendable, Equatable {
    /// The report's id in keroseen.
    public let id: String
    /// Its number on the board (`#123`).
    public let number: Int
    /// When the API saved it (ISO 8601).
    public let createdAt: String
}

/// What happens to a report after the reporter taps Send (or after a
/// silent `Keroseen.report(...)`). Every report starts with `queued` and
/// ends with `sent` or `dropped`, unless it's still waiting when the app
/// closes, in which case it carries on at the next launch.
public enum KeroseenReportEvent: Sendable, Equatable {
    /// Saved to the on-disk queue. `reportID` is also its `Idempotency-Key`.
    case queued(reportID: UUID)
    /// An upload attempt started (1 for the first).
    case sending(reportID: UUID, attempt: Int)
    /// keroseen has it.
    case sent(reportID: UUID, report: KeroseenSentReport?)
    /// Not received (offline, server error, rate limit): it'll try again.
    case willRetry(reportID: UUID, after: TimeInterval)
    /// It won't be sent. See the reason.
    case dropped(reportID: UUID, reason: KeroseenDropReason)
    /// The API refused the project key or bundle ID (`401`). The SDK has
    /// gone quiet; the report stays on disk and is tried at the next launch.
    case paused(reportID: UUID)

    public var reportID: UUID {
        switch self {
        case let .queued(id), let .sending(id, _), let .sent(id, _), let .willRetry(id, _), let .dropped(id, _), let .paused(id):
            return id
        }
    }
}

/// Why the reporter opened (or the app sent) a report.
public enum KeroseenTrigger: String, Sendable {
    case shake
    case floatingButton
    case screenshot
    case showReporter
    case silent
}
