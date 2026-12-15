import AVFoundation
import SwiftUI
import UIKit
import XCTest
@testable import Keroseen

/// The report flow in its own window, driven through the sheet's actions as
/// its buttons call them: sending and the banner that answers, cancelling,
/// the recording round trip, markup, voice notes, and the draft media each
/// path leaves behind (or doesn't).
@MainActor
final class PresenterTests: XCTestCase {
    private var root: URL!
    private var engine: Engine?
    private var savedConsent: Any?
    private var dismissed: [Bool] = []
    private var submitted: [UUID] = []

    override func setUp() async throws {
        try await super.setUp()
        root = Hosted.temporaryRoot(name)
        HostedAPI.reset()
        savedConsent = UserDefaults.standard.object(forKey: "io.keroseen.recordingConsent")
        UserDefaults.standard.set(true, forKey: "io.keroseen.recordingConsent")
        dismissed = []
        submitted = []
    }

    override func tearDown() async throws {
        Hosted.tearDown(engine)
        engine = nil
        if let savedConsent { UserDefaults.standard.set(savedConsent, forKey: "io.keroseen.recordingConsent") } else { UserDefaults.standard.removeObject(forKey: "io.keroseen.recordingConsent") }
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private func start(_ key: String, file: StaticString = #filePath, line: UInt = #line) async -> Engine {
        let e = await Hosted.startEngine(key: key, root: root, file: file, line: line)
        engine = e
        Keroseen.onDismiss = { [weak self] in self?.dismissed.append($0) }
        Keroseen.onSubmit = { [weak self] in self?.submitted.append($0) }
        return e
    }

    private var drafts: URL { root.appendingPathComponent("drafts", isDirectory: true) }

    private func mediaFile(_ name: String) throws -> URL {
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
        let url = drafts.appendingPathComponent(name)
        try (Data([0, 0, 0, 0x18]) + Data("ftypmp42".utf8) + Data(count: 1000)).write(to: url)
        return url
    }

    private func exists(_ url: URL?) -> Bool { url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    private func button(_ engine: Engine) -> FloatingButtonView? { Hosted.overlayViews(FloatingButtonView.self, engine).first }

    // MARK: Text size and the main button

    /// A text size changed in Settings while the sheet is open reaches it:
    /// the sheet reads it from its draft, which its controller keeps up to date.
    func testTheSheetFollowsATextSizeChangeWhileOpen() async throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("traitOverrides needs iOS 17") }
        let engine = await start(Hosted.key())
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        let draft = sheet.rootView.draft
        sheet.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        await Hosted.wait("the draft to take the larger size") { draft.textSize == .accessibilityExtraExtraExtraLarge }
        sheet.traitOverrides.preferredContentSizeCategory = .large
        await Hosted.wait("and back") { draft.textSize == .large }
        sheet.rootView.actions.cancel()
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }
    }

    /// The main button is told whether it's enabled (not from the
    /// environment): the accent when it is, a grey fill when it isn't.
    func testTheMainButtonLooksDisabledWhenItIs() throws {
        func accentPixels(enabled: Bool) -> Int {
            let content = Button("Send report") {}
                .buttonStyle(PrimaryButtonStyle(accent: Color(red: 0, green: 0, blue: 1), isEnabled: enabled))
                .disabled(!enabled)
                .frame(width: 300)
                .padding()
            let window = UIWindow(windowScene: Hosted.scene)
            window.frame = CGRect(x: 0, y: 0, width: 340, height: 120)
            window.rootViewController = UIHostingController(rootView: content)
            window.isHidden = false
            defer { window.isHidden = true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            return Pixels(image).count(Pixels.isMarkerBlue)
        }
        XCTAssertGreaterThan(accentPixels(enabled: true), 1000, "the accent behind an enabled button")
        XCTAssertEqual(accentPixels(enabled: false), 0, "a grey fill, not the accent, when it's disabled")
    }

    // MARK: Sending

    func testSendingShowsTheAnswerClosesTheSheetAndPutsTheButtonBack() async throws {
        let key = Hosted.key()
        let engine = await start(key)
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        XCTAssertTrue(engine.presenter.isBusy)
        XCTAssertEqual(button(engine)?.isHidden, true, "the floating button hides while the sheet is up")
        let draft = sheet.rootView.draft
        draft.note = "The Pay button stays grey"

        sheet.rootView.actions.send()
        sheet.rootView.actions.send()
        XCTAssertTrue(draft.sending)
        // The answer can come before the sheet has finished closing.
        await Hosted.wait("the answer and the sheet to close") { Hosted.banner(engine) != nil && !engine.presenter.isBusy }
        XCTAssertEqual(Hosted.banner(engine), "Sent. Thank you. Meridian Health's team has your report.")
        XCTAssertEqual(HostedAPI.reportRequests(key).count, 1, "a second tap on Send sends nothing more")
        XCTAssertEqual(HostedAPI.reportRequests(key).first?.data["comment"] as? String, "The Pay button stays grey")
        XCTAssertEqual(submitted, [draft.id])
        XCTAssertEqual(dismissed, [true])
        XCTAssertNil(Hosted.reporterWindow)
        XCTAssertFalse(engine.presenter.isBusy)
        XCTAssertEqual(button(engine)?.isHidden, false, "the floating button is back")
    }

    func testEachAnswerHasItsBanner() async throws {
        let key = Hosted.key()
        HostedAPI.setConfig(HostedAPI.config(name: ""))
        let engine = await start(key)
        let cases: [(HostedAPI.Reply?, String)] = [
            (nil, "Sent. Thank you. The team has your report."),
            (.init(status: 402, json: ["code": "feedback_limit"]), "Couldn't send this report. The team can't take more reports this month."),
            (.init(status: 402, json: ["code": "storage_limit"]), "Couldn't send this report. The team's keroseen storage is full."),
            (.init(status: 400, json: ["code": "invalid_report"]), "Couldn't send this report. keroseen didn't accept it."),
            // Last: the queue tries it again later.
            (.init(status: 503, json: [:]), "Saved for later. It'll finish sending in the background."),
        ]
        for (reply, expected) in cases {
            if let reply { HostedAPI.answerReports(reply) }
            let sheetResult = await Hosted.openReport(engine)
            let sheet = try XCTUnwrap(sheetResult)
            sheet.rootView.draft.note = "Case: \(expected)"
            sheet.rootView.actions.send()
            await Hosted.wait(expected) { Hosted.banner(engine) == expected && !engine.presenter.isBusy }
        }
        XCTAssertEqual(dismissed, Array(repeating: true, count: cases.count), "each was queued, whatever the answer")
    }

    func testA401SaysItCouldntSendAndGoesQuiet() async throws {
        let key = Hosted.key()
        let engine = await start(key)
        HostedAPI.answerReports(.init(status: 401, json: ["code": "bundle_not_allowed"]))
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        sheet.rootView.draft.note = "x"
        sheet.rootView.actions.send()
        await Hosted.wait("the answer") { Hosted.banner(engine) != nil }
        XCTAssertEqual(Hosted.banner(engine), "Couldn't send this report. keroseen didn't accept it.")
        XCTAssertEqual(engine.configState, .quiet)
    }

    func testOfflineItSaysSavedForLaterAtOnce() async throws {
        let key = Hosted.key()
        let engine = await start(key)
        await Hosted.settle(0.3) // the network monitor's first answer
        engine.networkChanged(Hosted.offline)
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        sheet.rootView.draft.note = "No signal in the lift"
        sheet.rootView.actions.send()
        await Hosted.wait("the banner") { Hosted.banner(engine) != nil }
        XCTAssertEqual(Hosted.banner(engine), "Saved for later. It'll send when you're back online.")
        await Hosted.settle(1)
        XCTAssertEqual(Hosted.banner(engine), "Saved for later. It'll send when you're back online.",
                       "offline, it doesn't wait for an answer, so no second banner")
        XCTAssertEqual(dismissed, [true])
    }

    func testAReportThatCantBeSavedSaysSoAndDeletesItsMedia() async throws {
        let key = Hosted.key()
        let engine = await start(key)
        // The queue's folder is a file now: the report can't be written.
        let queue = root.appendingPathComponent("queue", isDirectory: true)
        try FileManager.default.removeItem(at: queue)
        try Data().write(to: queue)

        let sheetResult = await Hosted.openReport(engine)

        let sheet = try XCTUnwrap(sheetResult)
        let draft = sheet.rootView.draft
        draft.note = "x"
        draft.voice = MediaClip(url: try mediaFile("voice-a.m4a"), seconds: 3)
        draft.recording = MediaClip(url: try mediaFile("recording-a.mp4"), seconds: 4)
        sheet.rootView.actions.send()
        await Hosted.wait("the banner") { Hosted.banner(engine) != nil && !engine.presenter.isBusy }
        XCTAssertEqual(Hosted.banner(engine), "Couldn't send this report. keroseen didn't accept it.")
        XCTAssertEqual(dismissed, [false])
        XCTAssertEqual(submitted, [])
        XCTAssertFalse(exists(draft.voice?.url), "unsent media doesn't stay on the device")
        XCTAssertFalse(exists(draft.recording?.url))
        XCTAssertTrue(HostedAPI.reportRequests(key).isEmpty)
    }

    // MARK: Cancelling

    func testCancellingAnEmptyReportClosesAtOnce() async throws {
        let engine = await start(Hosted.key())
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        XCTAssertTrue(engine.presenter.presentationControllerShouldDismiss(try XCTUnwrap(sheet.presentationController)),
                      "a swipe may close an empty report")
        sheet.rootView.actions.cancel()
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }
        XCTAssertNil(sheet.presentedViewController, "nothing was asked")
        XCTAssertEqual(dismissed, [false])
        XCTAssertNil(Hosted.reporterWindow)
    }

    func testCancellingAReportWithContentAsksAndDiscardingDeletesItsMedia() async throws {
        let engine = await start(Hosted.key())
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        let draft = sheet.rootView.draft
        draft.note = "Half a thought"
        let presentation = try XCTUnwrap(sheet.presentationController)
        XCTAssertFalse(engine.presenter.presentationControllerShouldDismiss(presentation), "a swipe can't discard it")

        sheet.rootView.actions.cancel()
        await Hosted.wait("the question") { sheet.presentedViewController is UIAlertController }
        var alert = try XCTUnwrap(sheet.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.title, "Discard this report?")
        XCTAssertEqual(alert.actions.map(\.title), ["Discard", "Keep editing"])
        alert.tapAction("Keep editing")
        await Hosted.settle(0.4)
        XCTAssertTrue(engine.presenter.isBusy, "keep editing keeps it")
        XCTAssertEqual(dismissed, [])

        // A swipe asks the same question.
        draft.voice = MediaClip(url: try mediaFile("voice-b.m4a"), seconds: 2)
        draft.recording = MediaClip(url: try mediaFile("recording-b.mp4"), seconds: 2)
        engine.presenter.presentationControllerDidAttemptToDismiss(presentation)
        await Hosted.wait("the question again") { sheet.presentedViewController is UIAlertController }
        alert = try XCTUnwrap(sheet.presentedViewController as? UIAlertController)
        alert.tapAction("Discard")
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }
        XCTAssertEqual(dismissed, [false])
        XCTAssertFalse(exists(draft.voice?.url), "a discarded report's voice note is deleted")
        XCTAssertFalse(exists(draft.recording?.url), "and its recording")
    }

    func testASheetDismissedByUIKitCleansUpOnce() async throws {
        let engine = await start(Hosted.key())
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        let presentation = try XCTUnwrap(sheet.presentationController)
        sheet.presentingViewController?.dismiss(animated: true)
        await Hosted.wait("the clean-up") { !engine.presenter.isBusy }
        XCTAssertNil(Hosted.reporterWindow, "the window goes with the sheet")
        XCTAssertEqual(button(engine)?.isHidden, false)
        // After a swipe UIKit also tells the presentation's delegate.
        engine.presenter.presentationControllerDidDismiss(presentation)
        await Hosted.settle(0.2)
        XCTAssertEqual(dismissed, [false], "the app hears it closed once")
    }

    func testARecordingThatCantStartLeavesTheReportAsItWas() async throws {
        let engine = await start(Hosted.key())
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        let draft = sheet.rootView.draft
        draft.note = "It froze"
        // The drafts folder is a file now: the recording has nowhere to go.
        try FileManager.default.removeItem(at: drafts)
        try Data().write(to: drafts)

        sheet.rootView.actions.record()
        await Hosted.settle(0.8)
        XCTAssertTrue(Hosted.sheet === sheet, "the sheet stays up")
        XCTAssertNil(engine.overlay(for: Hosted.scene)?.pill, "no recording bar")
        XCTAssertNil(draft.recording)
        XCTAssertTrue(engine.presenter.isBusy)

        sheet.rootView.actions.send()
        await Hosted.wait("the report") { Hosted.banner(engine) != nil && !engine.presenter.isBusy }
        XCTAssertEqual(Hosted.banner(engine), "Sent. Thank you. Meridian Health's team has your report.", "it can still be sent")
    }

    // MARK: Recording

    func testRecordingAsksOnceThenComesBackToTheSheetWithTheRecording() async throws {
        UserDefaults.standard.removeObject(forKey: "io.keroseen.recordingConsent")
        let engine = await start(Hosted.key())
        XCTAssertFalse(engine.recordingConsented)
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        let draft = sheet.rootView.draft
        let overlay = try XCTUnwrap(engine.overlay(for: Hosted.scene))

        // The first time, it asks; "Not now" records nothing.
        sheet.rootView.actions.record()
        await Hosted.wait("the consent question") { sheet.presentedViewController is UIAlertController }
        var alert = try XCTUnwrap(sheet.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.title, "Record your screen?")
        XCTAssertTrue(alert.message?.contains("for up to 3 minutes") ?? false, alert.message ?? "")
        XCTAssertEqual(alert.actions.map(\.title), ["Not now", "Start recording"])
        alert.tapAction("Not now")
        await Hosted.settle(0.4)
        XCTAssertNil(overlay.pill)
        XCTAssertFalse(engine.recordingConsented)

        sheet.rootView.actions.record()
        await Hosted.wait("the consent question") { sheet.presentedViewController is UIAlertController }
        alert = try XCTUnwrap(sheet.presentedViewController as? UIAlertController)
        alert.tapAction("Start recording")
        XCTAssertTrue(engine.recordingConsented)
        let first = try await record(engine, sheet: sheet, overlay: overlay)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "io.keroseen.recordingConsent"), "consent is remembered")
        XCTAssertGreaterThan(first.seconds, 0.5)
        XCTAssertTrue(exists(first.url))
        XCTAssertEqual(first.url.deletingLastPathComponent().standardizedFileURL, drafts.standardizedFileURL, "draft media lives in the SDK's drafts folder")

        // Again: no question, and the new recording replaces the old.
        sheet.rootView.actions.record()
        let second = try await record(engine, sheet: sheet, overlay: overlay)
        XCTAssertNotEqual(second.url, first.url)
        XCTAssertFalse(exists(first.url), "the recording it replaced is deleted")

        sheet.rootView.actions.removeRecording()
        XCTAssertNil(draft.recording)
        XCTAssertFalse(exists(second.url), "a removed recording is deleted")

        sheet.rootView.actions.record()
        let third = try await record(engine, sheet: sheet, overlay: overlay)
        XCTAssertTrue(draft.hasContent, "a recording alone is something to lose")
        sheet.rootView.actions.cancel()
        await Hosted.wait("the question") { sheet.presentedViewController is UIAlertController }
        (sheet.presentedViewController as? UIAlertController)?.tapAction("Discard")
        await Hosted.wait("the sheet to close") { !engine.presenter.isBusy }
        XCTAssertFalse(exists(third.url), "a discarded report's recording is deleted")
    }

    /// Starts the recording the sheet asked for, stops it from the pill, and
    /// waits for the sheet to come back with it.
    private func record(_ engine: Engine, sheet: ReportSheetController, overlay: OverlayController,
                        file: StaticString = #filePath, line: UInt = #line) async throws -> MediaClip {
        let before = sheet.rootView.draft.recording
        await Hosted.wait("the recording bar", file: file, line: line) { overlay.pill != nil && Hosted.reporterWindow == nil }
        XCTAssertTrue(engine.presenter.isBusy, "the report stays open while it records", file: file, line: line)
        XCTAssertEqual(button(engine)?.isHidden, true, "the floating button stays hidden", file: file, line: line)
        await Hosted.settle(1.2)
        let pill = try XCTUnwrap(overlay.pill, file: file, line: line)
        let stop = try XCTUnwrap(Hosted.views(UIButton.self, in: pill).first { $0.accessibilityLabel == "Stop recording" }, file: file, line: line)
        stop.sendActions(for: .touchUpInside)
        await Hosted.wait("the sheet with the recording", timeout: 15, file: file, line: line) {
            Hosted.sheet === sheet && sheet.rootView.draft.recording != nil && sheet.rootView.draft.recording != before
        }
        XCTAssertNil(overlay.pill, "the bar goes", file: file, line: line)
        return try XCTUnwrap(sheet.rootView.draft.recording, file: file, line: line)
    }

    // MARK: Markup, review, voice

    func testMarkupFromTheEditorGoesIntoTheReport() async throws {
        let engine = await start(Hosted.key())
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        let draft = sheet.rootView.draft
        sheet.rootView.actions.markUp()
        await Hosted.wait("the editor") {
            (sheet.presentedViewController as? MarkupViewController).map { !$0.isBeingPresented && $0.view.window != nil } ?? false
        }
        let editor = try XCTUnwrap(sheet.presentedViewController as? MarkupViewController)
        let tools = Hosted.views(UIButton.self, in: editor.view)
        tools.first { $0.accessibilityLabel == "Box" }?.sendActions(for: .touchUpInside)
        let shapes = try XCTUnwrap(Hosted.shapesView(in: editor))
        ScriptedPan().drive(editor, "dragged:", steps: [(.began, CGPoint(x: 20, y: 20)), (.changed, CGPoint(x: 80, y: 60)), (.ended, CGPoint(x: 120, y: 90))])
        _ = shapes
        tools.first { $0.title(for: .normal) == "Done" }?.sendActions(for: .touchUpInside)
        await Hosted.wait("the editor to close") { sheet.presentedViewController == nil }
        XCTAssertTrue(draft.hasMarkup)
        XCTAssertEqual(draft.markup.shapes.count, 1)
        XCTAssertFalse(draft.image === draft.capture.image, "the marked-up screenshot is the one sent")
        XCTAssertTrue(draft.hasContent, "markup alone is something to lose")

        // Coming back and undoing it all leaves no markup.
        sheet.rootView.actions.markUp()
        await Hosted.wait("the editor") {
            (sheet.presentedViewController as? MarkupViewController).map { !$0.isBeingPresented && $0.view.window != nil } ?? false
        }
        let again = try XCTUnwrap(sheet.presentedViewController as? MarkupViewController)
        let buttons = Hosted.views(UIButton.self, in: again.view)
        let undo = try XCTUnwrap(buttons.first { $0.title(for: .normal) == "Undo" })
        XCTAssertTrue(undo.isEnabled, "the box from before can be undone")
        undo.sendActions(for: .touchUpInside)
        buttons.first { $0.title(for: .normal) == "Done" }?.sendActions(for: .touchUpInside)
        await Hosted.wait("the editor to close") { sheet.presentedViewController == nil }
        XCTAssertFalse(draft.hasMarkup)
        XCTAssertTrue(draft.image === draft.capture.image)
    }

    func testReviewTakesTheContextAgain() async throws {
        let engine = await start(Hosted.key())
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        let draft = sheet.rootView.draft
        let line = "Logged after the sheet opened \(UUID())"
        Keroseen.log(line)
        LogBuffer.shared.flush() // lines are added on the buffer's own queue
        XCTAssertFalse(draft.context.logs.contains { $0.message == line })
        XCTAssertNil(draft.context.diskFreeMb, "free storage isn't read until the reporter reviews")
        sheet.rootView.actions.review()
        XCTAssertTrue(draft.context.logs.contains { $0.message == line }, "the review shows what's sent now")
        await Hosted.wait("free storage") { draft.context.diskFreeMb != nil }
        XCTAssertFalse(draft.include.disk, "read for the review, but off until switched on")
    }

    func testAVoiceNoteReplacesTheLastAndADeletedOneIsGone() async throws {
        let engine = await start(Hosted.key())
        let sheetResult = await Hosted.openReport(engine)
        let sheet = try XCTUnwrap(sheetResult)
        let draft = sheet.rootView.draft
        let voice = sheet.rootView.voice
        XCTAssertFalse(draft.canReview)

        let first = try Hosted.finishVoiceNote(voice, in: drafts, seconds: 1.5)
        await Hosted.wait("the voice note") { draft.voice?.url == first }
        XCTAssertTrue(draft.canReview, "a voice note alone can be sent")
        XCTAssertEqual(draft.voice?.seconds ?? 0, 1.5, accuracy: 0.2)

        let second = try Hosted.finishVoiceNote(voice, in: drafts, seconds: 1)
        await Hosted.wait("the second voice note") { draft.voice?.url == second }
        XCTAssertFalse(exists(first), "the voice note it replaced is deleted")

        sheet.rootView.actions.removeVoice()
        XCTAssertNil(draft.voice)
        XCTAssertFalse(exists(second), "a deleted voice note is gone from the device")
    }

    // MARK: Windows

    func testTheReportersWindowLetsTouchesThroughWithNothingOnIt() throws {
        let window = ReporterWindow(windowScene: Hosted.scene)
        window.frame = Hosted.scene.coordinateSpace.bounds
        window.rootViewController = UIViewController()
        let centre = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        XCTAssertNil(window.hitTest(centre, with: nil), "with nothing presented, touches go to the app")
        window.isHidden = true
    }
}
