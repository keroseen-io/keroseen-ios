import AVFoundation
import XCTest
@testable import Keroseen

/// The voice note recorder: what the microphone permission leads to, which
/// finished recordings are kept, and that the host app's audio session is
/// put back after recording and playback. The permission is passed in, so no
/// system prompt shows, and recordings are handed over as AVAudioRecorder's
/// delegate hands them, so no microphone is needed. (Named to run before
/// StartCostTests, which has to be last.)
@MainActor
final class MicrophoneVoiceNoteTests: XCTestCase {
    private var directory: URL!
    private var savedCategory: AVAudioSession.Category!

    override func setUp() async throws {
        try await super.setUp()
        directory = Hosted.temporaryRoot(name)
        savedCategory = AVAudioSession.sharedInstance().category
        // The host app's own session, which the recorder must give back.
        try AVAudioSession.sharedInstance().setCategory(.ambient)
    }

    override func tearDown() async throws {
        try? AVAudioSession.sharedInstance().setCategory(savedCategory)
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private var category: AVAudioSession.Category { AVAudioSession.sharedInstance().category }

    // MARK: Permission

    func testADeniedMicrophoneSaysSoWithoutAsking() {
        let voice = VoiceNoteRecorder(directory: directory)
        voice.start(permission: .denied, ask: { _ in XCTFail("asked again after a denial") })
        XCTAssertEqual(voice.state, .denied)
        XCTAssertFalse(voice.isRecording)
        XCTAssertEqual(category, .ambient, "the session is untouched")
    }

    func testTheFirstTimeItAsksAndADenialIsShown() async {
        let voice = VoiceNoteRecorder(directory: directory)
        var answer: (@MainActor @Sendable (Bool) -> Void)?
        var asked = 0
        voice.start(permission: .undetermined, ask: { asked += 1; answer = $0 })
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(voice.state, .requesting, "Talk instead is disabled while the system asks")
        answer?(false)
        XCTAssertEqual(voice.state, .denied)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.count, 0, "nothing recorded")
    }

    func testAllowedButUnableToRecordItFailsAndGivesTheSessionBack() async throws {
        // The folder for the file is a file: the recorder can't start.
        let blocked = directory.appendingPathComponent("blocked")
        try Data().write(to: blocked)
        let voice = VoiceNoteRecorder(directory: blocked)
        voice.start(permission: .granted, ask: { _ in XCTFail("already allowed") })
        XCTAssertEqual(voice.state, .failed)
        XCTAssertEqual(category, .ambient)

        // Allowed at the prompt: it starts at once (and fails the same way here).
        let asked = VoiceNoteRecorder(directory: blocked)
        asked.start(permission: .undetermined, ask: { $0(true) })
        XCTAssertEqual(asked.state, .failed, "a yes at the prompt begins recording")
        XCTAssertEqual(category, .ambient)
    }

    // MARK: Finished recordings

    func testAFinishedRecordingIsHandedOverWithItsLength() async throws {
        let voice = VoiceNoteRecorder(directory: directory)
        var clips: [MediaClip] = []
        voice.onFinished = { clips.append($0) }
        let url = try Hosted.finishVoiceNote(voice, in: directory, seconds: 2)
        await Hosted.wait("the clip") { !clips.isEmpty }
        XCTAssertEqual(clips.first?.url, url)
        XCTAssertEqual(clips.first?.seconds ?? 0, 2, accuracy: 0.15, "the file's own length")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(voice.state, .idle)
    }

    func testATapUnderHalfASecondOrAFailedRecordingIsThrownAway() async throws {
        let voice = VoiceNoteRecorder(directory: directory)
        var clips: [MediaClip] = []
        voice.onFinished = { clips.append($0) }
        let short = try Hosted.finishVoiceNote(voice, in: directory, seconds: 0.3)
        let failed = try Hosted.finishVoiceNote(voice, in: directory, seconds: 2, successfully: false)
        await Hosted.wait("both to be thrown away") {
            !FileManager.default.fileExists(atPath: short.path) && !FileManager.default.fileExists(atPath: failed.path)
        }
        await Hosted.settle(0.2)
        XCTAssertTrue(clips.isEmpty, "neither is a voice note")
    }

    func testALengthOverFiveMinutesIsCappedAtFive() async throws {
        let voice = VoiceNoteRecorder(directory: directory)
        var clips: [MediaClip] = []
        voice.onFinished = { clips.append($0) }
        try Hosted.finishVoiceNote(voice, in: directory, seconds: 302, sampleRate: 8_000)
        await Hosted.wait("the clip") { !clips.isEmpty }
        XCTAssertEqual(clips.first?.seconds, VoiceNoteRecorder.maxSeconds)
    }

    func testResetForgetsTheHandOver() async throws {
        let voice = VoiceNoteRecorder(directory: directory)
        var clips: [MediaClip] = []
        voice.onFinished = { clips.append($0) }
        voice.reset()
        try Hosted.finishVoiceNote(voice, in: directory, seconds: 1)
        await Hosted.settle(0.4)
        XCTAssertTrue(clips.isEmpty, "a closed report takes no more voice notes")
        voice.stop() // nothing recording: nothing happens
        XCTAssertEqual(voice.state, .idle)
    }

    // MARK: Playback

    func testPlaybackTakesTheSessionAndGivesItBack() async throws {
        let voice = VoiceNoteRecorder(directory: directory)
        let url = directory.appendingPathComponent("clip.m4a")
        try writeSilentM4A(to: url, seconds: 0.8)
        let clip = MediaClip(url: url, seconds: 0.8)

        voice.togglePlayback(clip)
        XCTAssertTrue(voice.playing)
        XCTAssertEqual(category, .playback)
        voice.togglePlayback(clip)
        XCTAssertFalse(voice.playing, "the second tap pauses")
        XCTAssertEqual(category, .ambient, "and gives the app its session back")

        voice.togglePlayback(clip)
        XCTAssertTrue(voice.playing)
        await Hosted.wait("the end of the clip", timeout: 5) { !voice.playing }
        XCTAssertEqual(category, .ambient, "given back when it plays to the end")

        voice.togglePlayback(clip)
        voice.reset()
        XCTAssertFalse(voice.playing)
        XCTAssertEqual(category, .ambient, "and when the report closes mid-play")
        voice.stopPlayback() // not playing: nothing to do
        XCTAssertEqual(category, .ambient)
    }
}
