import Foundation
import XCTest
@testable import KeroseenDiagnostics

/// keroseen's API for one test: scripted answers to `POST /api/app/diagnostics`,
/// and every request it saw with its body.
///
/// Each test has its own (`setUp`), and only the sessions made with its
/// `configuration()` reach it. A library a test made can still have a post
/// in URL loading when the test ends, and on a loaded runner URL loading can
/// start it seconds later, in another test: shared answers and a shared log
/// let such a post take another test's answer and count among its posts
/// (in CI, an earlier test's crash item was the first post another test
/// saw). `close()` ends a test's API: anything of its that comes later is
/// answered `hold` and kept nowhere.
final class FakeAPI: @unchecked Sendable {
    struct Reply {
        var status = 202
        var headers: [String: String] = [:]
        var body = Data(#"{"accepted":[],"dropped":[]}"#.utf8)
        var offline = false
        /// Not offline but no answer: a TLS failure, say.
        var failure: URLError.Code?
        /// Seconds before it answers, for a post that's still in flight.
        var delay: TimeInterval = 0

        static func status(_ status: Int, _ json: String = "{}", headers: [String: String] = [:]) -> Reply {
            Reply(status: status, headers: headers, body: Data(json.utf8))
        }
        static let offline = Reply(offline: true)
    }

    struct Seen {
        let request: URLRequest
        let body: Data
        func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }
        /// The post's items, decoded.
        var items: [[String: Any]] { ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["items"] as? [[String: Any]] ?? [] }
    }

    /// Every answer a 503 with a long `Retry-After`: what's queued stays queued.
    static let hold = Reply.status(503, headers: ["Retry-After": "600"])

    /// The request header that says whose a request is: the configuration
    /// adds it, so the library's own requests are as they were.
    static let header = "X-Fake-API"
    let id = UUID().uuidString
    private let lock = NSLock()
    private var replies: [Reply] = []
    private var fallback = Reply()
    private var log: [Seen] = []

    init() { Self.open(self) }

    /// The next answers, in order; then `fallback` (a 202). Forgets what it saw.
    func reset(_ next: Reply..., fallback: Reply = Reply()) {
        lock.lock(); defer { lock.unlock() }
        replies = next
        self.fallback = fallback
        log = []
    }

    func answer(_ next: Reply...) {
        lock.lock(); defer { lock.unlock() }
        replies.append(contentsOf: next)
    }

    var seen: [Seen] {
        lock.lock(); defer { lock.unlock() }
        return log
    }

    /// A session for a library of this test's.
    func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeAPIProtocol.self]
        c.httpAdditionalHeaders = [Self.header: id]
        return c
    }

    /// The test is over: its requests from now on are answered `hold`.
    func close() {
        Self.openLock.lock(); defer { Self.openLock.unlock() }
        Self.servers[id] = nil
    }

    fileprivate func take(_ request: URLRequest, body: Data) -> Reply {
        lock.lock(); defer { lock.unlock() }
        log.append(Seen(request: request, body: body))
        return replies.isEmpty ? fallback : replies.removeFirst()
    }

    // The open APIs, by id.
    private static let openLock = NSLock()
    nonisolated(unsafe) private static var servers: [String: FakeAPI] = [:]

    private static func open(_ api: FakeAPI) {
        openLock.lock(); defer { openLock.unlock() }
        servers[api.id] = api
    }

    fileprivate static func server(for request: URLRequest) -> FakeAPI? {
        openLock.lock(); defer { openLock.unlock() }
        return request.value(forHTTPHeaderField: header).flatMap { servers[$0] }
    }

    /// Seconds URL loading waits before it hands each request to the fake, as
    /// a loaded runner can (`KEROSEEN_FAKE_API_LATENCY`; with xcodebuild,
    /// `TEST_RUNNER_KEROSEEN_FAKE_API_LATENCY`). The tests pass with it.
    static let latency = ProcessInfo.processInfo.environment["KEROSEEN_FAKE_API_LATENCY"].flatMap(TimeInterval.init) ?? 0
}

/// URL loading's side of `FakeAPI`: hands each request to the test's API it
/// belongs to, and its answer back.
final class FakeAPIProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// Cancelled (the library switched off mid-post): a delayed reply never comes.
    private let stop = NSLock()
    private var stopped = false
    override func stopLoading() {
        stop.lock(); stopped = true; stop.unlock()
    }

    override func startLoading() {
        if FakeAPI.latency > 0 { Thread.sleep(forTimeInterval: FakeAPI.latency) }
        let body = Self.body(of: request)
        // A closed test's (or no test's): answered, and kept nowhere.
        let reply = FakeAPI.server(for: request)?.take(request, body: body) ?? FakeAPI.hold
        let answer = { [self] in
            stop.lock(); let stopped = self.stopped; stop.unlock()
            if stopped { return }
            if reply.offline || reply.failure != nil {
                client?.urlProtocol(self, didFailWithError: URLError(reply.failure ?? .notConnectedToInternet))
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        if reply.delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay, execute: answer) } else { answer() }
    }

    /// URL loading hands a protocol the body as a stream.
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

