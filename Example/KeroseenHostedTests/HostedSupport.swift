import AVFoundation
import UIKit
import UIKit.UIGestureRecognizerSubclass
import XCTest
@testable import Keroseen

/// keroseen's API for the app-hosted tests: answers `GET /api/app/config`,
/// `POST /api/app/reports` and `POST /api/app/diagnostics` from the test's
/// script and records every request with its body. Reached through `Engine.start(session:)`, so
/// nothing leaves the process.
final class HostedAPI: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status: Int
        var json: [String: Any]
    }

    struct Seen {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private struct State {
        var config = Reply(status: 200, json: HostedAPI.config())
        var reports: [Reply] = []
        var diagnostics: [Reply] = []
        var seen: [Seen] = []
        var number = 0
        var holdingConfig = false
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    private static func locked<T>(_ body: (inout State) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body(&state)
    }

    /// A project with everything on, as the mock API in scripts/ answers.
    /// `diagnostics`: the switches KeroseenDiagnostics follows (`AppDiagnosticsSwitches`),
    /// by name; any left out are false, as the API sends them.
    static func config(name: String = "Meridian Health", enabled: Bool = true, floatingButton: Bool = true,
                       screenshotTrigger: Bool = true, voiceNotes: Bool = true, screenRecording: Bool = true,
                       maxUploadBytes: Int = 65 << 20, diagnostics: Set<String> = []) -> [String: Any] {
        let switches = ["crashes", "hangs", "handled_errors", "crash_rate", "logs", "exception_messages"]
        return ["enabled": enabled, "project_name": name, "keroiq_enabled": true,
         "diagnostics": Dictionary(uniqueKeysWithValues: switches.map { ($0, diagnostics.contains($0)) }),
         "config": ["shake": true, "floating_button": floatingButton, "screenshot_trigger": screenshotTrigger,
                    "voice_notes": voiceNotes, "screen_recording": screenRecording, "mask_text_inputs": true,
                    "network_bodies": false, "paused": false],
         "max_recording_seconds": 180, "max_upload_bytes": maxUploadBytes]
    }

    static func reset(config: [String: Any] = config(), configStatus: Int = 200) {
        locked { $0 = State(); $0.config = Reply(status: configStatus, json: config) }
    }

    static func setConfig(_ json: [String: Any], status: Int = 200) {
        locked { $0.config = Reply(status: status, json: json) }
    }

    /// Holds the answers to `GET /api/app/config` until `releaseConfig()` (10
    /// seconds at most), as a slow network would. The answer waits on a queue
    /// of its own, so other requests (an instrumented session's) still go.
    static func holdConfig() { locked { $0.holdingConfig = true } }
    static func releaseConfig() { locked { $0.holdingConfig = false } }

    /// The next reports get these answers, in order; after them, `201`.
    static func answerReports(_ replies: Reply...) {
        locked { $0.reports.append(contentsOf: replies) }
    }

    /// The next diagnostics posts get these answers, in order; after them, `202`.
    static func answerDiagnostics(_ replies: Reply...) {
        locked { $0.diagnostics.append(contentsOf: replies) }
    }

    static var seen: [Seen] { locked { $0.seen } }

    /// One engine's requests: each test's engine has its own project key.
    static func seen(by key: String) -> [Seen] { seen.filter { $0.headers["X-Keroseen-Key"] == key } }
    static func configRequests(_ key: String) -> Int { seen(by: key).filter { $0.path == "/api/app/config" }.count }
    static func reportRequests(_ key: String) -> [Seen] { seen(by: key).filter { $0.path == "/api/app/reports" } }
    static func diagnosticsRequests(_ key: String) -> [Seen] { seen(by: key).filter { $0.path == "/api/app/diagnostics" } }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HostedAPI.self]
        return config
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path ?? ""
        let seen = Seen(method: request.httpMethod ?? "GET", path: path,
                        headers: request.allHTTPHeaderFields ?? [:], body: Self.body(of: request))
        guard path == "/api/app/config", Self.locked({ $0.holdingConfig }) else { return answer(seen) }
        DispatchQueue.global().async { [self] in
            let until = Date().addingTimeInterval(10)
            while Self.locked({ $0.holdingConfig }), Date() < until { Thread.sleep(forTimeInterval: 0.01) }
            answer(seen)
        }
    }

    private func answer(_ seen: Seen) {
        let path = seen.path
        let reply: Reply = Self.locked { s in
            s.seen.append(seen)
            if path == "/api/app/config" { return s.config }
            if path == "/api/app/reports" {
                if !s.reports.isEmpty { return s.reports.removeFirst() }
                s.number += 1
                return Reply(status: 201, json: ["id": "pin-\(s.number)", "public_number": s.number, "created_at": "2026-11-02T00:00:00.000Z"])
            }
            if path == "/api/app/diagnostics" {
                if !s.diagnostics.isEmpty { return s.diagnostics.removeFirst() }
                let items = (try? JSONSerialization.jsonObject(with: seen.body) as? [String: Any])?["items"] as? [[String: Any]] ?? []
                return Reply(status: 202, json: ["accepted": items.compactMap { $0["client_id"] }, "dropped": []])
            }
            return Reply(status: 404, json: ["error": "Not found"])
        }
        let body = try! JSONSerialization.data(withJSONObject: reply.json)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        var data = Data()
        stream.open()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        stream.close()
        return data
    }
}

