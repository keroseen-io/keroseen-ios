import UIKit

/// A media file made for a report (a voice note or a recording).
struct MediaClip: Equatable, Sendable {
    var url: URL
    var seconds: Double
}

/// What the reporter leaves in at the check-before-send step.
struct Inclusions: Equatable, Sendable {
    var screenshot = true
    var note = true
    var voice = true
    var recording = true
    var device = true
    var trail = true
    var network = true
    var logs = true
    /// Off until the reporter switches it on (required reason `7D9E.1`).
    var disk = false
}

/// Everything known about the app and device when the reporter reviews.
struct ContextSnapshot: Sendable {
    var appContext: AppContext
    var trail: [ReproStep]
    var network: [NetworkRequest]
    var logs: [AppLogLine]
    var diskFreeMb: Int?
    var reporter: IdentityStore.Reporter
    var networkBodies: Bool
}

/// Builds the `data` part from a report's parts and the reporter's
/// switches. Pure, so each switch is unit-tested.
enum ReportBuilder {
    struct Parts: Sendable {
        var note: String
        var severity: AppReportInput.Severity?
        var screenName: String
        var screenTitle: String?
        var context: ContextSnapshot
        var guestToken: String?
        var voice: MediaClip?
        var recording: MediaClip?
    }

    static func input(_ parts: Parts, include: Inclusions) -> AppReportInput {
        let c = parts.context
        var app = include.device ? c.appContext : minimalContext(c.appContext)
        app.diskFreeMb = include.disk ? c.diskFreeMb : nil
        let note = include.note ? parts.note.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return AppReportInput(
            comment: note,
            severity: parts.severity,
            screenName: parts.screenName,
            screenTitle: parts.screenTitle,
            authorName: c.reporter.name,
            authorEmail: c.reporter.email,
            guestToken: parts.guestToken,
            appContext: app,
            screenTrail: include.trail && !c.trail.isEmpty ? c.trail : nil,
            networkLog: include.network && !c.network.isEmpty ? (c.networkBodies ? c.network : c.network.map(withoutBodies)) : nil,
            appLogs: include.logs && !c.logs.isEmpty ? c.logs : nil,
            recordingSeconds: include.recording ? parts.recording.map { rounded($0.seconds) } : nil,
            voiceSeconds: include.voice ? parts.voice.map { rounded($0.seconds) } : nil
        ).fitted()
    }

    /// Bodies go only when the project's `network_bodies` is on.
    static func withoutBodies(_ call: NetworkRequest) -> NetworkRequest {
        var c = call
        c.requestBody = nil
        c.responseBody = nil
        return c
    }

    /// "Device and app" switched off: the fields the contract requires stay
    /// (app version, iOS version, screen size, so the screenshot can be
    /// shown in a phone frame); the model becomes just "iPhone" or "iPad";
    /// everything else is null.
    static func minimalContext(_ c: AppContext) -> AppContext {
        var out = c
        out.deviceModel = c.deviceModel.hasPrefix("iPad") ? "iPad" : (c.deviceModel.hasPrefix("iPod") ? "iPod" : "iPhone")
        out.locale = nil
        out.orientation = nil
        out.networkType = nil
        out.batteryLevel = nil
        out.lowPowerMode = nil
        out.memoryFreeMb = nil
        out.diskFreeMb = nil
        out.deviceProfile = nil
        return out
    }

    private static func rounded(_ seconds: Double) -> Double {
        (seconds * 10).rounded() / 10
    }
}

/// One report being made in the sheet.
@MainActor
final class ReportDraft: ObservableObject {
    let id = UUID()
    let trigger: KeroseenTrigger
    let capture: ScreenCapture.Frame
    let screen: ScreenTrail.Screen
    let settings: EffectiveSettings
    let accent: UIColor

    @Published var annotated: UIImage?
    /// The text size, which the sheet's controller keeps up to date.
    @Published var textSize = UIApplication.shared.preferredContentSizeCategory
    var markup = MarkupDocument()
    @Published var note = ""
    @Published var voice: MediaClip?
    @Published var recording: MediaClip?
    @Published var include = Inclusions()
    @Published var context: ContextSnapshot
    @Published var sending = false

    init(trigger: KeroseenTrigger, capture: ScreenCapture.Frame, screen: ScreenTrail.Screen, settings: EffectiveSettings, accent: UIColor, context: ContextSnapshot) {
        self.trigger = trigger
        self.capture = capture
        self.screen = screen
        self.settings = settings
        self.accent = accent
        self.context = context
    }

    var image: UIImage { annotated ?? capture.image }
    var hasMarkup: Bool { annotated != nil }
    /// The note as the API will see it (tags stripped, trimmed).
    private var noteText: String { WireLimits.stripTags(note).trimmingCharacters(in: .whitespacesAndNewlines) }
    var canReview: Bool { !noteText.isEmpty || voice != nil }
    /// The API takes an empty note only with a voice note, so one of the
    /// two has to stay in.
    var canSend: Bool {
        (include.note && !noteText.isEmpty) || (include.voice && voice != nil)
    }
    var hasContent: Bool { canReview || recording != nil || hasMarkup }

    func parts(guestToken: String?) -> ReportBuilder.Parts {
        ReportBuilder.Parts(note: note, severity: nil, screenName: screen.name, screenTitle: screen.title,
                            context: context, guestToken: guestToken, voice: voice, recording: recording)
    }
}
