import AVFoundation
import UIKit

/// Voice notes: AAC in an M4A file, mono, 32 kbit/s, up to five minutes.
///
/// Offered only when the host's Info.plist has `NSMicrophoneUsageDescription`
/// (the SDK can't add it). Permission is asked the first time the reporter
/// taps "Talk instead", never before. The host's audio session category is
/// put back when recording stops. iOS shows its own microphone indicator,
/// and the sheet shows a red dot and a timer while it records.
@MainActor
final class VoiceNoteRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    enum State: Equatable {
        case idle
        case requesting
        case recording(started: Date)
        case denied
        case failed
    }

    static let maxSeconds: TimeInterval = 5 * 60

    /// `allowBluetooth`, renamed `allowBluetoothHFP` in the iOS 26 SDK; the
    /// raw value builds with every SDK and no deprecation warning.
    private static let bluetoothHandsFree = AVAudioSession.CategoryOptions(rawValue: 0x4)

    /// True when the host app declares the microphone.
    nonisolated static func isDeclared(in bundle: Bundle = .main) -> Bool {
        guard let text = bundle.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String else { return false }
        return !text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var playing = false
    var onFinished: ((MediaClip) -> Void)?

    private let directory: URL
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var savedSession: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?

    init(directory: URL) {
        self.directory = directory
    }

    // MARK: Recording

    /// `permission` and `ask` are the system's; the app-hosted tests pass
    /// their own, so no system prompt is needed.
    func start(permission: Permission = VoiceNoteRecorder.permission(),
               ask: @MainActor (@escaping @MainActor @Sendable (Bool) -> Void) -> Void = VoiceNoteRecorder.requestPermission) {
        switch permission {
        case .granted:
            begin()
        case .denied:
            state = .denied
        case .undetermined:
            state = .requesting
            ask { [weak self] granted in
                guard let self else { return }
                if granted { self.begin() } else { self.state = .denied }
            }
        }
    }

    /// Remembers the host's audio session, unless it's already remembered
    /// (so a second recording or playback can't save the SDK's own).
    private func saveSession() {
        guard savedSession == nil else { return }
        let session = AVAudioSession.sharedInstance()
        savedSession = (session.category, session.mode, session.categoryOptions)
    }

    private func begin() {
        let session = AVAudioSession.sharedInstance()
        saveSession()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, Self.bluetoothHandsFree])
            try session.setActive(true)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 22_050,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            ]
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.delegate = self
            guard r.record(forDuration: Self.maxSeconds) else { throw CocoaError(.fileWriteUnknown) }
            recorder = r
            state = .recording(started: Date())
            elapsed = 0
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.elapsed = self?.recorder?.currentTime ?? 0 }
            }
            UIAccessibility.post(notification: .announcement, argument: L10n.format("sheet.voice.recording", Duration.clock(0)))
        } catch {
            restoreSession()
            state = .failed
        }
    }

    func stop() {
        guard let r = recorder else { return }
        elapsed = r.currentTime
        r.stop() // the delegate hands over the file
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let url = recorder.url
        Task { @MainActor in self.finish(url: url, ok: flag) }
    }

    private func finish(url: URL, ok: Bool) {
        timer?.invalidate()
        timer = nil
        let seconds = elapsed > 0 ? elapsed : Self.duration(of: url)
        recorder = nil
        restoreSession()
        state = .idle
        if ok, seconds >= 0.5 {
            onFinished?(MediaClip(url: url, seconds: min(seconds, Self.maxSeconds)))
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Puts the host's audio session back, only if the SDK changed it.
    private func restoreSession() {
        guard let saved = savedSession else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(saved.category, mode: saved.mode, options: saved.options)
        savedSession = nil
    }

    // MARK: Playback

    func stopPlayback() {
        guard playing else { return }
        player?.stop()
        player = nil
        playing = false
        restoreSession()
    }

    func togglePlayback(_ clip: MediaClip) {
        if playing {
            stopPlayback()
            return
        }
        let session = AVAudioSession.sharedInstance()
        saveSession()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        player = try? AVAudioPlayer(contentsOf: clip.url)
        player?.delegate = self
        playing = player?.play() ?? false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.playing = false
            self.restoreSession()
        }
    }

    /// Stops everything and gives the audio session back to the host.
    /// (`AVAudioPlayer.stop()` doesn't call its delegate, so the session is
    /// restored here.)
    func reset() {
        onFinished = nil
        if let recorder {
            recorder.stop()
            try? FileManager.default.removeItem(at: recorder.url)
        }
        recorder = nil
        player?.stop()
        player = nil
        playing = false
        timer?.invalidate()
        timer = nil
        state = .idle
        restoreSession()
    }

    var isRecording: Bool {
        if case .recording = state { return true }
        return false
    }

    // MARK: Permission

    enum Permission { case granted, denied, undetermined }

    static func permission() -> Permission {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted: return .granted
            case .denied: return .denied
            default: return .undetermined
            }
        }
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted: return .granted
        case .denied: return .denied
        default: return .undetermined
        }
    }

    static func requestPermission(_ done: @escaping @MainActor @Sendable (Bool) -> Void) {
        let callback: @Sendable (Bool) -> Void = { granted in
            Task { @MainActor in done(granted) }
        }
        if #available(iOS 17.0, *) {
            AVAudioApplication.requestRecordPermission(completionHandler: callback)
        } else {
            AVAudioSession.sharedInstance().requestRecordPermission(callback)
        }
    }

    nonisolated static func duration(of url: URL) -> TimeInterval {
        (try? AVAudioPlayer(contentsOf: url))?.duration ?? 0
    }
}