/// One part of a multipart body, as the API would read it.
struct ReceivedPart {
    let name: String
    let filename: String?
    let contentType: String?
    let body: Data
}

extension HostedAPI.Seen {
    var parts: [ReceivedPart] {
        guard let type = headers.first(where: { $0.key.lowercased() == "content-type" })?.value,
              let range = type.range(of: "boundary=") else { return [] }
        let boundary = Data(("--" + type[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "\""))).utf8)
        var parts: [ReceivedPart] = []
        var chunks: [Data] = []
        var rest = body[...]
        while let r = rest.range(of: boundary) {
            chunks.append(Data(rest[rest.startIndex..<r.lowerBound]))
            rest = rest[r.upperBound...]
        }
        for chunk in chunks.dropFirst() {
            guard let split = chunk.range(of: Data("\r\n\r\n".utf8)) else { continue }
            let head = String(decoding: chunk[chunk.startIndex..<split.lowerBound], as: UTF8.self)
            var content = Data(chunk[split.upperBound...])
            if content.suffix(2) == Data("\r\n".utf8) { content.removeLast(2) }
            func value(_ key: String) -> String? {
                guard let r = head.range(of: "\(key)=\"") else { return nil }
                return String(head[r.upperBound...].prefix { $0 != "\"" })
            }
            let contentType = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-type:") }
                .map { String($0.dropFirst("content-type:".count)).trimmingCharacters(in: .whitespaces) }
            parts.append(ReceivedPart(name: value(" name") ?? value("name") ?? "", filename: value("filename"), contentType: contentType, body: content))
        }
        return parts
    }

    /// A diagnostics post's items, decoded.
    var items: [[String: Any]] {
        ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
    }

    /// The `data` part, decoded.
    var data: [String: Any] {
        guard let part = parts.first(where: { $0.name == "data" }),
              let object = try? JSONSerialization.jsonObject(with: part.body) as? [String: Any] else { return [:] }
        return object
    }
}

/// A pan whose state and movement the test sets, sent to the target's
/// action as UIKit would send a real one.
final class ScriptedPan: UIPanGestureRecognizer {
    var scriptedState: UIGestureRecognizer.State = .possible
    var scriptedTranslation: CGPoint = .zero
    var scriptedLocation: CGPoint = .zero

    override var state: UIGestureRecognizer.State {
        get { scriptedState }
        set { scriptedState = newValue }
    }

    override func translation(in view: UIView?) -> CGPoint { scriptedTranslation }
    override func location(in view: UIView?) -> CGPoint { scriptedLocation }

    /// Calls `selector` on `target` with this pan at each step.
    func drive(_ target: NSObject, _ selector: String, steps: [(UIGestureRecognizer.State, CGPoint)]) {
        for (state, point) in steps {
            scriptedState = state
            scriptedTranslation = point
            scriptedLocation = point
            target.perform(NSSelectorFromString(selector), with: self)
        }
    }
}

extension UIAlertController {
    /// Runs the handler of the action with this title, as a tap would.
    /// UIKit has no public way to, so this reads the action's handler.
    func tapAction(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let action = actions.first(where: { $0.title == title }) else {
            XCTFail("no \(title) in \(actions.compactMap(\.title))", file: file, line: line)
            return
        }
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        if let block = action.value(forKey: "handler") {
            unsafeBitCast(block as AnyObject, to: Handler.self)(action)
        }
        dismiss(animated: false)
    }
}

@MainActor
enum Hosted {
    static var scene: UIWindowScene {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
    }