/// Core, as a test plays it: the views it hands over, the screen it names,
/// and the refusals it's told of.
final class FakeCore: @unchecked Sendable {
    private let lock = NSLock()
    private var update: (@Sendable (HostView?) -> Void)?
    private var _screen: String?
    private var _refusals = 0
    private var _screenReads = 0
    let first: HostView?

    init(_ first: HostView?) { self.first = first }

    var host: Host {
        Host(connect: { [self] update in
            lock.lock()
            self.update = update
            lock.unlock()
            update(first)
        }, screen: { [self] in
            lock.lock()
            _screenReads += 1
            lock.unlock()
            return screen
        }, refuse: { [self] in
            lock.lock()
            _refusals += 1
            lock.unlock()
        })
    }

    var screen: String? {
        get { lock.lock(); defer { lock.unlock() }; return _screen }
        set { lock.lock(); _screen = newValue; lock.unlock() }
    }

    var refusals: Int { lock.lock(); defer { lock.unlock() }; return _refusals }
    /// How often the library read the screen (on the main thread).
    var screenReads: Int { lock.lock(); defer { lock.unlock() }; return _screenReads }

    /// Core applies new settings.
    func apply(_ view: HostView?) {
        lock.lock()
        let update = update
        lock.unlock()
        update?(view)
    }
}

enum Fixture {
    static let context = DiagnosticContext(appName: "Acme Shop", appVersion: "2.4", appBuild: "118", channel: "testflight",
                                           deviceModel: "iPhone17,1", osName: "iOS", osVersion: "26.6.2", sdkVersion: "0.1.0")

    /// Every switch on (crashes, hangs, handled errors, composed messages).
    static let all = 15

    static func view(switches: Int = Diagnostics.Switch.handledErrors, refused: Bool = false, wifiOnly: Bool = false,
                     context: DiagnosticContext = context) -> HostView {
        HostView(base: URL(string: "https://api.test.keroseen/base")!, key: "kp_test", bundleId: "com.acme.shop", sdk: "ios/0.1.0",
                 wifiOnly: wifiOnly, debugLogging: true, switches: switches, refused: refused, context: context)
    }

    static func folder(_ name: String = #function) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("keroseen-diagnostics-tests", isDirectory: true)
            .appendingPathComponent(name.filter { $0.isLetter || $0.isNumber } + "-" + UUID().uuidString, isDirectory: true)
    }
}

struct TestError: Error, CustomNSError {
    static var errorDomain: String { "Acme.CheckoutError" }
    var errorCode: Int { 7 }
    var errorUserInfo: [String: Any] {
        [NSLocalizedDescriptionKey: "Card declined for ana@example.com at https://pay.acme.test/charge?token=abc#frag",
         "secret": "never sent"]
    }
}

extension XCTestCase {
    /// Waits for `condition`, letting the library's queue and URL loading run.
    /// Up to 30 s, as the tear-down's waits: it returns as soon as the
    /// condition holds, so the limit only matters when something is wrong. A
    /// recorded error's post took 1 to 2 s on a CI runner, and on a busy one
    /// passed 10 s (main's run after PR #5,
    /// testBelowiOS16Point1NothingSubscribesAndHandledErrorsStillWork).
    @discardableResult
    func wait(_ what: String, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line,
              until condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return true
    }

    /// Waits until the library has done what it was asked on its queue: a
    /// record from this (the main) thread, a view core applied, a consent
    /// change, a source's item. Twice, for work that queues one more block
    /// (`start` queues the first view). Network answers aren't waited for:
    /// use `answered`.
    func drain(_ diagnostics: Diagnostics) {
        diagnostics.queue.sync {}
        diagnostics.queue.sync {}
    }

    /// Waits until the library has acted on `count` answers to its posts.
    func answered(_ diagnostics: Diagnostics, _ count: Int = 1, file: StaticString = #filePath, line: UInt = #line) {
        wait("\(count) answers", file: file, line: line) { diagnostics.queue.sync { diagnostics.answers } >= count }
        drain(diagnostics)
    }
}
