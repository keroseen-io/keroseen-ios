import UIKit
import XCTest
@testable import Keroseen

/// The report sheet's text: what "See everything that's sent" shows, and
/// colours that small text can be read in.
@MainActor
final class SheetTests: XCTestCase {
    // MARK: What's sent

    func testTheDeviceProfileShowsItsRanges() {
        var a = WireEncodingTests.context()
        a.deviceProfile = [
            ["seconds_ago": 10, "memory_free_mb": 905, "thermal_level": 0],
            ["seconds_ago": 5, "memory_free_mb": 812, "thermal_level": 1],
            ["seconds_ago": 0, "thermal_level": 1],
        ]
        let lines = DetailsView.deviceLines(a)
        XCTAssertTrue(lines.contains("Over the last minute, 3 readings:"), "\(lines)")
        XCTAssertTrue(lines.contains("  812–905 MB memory free"), "\(lines)")
        XCTAssertTrue(lines.contains("  Heat: nominal to fair"), "\(lines)")
    }

    func testOneReadingOrNoMemory() {
        // The Simulator has no free-memory figure; heat that didn't change is one word.
        var a = WireEncodingTests.context()
        a.deviceProfile = [["seconds_ago": 0, "thermal_level": 2]]
        let lines = DetailsView.deviceLines(a)
        XCTAssertTrue(lines.contains("Over the last minute, 1 reading:"), "\(lines)")
        XCTAssertTrue(lines.contains("  Heat: serious"), "\(lines)")
        XCTAssertFalse(lines.contains { $0.hasPrefix("  ") && $0.contains("MB") }, "no memory range without readings of it")
        a.deviceProfile = [["seconds_ago": 5, "memory_free_mb": 640, "thermal_level": 3], ["seconds_ago": 0, "memory_free_mb": 640, "thermal_level": 9]]
        let same = DetailsView.deviceLines(a)
        XCTAssertTrue(same.contains("  640 MB memory free"), "\(same)")
        XCTAssertTrue(same.contains("  Heat: critical"), "an unknown level is read as the highest: \(same)")
        a.deviceProfile = nil
        XCTAssertFalse(DetailsView.deviceLines(a).contains { $0.contains("last minute") }, "no profile, no line")
    }

    func testTheDeviceFieldsAreFromTheStringsTable() {
        var a = WireEncodingTests.context()
        a.lowPowerMode = true
        a.memoryFreeMb = 900 // under 1,000, which the locale may group
        a.diskFreeMb = 512
        let lines = DetailsView.deviceLines(a)
        XCTAssertTrue(lines.contains("Low Power Mode"), "\(lines)")
        XCTAssertTrue(lines.contains("900 MB memory free"), "\(lines)")
        XCTAssertTrue(lines.contains("512 MB storage free"), "\(lines)")
        for key in ["details.device.lowpower", "details.device.memory", "details.device.storage", "details.profile", "details.profile.memory",
                    "details.profile.heat", "details.profile.heat.one", "thermal.nominal", "thermal.fair", "thermal.serious", "thermal.critical"] {
            XCTAssertNotEqual(L10n.string(key), key, "\(key) is in Localizable.strings")
        }
        XCTAssertEqual(L10n.count("count.readings", 13), "13 readings")
    }

    // MARK: The check step

    func testTheCheckStepsVoiceRowSaysItsTurnedIntoTextOnlyWhereKeroseenDoesIt() {
        let frame = ScreenCapture.Frame(image: ScreenCapture.placeholder(size: CGSize(width: 4, height: 4)), masks: [], failedClosed: false)
        let actions = ReportActions(cancel: {}, markUp: {}, record: {}, removeRecording: {}, removeVoice: {}, review: {}, send: {})
        func rows(_ settings: EffectiveSettings, voice: Bool = true) -> [ReviewView.Row] {
            let draft = ReportDraft(trigger: .showReporter, capture: frame, screen: .init(name: "Home", title: nil, at: Date()),
                                    settings: settings, accent: .blue, context: ReportBuilderTests.sampleParts().context)
            if voice { draft.voice = MediaClip(url: URL(fileURLWithPath: "/v.m4a"), seconds: 3) }
            return ReviewView(draft: draft, actions: actions, text: .large, back: {}, details: {}).rows
        }
        let title = L10n.format("review.voice", Duration.clock(3))
        var settings = EffectiveSettings.resolve(state: .active(.fallback), options: .init(), channel: .debug, microphoneDeclared: true)
        // Production, or an API from before voice_transcription: the row, with nothing under its title.
        let off = rows(settings).first { $0.title == title }
        XCTAssertNotNil(off, "a voice note has its row")
        XCTAssertNil(off?.detail, "nothing said about turning it into text")
        XCTAssertFalse(rows(settings).contains { $0.detail == L10n.string("review.voice.detail") })
        // Staging: the line.
        settings.voiceTranscription = true
        XCTAssertEqual(rows(settings).first { $0.title == title }?.detail, "Turned into text by AI after it's sent")
        // No voice note, no row, either way.
        XCTAssertFalse(rows(settings, voice: false).contains { $0.title == title })
    }

    func testTheVoiceNoteIsSaidToBeTurnedIntoTextOnlyWhereKeroseenDoesIt() {
        var settings = EffectiveSettings.resolve(state: .active(.fallback), options: .init(), channel: .debug, microphoneDeclared: true)
        XCTAssertNil(ReviewView.voiceDetail(settings), "production, or an API from before voice_transcription: nothing said")
        settings.voiceTranscription = true
        XCTAssertEqual(ReviewView.voiceDetail(settings), "Turned into text by AI after it's sent")
        XCTAssertNotEqual(L10n.string("review.voice.detail"), "review.voice.detail", "review.voice.detail is in Localizable.strings")
    }

    // MARK: Contrast

    /// WCAG contrast of `color` drawn over `background` (both sRGB).
    private func contrast(_ color: UIColor, on background: UIColor) -> CGFloat {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (br, bg, bb, ba): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        background.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func luminance(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGFloat { 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b) }
        let over = luminance(r * a + br * (1 - a), g * a + bg * (1 - a), b * a + bb * (1 - a))
        return Contrast.ratio(over, luminance(br, bg, bb))
    }

    func testSmallSecondaryTextMeetsAAInLightAndDark() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            for level in [UIUserInterfaceLevel.base, .elevated] {
                let traits = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: style), UITraitCollection(userInterfaceLevel: level)])
                // The sheet's grouped background, and its cards.
                for background in [UIColor.systemGroupedBackground, .secondarySystemGroupedBackground] {
                    let bg = background.resolvedColor(with: traits)
                    let quiet = contrast(Theme.quietText.resolvedColor(with: traits), on: bg)
                    let body = contrast(UIColor.label.resolvedColor(with: traits), on: bg)
                    XCTAssertGreaterThanOrEqual(quiet, 4.5, "\(style.rawValue) \(level.rawValue) on \(bg)")
                    XCTAssertLessThan(quiet, body * 0.6, "quieter than body text: \(style.rawValue) \(level.rawValue)")
                }
            }
        }
        // Why: the system's secondary label is under AA for small text in light mode.
        let light = UITraitCollection(userInterfaceStyle: .light)
        XCTAssertLessThan(contrast(UIColor.secondaryLabel.resolvedColor(with: light), on: .white), 4.5)
    }
}