    /// Waits for `condition`, letting the main run loop turn (animations,
    /// timers, the engine's tasks).
    @discardableResult
    // 30 s, as the package tests' waits: it returns as soon as the condition
    // holds, so the limit only matters when something is wrong (CI runners
    // can be many times slower than a Mac).
    static func wait(_ what: String, timeout seconds: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line,
                     until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end {
                XCTFail("timed out after \(seconds) s waiting for \(what)", file: file, line: line)
                return false
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }

    /// Lets the run loop turn for a while (to check something doesn't happen).
    static func settle(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    static func temporaryRoot(_ name: String = #function) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("keroseen-hosted", isDirectory: true)
            .appendingPathComponent(name.filter { $0.isLetter || $0.isNumber } + "-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let options = Keroseen.Options(apiBase: URL(string: "https://api.hosted.test")!,
                                          triggers: .init(firstRunTip: false),
                                          features: .init(deviceProfile: false))

    /// An engine started on its own folder against `HostedAPI`, once its
    /// settings have arrived. It isn't `Engine.shared`: StartCostTests
    /// starts that one.
    static func startEngine(key: String, root: URL, options: Keroseen.Options = options, waitForConfig: Bool = true,
                            file: StaticString = #filePath, line: UInt = #line) async -> Engine {
        let engine = Engine(projectKey: key, options: options)
        let before = HostedAPI.configRequests(key)
        engine.start(root: root, session: { HostedAPI.configuration() })
        await wait("the engine to be ready", file: file, line: line) { engine.ready }
        if waitForConfig {
            await wait("the settings", file: file, line: line) { HostedAPI.configRequests(key) > before && engine.configState != .active(.fallback) }
        }
        return engine
    }

    static func key(_ name: String = #function) -> String { "kp_" + name.filter { $0.isLetter || $0.isNumber } }

    static func cache(_ root: URL, key: String) -> ConfigCacheFile {
        ConfigCacheFile(url: root.appendingPathComponent("config.json"), projectKey: key, apiBase: options.apiBase)
    }

    /// Makes the engine's settings an hour old, last asked for over a minute ago.
    static func makeSettingsStale(_ engine: Engine) {
        engine.lastConfigFetch = Date().addingTimeInterval(-ConfigRules.maxAge - 1)
        engine.lastConfigAttempt = Date().addingTimeInterval(-61)
    }

    /// Opens the report sheet and waits for it.
    static func openReport(_ engine: Engine, file: StaticString = #filePath, line: UInt = #line) async -> ReportSheetController? {
        engine.beginReport(.showReporter)
        await wait("the report sheet", file: file, line: line) { sheet != nil }
        return sheet
    }

    /// The one banner on the engine's overlay, as VoiceOver reads it.
    static func banner(_ engine: Engine) -> String? {
        overlayViews(BannerView.self, engine).first?.accessibilityLabel
    }

    /// The markup editor's drawing surface, a private view.
    static func shapesView(in editor: MarkupViewController) -> UIView? {
        views(UIView.self, in: editor.view).first { String(describing: type(of: $0)) == "ShapesView" }
    }

    /// Hands `voice` a finished recording of `seconds` of silence, as
    /// AVAudioRecorder's delegate call does when the reporter taps Stop.
    /// (The microphone isn't used: a test can't speak, and CI has none.)
    @discardableResult
    static func finishVoiceNote(_ voice: VoiceNoteRecorder, in directory: URL, seconds: Double, sampleRate: Double = 22_050,
                                successfully: Bool = true) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
        let recorder = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1])
        try writeSilentM4A(to: url, seconds: seconds, sampleRate: sampleRate)
        voice.audioRecorderDidFinishRecording(recorder, successfully: successfully)
        return url
    }

    static let wifi = NetworkStatus(connected: true, type: .wifi, expensive: false, constrained: false)
    static let offline = NetworkStatus(connected: false, type: .none, expensive: false, constrained: false)

    static var reporterWindow: ReporterWindow? {
        scene.windows.compactMap { $0 as? ReporterWindow }.first { !$0.isHidden }
    }

    /// The report sheet on screen, once it has finished appearing.
    static var sheet: ReportSheetController? {
        guard let sheet = reporterWindow?.rootViewController?.presentedViewController as? ReportSheetController,
              sheet.viewIfLoaded?.window != nil, !sheet.isBeingPresented, !sheet.isBeingDismissed else { return nil }
        return sheet
    }

    static func views<T: UIView>(_ type: T.Type, in root: UIView?) -> [T] {
        guard let root else { return [] }
        var out: [T] = []
        var stack = [root]
        while let v = stack.popLast() {
            if let t = v as? T { out.append(t) }
            stack.append(contentsOf: v.subviews)
        }
        return out
    }

    static func overlayViews<T: UIView>(_ type: T.Type, _ engine: Engine) -> [T] {
        views(type, in: engine.overlay(for: scene)?.window.rootViewController?.view)
    }

    /// Takes down whatever an engine left on screen, so the next test
    /// starts clean even after a failure.
    static func tearDown(_ engine: Engine?) {
        if let sheet = reporterWindow?.rootViewController?.presentedViewController {
            sheet.presentedViewController?.dismiss(animated: false)
            sheet.dismiss(animated: false)
        }
        for window in scene.windows where window is KeroseenWindow { window.isHidden = true }
        Keroseen.onOpen = nil
        Keroseen.onDismiss = nil
        Keroseen.onSubmit = nil
        Keroseen.onReportEvent = nil
        DeviceProfile.shared.stop()
        _ = engine
    }
}

/// A silent AAC file of a given length, as a voice note would be.
func writeSilentM4A(to url: URL, seconds: Double, sampleRate: Double = 22_050) throws {
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let format = file.processingFormat
    let total = AVAudioFrameCount(seconds * sampleRate)
    let chunk: AVAudioFrameCount = 8192
    var written: AVAudioFrameCount = 0
    while written < total {
        let n = min(chunk, total - written)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
        buffer.frameLength = n
        try file.write(from: buffer)
        written += n
    }
}
