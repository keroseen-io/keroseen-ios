import UIKit
import XCTest
@testable import Keroseen

/// Serves scripted replies and records every request it sees, with its body.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status: Int = 200
        var headers: [String: String] = [:]
        var body = Data()
        var error: URLError?
        /// Held until it's signalled (30 s at most): a request in flight.
        var gate: DispatchSemaphore?

        static func json(_ status: Int, _ object: Any, headers: [String: String] = [:]) -> Reply {
            var h = headers
            h["Content-Type"] = h["Content-Type"] ?? "application/json"
            return Reply(status: status, headers: h, body: try! JSONSerialization.data(withJSONObject: object))
        }

        static func status(_ status: Int, headers: [String: String] = [:]) -> Reply {
            Reply(status: status, headers: headers)
        }

        static func offline() -> Reply { Reply(error: URLError(.notConnectedToInternet)) }
    }

    struct Seen {
        let request: URLRequest
        let body: Data
        func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }
    }

    private static let state = LockedValue<(replies: [Reply], fallback: Reply, seen: [Seen])>(([], Reply.status(500), []))

    static func reset(_ replies: [Reply] = [], fallback: Reply = .status(500)) {
        state.set((replies, fallback, []))
    }

    static func enqueue(_ replies: Reply...) {
        state.update { $0.replies.append(contentsOf: replies) }
    }

    static var seen: [Seen] { state.get().seen }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return config
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.readBody(request)
        let reply: Reply = Self.state.update { s in
            s.seen.append(Seen(request: request, body: body))
            return s.replies.isEmpty ? s.fallback : s.replies.removeFirst()
        }
        _ = reply.gate?.wait(timeout: .now() + 30)
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBody(_ request: URLRequest) -> Data {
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

/// A clock the test moves by hand.
final class TestClock: @unchecked Sendable {
    private let value: LockedValue<Date>
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { value = LockedValue(start) }
    var now: Date { value.get() }
    func advance(_ seconds: TimeInterval) { value.update { $0 = $0.addingTimeInterval(seconds) } }
}

/// Collects a queue's events.
actor EventRecorder {
    private(set) var events: [KeroseenReportEvent] = []
    private var task: Task<Void, Never>?

    func listen(to stream: AsyncStream<KeroseenReportEvent>) {
        task = Task { for await e in stream { self.add(e) } }
    }

    private func add(_ e: KeroseenReportEvent) { events.append(e) }

    func clear() { events.removeAll() }

    /// Waits until `count` events have arrived (or a second has passed).
    func wait(for count: Int) async -> [KeroseenReportEvent] {
        for _ in 0..<200 where events.count < count {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return events
    }
}

func temporaryDirectory(_ name: String = #function) -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("keroseen-tests", isDirectory: true)
        .appendingPathComponent(name.filter { $0.isLetter || $0.isNumber } + "-" + UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func jsonObject(_ data: Data) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

/// Reads an image's pixels as sRGB RGBA8.
struct Pixels {
    let width: Int
    let height: Int
    let scale: CGFloat
    private let data: [UInt8]

    init(_ image: UIImage) {
        let cg = image.cgImage!
        width = cg.width
        height = cg.height
        scale = image.scale
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        data = bytes
    }

    func rgb(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let i = (y * width + x) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    /// Pixels inside `rect` (points) matching `test`.
    func count(in rect: CGRect? = nil, _ test: (Int, Int, Int) -> Bool) -> Int {
        let r = rect.map { CGRect(x: $0.minX * scale, y: $0.minY * scale, width: $0.width * scale, height: $0.height * scale).integral }
            ?? CGRect(x: 0, y: 0, width: width, height: height)
        let x0 = max(0, Int(r.minX)), x1 = min(width, Int(r.maxX))
        let y0 = max(0, Int(r.minY)), y1 = min(height, Int(r.maxY))
        var n = 0
        for y in y0..<max(y0, y1) {
            for x in x0..<max(x0, x1) {
                let p = rgb(x, y)
                if test(p.r, p.g, p.b) { n += 1 }
            }
        }
        return n
    }

    func total(in rect: CGRect? = nil) -> Int { count(in: rect) { _, _, _ in true } }

    static func isMaskGrey(_ r: Int, _ g: Int, _ b: Int) -> Bool { abs(r - 142) <= 3 && abs(g - 142) <= 3 && abs(b - 147) <= 3 }
    /// The secret colour the tests draw private content in.
    static func isSecretRed(_ r: Int, _ g: Int, _ b: Int) -> Bool { r > 180 && g < 90 && b < 90 }
    static func isMarkerBlue(_ r: Int, _ g: Int, _ b: Int) -> Bool { b > 180 && r < 90 && g < 90 }
}

/// A queue on a temporary folder, a hand-moved clock and a mock API.
final class QueueHarness {
    let directory: URL
    let clock = TestClock()
    let recorder = EventRecorder()

    static let created: [String: Any] = ["id": "pin-1", "public_number": 42, "created_at": "2026-10-30T00:00:00.000Z"]
    static let sentReport = KeroseenSentReport(id: "pin-1", number: 42, createdAt: "2026-10-30T00:00:00.000Z")

    init(_ name: String = #function) {
        directory = temporaryDirectory(name)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    func makeQueue(limits: ReportQueue.Limits = .init()) async -> ReportQueue {
        let client = APIClient(base: URL(string: "https://api.test.keroseen")!, projectKey: "kp_test", bundleId: "com.example.app",
                               configuration: MockURLProtocol.configuration())
        let clock = self.clock
        let queue = ReportQueue(directory: directory, client: client, limits: limits, now: { clock.now }, random: { 0.5 }, autoSchedule: false)
        await recorder.listen(to: queue.events)
        return queue
    }

    /// A report with a fake JPEG and, optionally, a video, audio and attachments.
    func prepared(video: Bool = false, audio: Bool = false, attachments: Int = 0, recordingSeconds: Double? = nil, screenshot: Bool = true) throws -> PreparedReport {
        var input = WireEncodingTests.fullInput()
        input.recordingSeconds = recordingSeconds
        var report = PreparedReport(input: input, screenshotJPEG: screenshot ? Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(count: 100) : nil)
        let media = directory.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        if video {
            let url = media.appendingPathComponent("v-\(UUID().uuidString).mp4")
            try (Data([0, 0, 0, 0x18]) + Data("ftypmp42".utf8) + Data(count: 1000)).write(to: url)
            report.videoURL = url
        }
        if audio {
            let url = media.appendingPathComponent("a-\(UUID().uuidString).m4a")
            try (Data([0, 0, 0, 0x18]) + Data("ftypM4A ".utf8) + Data(count: 500)).write(to: url)
            report.audioURL = url
        }
        for i in 0..<attachments {
            report.attachments.append(.init(data: Data("file \(i)".utf8), filename: "log-\(i).zip", contentType: "application/zip"))
        }
        return report
    }
}
