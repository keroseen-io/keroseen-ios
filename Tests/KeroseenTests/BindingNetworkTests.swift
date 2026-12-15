import XCTest
@_spi(KeroseenBindings) @testable import Keroseen

/// `Keroseen.recordNetworkCall(...)`, the bindings' way to record a call made
/// outside `URLSession` (React Native's `fetch`): what's kept, the same as the
/// helper keeps of a `URLSession` call (checked side by side), the calls made
/// before the project's settings are known (kept, or dropped by the first
/// answer that says keroseen is off), and calls from many threads at once.
/// The engine deciding when the settings are known: BindingEngineTests in
/// the app-hosted tests.
final class BindingNetworkTests: XCTestCase {
    var session: URLSession!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        NetworkLog.shared.clear()
        NetworkLog.shared.settings = .init(recording: true, bodies: false, known: true, maxBodyBytes: 4096, maxCalls: 50)
    }

    override func tearDown() {
        session?.invalidateAndCancel()
        NetworkLog.shared.settings = .init()
        NetworkLog.shared.clear()
        super.tearDown()
    }

    /// A whole second, a minute ago: within the day a start time is taken as given.
    private static let started = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 60).rounded(.down))

    private func record(_ url: String, method: String = "GET", status: Int? = 200, durationMs: Double = 84, startedAt: Date = BindingNetworkTests.started,
                        error: String? = nil, request: Keroseen.NetworkBody? = nil, response: Keroseen.NetworkBody? = nil) {
        Keroseen.recordNetworkCall(method: method, url: url, status: status, durationMs: durationMs, startedAt: startedAt, error: error,
                                   requestBody: request, responseBody: response)
    }

    private var urls: [String] { NetworkLog.shared.snapshot().map(\.url) }

    // MARK: What's kept

    func testACallKeepsWhatTheHelperKeepsAndNeverItsSecrets() throws {
        record("https://jo:hunter2@api.example.com/v1/cards?token=abc123&page=2#frag", method: "post", status: 201, durationMs: 84.4,
               response: (data: Data(#"{"access_token":"tok_123"}"#.utf8), contentType: "application/json", complete: true))
        let entry = try XCTUnwrap(NetworkLog.shared.snapshot().last)
        XCTAssertEqual(entry.url, "https://api.example.com/v1/cards")
        XCTAssertEqual(entry.method, "POST")
        XCTAssertEqual(entry.status, 201)
        XCTAssertTrue(entry.ok)
        XCTAssertEqual(entry.durationMs, 84)
        XCTAssertEqual(entry.timestamp, ISOTime.string(Self.started))
        XCTAssertNotNil(entry.timestamp.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.000Z$"#, options: .regularExpression), entry.timestamp)
        XCTAssertNil(entry.errorMessage)
        XCTAssertNil(entry.requestBody, "bodies are off")
        XCTAssertNil(entry.responseBody)

        let json = String(decoding: try WireJSON.encoder().encode(entry.fitted()), as: UTF8.self)
        for secret in ["abc123", "page=", "hunter2", "jo:", "frag", "tok_123"] {
            XCTAssertFalse(json.contains(secret), "\(secret) must never be recorded: \(json)")
        }
        XCTAssertEqual(Set(try jsonObject(Data(json.utf8)).keys), WireEncodingTests.networkRequestKeys)
    }

    /// The same calls through an instrumented `URLSession` and through the
    /// bindings' call: the same address, method, status and bodies, redacted
    /// and refused alike.
    func testRedactionMatchesTheHelpersCallForCall() async throws {
        NetworkLog.shared.settings = .init(recording: true, bodies: true, known: true, maxBodyBytes: 200, maxCalls: 50)
        let config = MockURLProtocol.configuration()
        Keroseen.instrument(config)
        session = URLSession(configuration: config)

        struct Case {
            var method: String
            var url: String
            var request: (data: Data, type: String)?
            var status: Int
            var response: (data: Data, type: String)?
        }
        let json = { (s: String) in Data(s.utf8) }
        let cases = [
            Case(method: "GET", url: "https://jo:hunter2@api.example.com/v1/me?token=abc123#top", status: 200,
                 response: (json(#"{"name":"Jo","access_token":"tok_123","card":{"number":"4242"},"items":[{"password":"pw","sku":"A1"}]}"#), "application/json; charset=utf-8")),
            Case(method: "POST", url: "https://api.example.com/login?next=/home", request: (json("user=jo&password=hunter2&Auth_Token=x&page=2"), "application/x-www-form-urlencoded"),
                 status: 200, response: (json("welcome"), "text/plain")),
            Case(method: "PUT", url: "https://api.example.com/avatar", request: (json(#"{"secret":"s","n":1}"#), "application/json"), status: 200,
                 response: (Data([0x89, 0x50, 0x4E, 0x47]), "image/png")),
            Case(method: "GET", url: "http://localhost:8787/big", status: 200,
                 response: (json(#"{"big":""# + String(repeating: "x", count: 300) + #""}"#), "application/json")),
            Case(method: "DELETE", url: "https://api.example.com/cart/7", status: 503),
            Case(method: "GET", url: "https://api.example.com/app;jsessionid=ABC123/items;v=2?x=1", status: 200),
        ]
        for c in cases {
            var reply = MockURLProtocol.Reply(status: c.status)
            if let response = c.response { reply.body = response.data; reply.headers = ["Content-Type": response.type] }
            MockURLProtocol.enqueue(reply)
            var request = URLRequest(url: URL(string: c.url)!)
            request.httpMethod = c.method
            if let body = c.request { request.httpBody = body.data; request.setValue(body.type, forHTTPHeaderField: "Content-Type") }
            _ = try await session.data(for: request)
            let native = try XCTUnwrap(NetworkLog.shared.snapshot().last)

            record(c.url, method: c.method, status: c.status,
                   request: c.request.map { (data: $0.data, contentType: $0.type, complete: true) },
                   response: c.response.map { (data: $0.data, contentType: $0.type, complete: true) })
            let binding = try XCTUnwrap(NetworkLog.shared.snapshot().last)
            XCTAssertEqual(binding.url, native.url, c.url)
            XCTAssertEqual(binding.method, native.method, c.url)
            XCTAssertEqual(binding.status, native.status, c.url)
            XCTAssertEqual(binding.ok, native.ok, c.url)
            XCTAssertEqual(binding.requestBody, native.requestBody, c.url)
            XCTAssertEqual(binding.responseBody, native.responseBody, c.url)
            XCTAssertEqual(binding.errorMessage, native.errorMessage, c.url)
        }
        let kept = NetworkLog.shared.snapshot()
        XCTAssertEqual(kept.count, cases.count * 2)
        // What the helper's redaction made of them, so the comparison means something.
        XCTAssertEqual(kept[1].url, "https://api.example.com/v1/me")
        XCTAssertEqual(kept[1].responseBody, #"{"access_token":"[redacted]","card":"[redacted]","items":[{"password":"[redacted]","sku":"A1"}],"name":"Jo"}"#)
        XCTAssertEqual(kept[3].requestBody, "user=jo&password=[redacted]&Auth_Token=[redacted]&page=2")
        XCTAssertEqual(kept[5].requestBody, #"{"n":1,"secret":"[redacted]"}"#)
        XCTAssertEqual(kept[5].responseBody, "[4 bytes, image/png, not kept]")
        XCTAssertEqual(kept[7].responseBody, "[over 200 bytes, not kept]")
        XCTAssertFalse(kept[9].ok)
        XCTAssertEqual(kept[11].url, "https://api.example.com/app/items", "`;` path parameters dropped, as keroseen-android drops them")

        // A body the binding cut short can't be redacted reliably: as the helper's streamed one.
        record("https://api.example.com/x", response: (data: json(#"{"a":1}"#), contentType: "application/json", complete: false))
        XCTAssertEqual(NetworkLog.shared.snapshot().last?.responseBody, "[over 200 bytes, not kept]")
    }

    func testAFailedCallKeepsItsErrorAndNoStatusAsTheHelpers() async throws {
        let config = MockURLProtocol.configuration()
        Keroseen.instrument(config)
        session = URLSession(configuration: config)
        MockURLProtocol.enqueue(.offline())
        _ = try? await session.data(from: URL(string: "https://api.example.com/health")!)
        let native = try XCTUnwrap(NetworkLog.shared.snapshot().last)

        record("https://api.example.com/health", status: 200, error: "Network request failed")
        let binding = try XCTUnwrap(NetworkLog.shared.snapshot().last)
        XCTAssertNil(native.status)
        XCTAssertNil(binding.status, "a call with an error keeps no status, as the helper's")
        XCTAssertFalse(binding.ok)
        XCTAssertEqual(binding.errorMessage, "Network request failed")
    }

    func testAnErrorLosesQueriesCredentialsAndEmailAddresses() {
        let cases: [(String, String?)] = [
            ("redirect to /verify?code=771204 failed", "redirect to /verify failed"),
            ("Couldn't reach https://bob:pw@api.acme.example/x?token=1", "Couldn't reach https://api.acme.example/x"),
            ("Couldn't reach https://a@b@api.acme.example/x#t", "Couldn't reach https://api.acme.example/x"),
            ("no account for gus@customer.example", "no account for [email]"),
            (" two\n lines\t", "two lines"),
            ("Error #5", "Error #5"),
            ("o'brien@customer.example and a.b+c@d.example", "[email] and [email]"),
            ("   ", nil),
        ]
        for (given, kept) in cases { XCTAssertEqual(NetworkRedaction.errorText(given), kept, given) }
        XCTAssertEqual(NetworkRedaction.errorText(String(repeating: "e", count: 2000))?.count, 1000)
        // Cut to 4,000 first, without the word cut through: no half address is left for the patterns to miss.
        let long = String(repeating: " ", count: 3994) + "ana@customer.example"
        XCTAssertNil(NetworkRedaction.errorText(long), "the address cut at 4,000 is left out whole: \(NetworkRedaction.errorText(long) ?? "")")
    }

    /// A long run of an email address's characters with no `@` was quadratic:
    /// 20,000 characters took 3.9 seconds, 40,000 took 14.6.
    func testALongErrorIsScrubbedQuickly() {
        let started = Date()
        XCTAssertNil(NetworkRedaction.errorText(String(repeating: "a", count: 400_000)), "one word, cut through: left out")
        XCTAssertEqual(NetworkRedaction.errorText("failed: " + String(repeating: "a.", count: 200_000) + "@x.example"), "failed:")
        XCTAssertEqual(NetworkRedaction.errorText(String(repeating: "a", count: 3_999))?.count, 1000, "under the cut, every pattern runs over it all")
        XCTAssertEqual(NetworkRedaction.errorText(String(repeating: "x:// ", count: 100_000))?.count, 1000)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "linear, and cut first")
    }

    func testOnlyHTTPAddressesAreKeptAsTheHelperKeepsThem() {
        let cases: [(String, String?)] = [
            ("https://api.acme.example/v1/reset?token=8f3a91c2d4e5&lang=en", "https://api.acme.example/v1/reset"),
            ("https://user:hunter2@api.acme.example:8443/v1/me#section", "https://api.acme.example:8443/v1/me"),
            ("https://a@b@api.acme.example/x", "https://api.acme.example/x"),
            ("HTTP://Api.Acme.example/Cart", "HTTP://Api.Acme.example/Cart"),
            ("http://[::1]:8080/health?probe=1", "http://[::1]:8080/health"),
            ("  https://api.acme.example/a\n", "https://api.acme.example/a"), // trimmed, as keroseen-android trims
            ("HTTPS://Api.Acme.example/Cart;jsessionid=ABC123/items;v=2?x=1", "HTTPS://Api.Acme.example/Cart/items"),
            ("https://api.acme.example?only=query", "https://api.acme.example"),
            ("/relative/path?secret=1", nil),
            ("data:application/json,{\"token\":1}", nil),
            ("file:///var/mobile/x.json", nil),
            ("ws://socket.example/live", nil),
            ("https://user:pa/ss@api.acme.example/x", nil),
            ("javascript:alert(1)//https://x", nil),
            ("http:/api.acme.example/x", nil),
            ("", nil),
        ]
        for (given, kept) in cases { XCTAssertEqual(NetworkRedaction.bindingURL(given), kept, given) }
        // URL reads an unencoded space from iOS 17 (encoding it); before, it can't, so the call is left out.
        if #available(iOS 17, *) {
            XCTAssertEqual(NetworkRedaction.bindingURL("https://api.acme.example/a b?q=1"), "https://api.acme.example/a%20b")
        } else {
            XCTAssertNil(NetworkRedaction.bindingURL("https://api.acme.example/a b?q=1"))
        }
        // Not http or https: left out before anything's parsed, however long.
        let started = Date()
        XCTAssertNil(NetworkRedaction.bindingURL("data:image/png;base64," + String(repeating: "A", count: 2_000_000)))
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)

        record("blob:https://app.example/1")
        XCTAssertTrue(NetworkLog.shared.snapshot().isEmpty, "a call the helper wouldn't see isn't kept")
    }

    func testOddValuesAreMadeSafe() throws {
        record("https://a.example/1", method: "", status: 0, durationMs: .nan, startedAt: Date(timeIntervalSince1970: .nan))
        record("https://a.example/2", status: -1, durationMs: -5)
        record("https://a.example/3", status: 600, durationMs: .infinity)
        record("https://a.example/4", status: 204, durationMs: 1e300, error: "   ")
        // Milliseconds where seconds were meant, twice over: Foundation's ISO
        // formatting traps on a date that far off, so it's taken as now; and
        // a start more than a day before now is too.
        record("https://a.example/5", startedAt: Date(timeIntervalSince1970: 1_793_000_000_000_000))
        record("https://a.example/6", startedAt: .distantPast)
        record("https://a.example/7", startedAt: Date(timeIntervalSinceNow: -23 * 3600))
        let kept = NetworkLog.shared.snapshot()
        XCTAssertEqual(kept.map(\.method), ["GET", "GET", "GET", "GET", "GET", "GET", "GET"])
        XCTAssertEqual(kept.map(\.status), [nil, nil, nil, 204, 200, 200, 200], "no response (0 too) is none; an empty error isn't one")
        XCTAssertEqual(kept.map(\.durationMs), [0, 0, 0, 1_000_000_000_000, 84, 84, 84])
        XCTAssertEqual(kept.map(\.ok), [false, false, false, true, true, true, true])
        let dayAgo = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(kept[6].timestamp)
        XCTAssertEqual(dayAgo.timeIntervalSinceNow, -23 * 3600, accuracy: 60, "23 hours ago is taken as given")
        for i in [0, 4, 5] {
            let now = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(kept[i].timestamp)
            XCTAssertLessThan(abs(now.timeIntervalSinceNow), 60, "now, for a start time that isn't one: \(kept[i].timestamp)")
        }
    }

    // MARK: Before the settings are known

    private func nativeCall(_ url: String) {
        NetworkLog.shared.record(NetworkRequest(url: url, method: "GET", status: 200, durationMs: 1, ok: true, errorMessage: nil, timestamp: "t"))
    }

    func testCallsBeforeTheSettingsAreKnownAreKeptWithoutBodiesAndStayWhenKeroseenIsOn() {
        NetworkLog.shared.settings = .init() // before start: not recording, not known
        let body: Keroseen.NetworkBody = (data: Data(#"{"a":1}"#.utf8), contentType: "application/json", complete: true)
        record("https://a.example/1", request: body, response: body)
        record("https://a.example/2")
        XCTAssertEqual(urls, ["https://a.example/1", "https://a.example/2"], "kept, though nothing is recorded yet")

        // The defaults standing in while the API is asked, bodies on: still not known.
        NetworkLog.shared.settings = .init(recording: true, bodies: true, known: false, maxBodyBytes: 4096, maxCalls: 50)
        record("https://a.example/3", response: body)
        nativeCall("https://native.example/n")

        NetworkLog.shared.settings = .init(recording: true, bodies: true, known: true, maxBodyBytes: 4096, maxCalls: 50)
        XCTAssertEqual(urls, ["https://a.example/1", "https://a.example/2", "https://a.example/3", "https://native.example/n"], "in order")
        XCTAssertEqual(NetworkLog.shared.snapshot().compactMap(\.requestBody), [], "a call before the settings are known keeps no body, as a URLSession call that started then")
        XCTAssertEqual(NetworkLog.shared.snapshot().compactMap(\.responseBody), [])

        record("https://a.example/4", response: body)
        XCTAssertEqual(urls.last, "https://a.example/4")
        XCTAssertEqual(NetworkLog.shared.snapshot().last?.responseBody, #"{"a":1}"#, "with its body, now the project allows it")
    }

    func testCallsBeforeTheSettingsAreDroppedIfKeroseenIsOffForTheProject() {
        NetworkLog.shared.settings = .init()
        record("https://a.example/1")
        NetworkLog.shared.settings = .init(recording: true, known: false) // the defaults standing in
        record("https://a.example/2")
        nativeCall("https://native.example/n")
        NetworkLog.shared.settings = .init(recording: false, known: true) // paused, switched off, or a refused key
        XCTAssertEqual(urls, [], "the kill switch: none kept, the helper's from meanwhile neither")
        record("https://a.example/3")
        // A helper's call that checked `recording` before the answer, recorded after it.
        nativeCall("https://native.example/late")
        XCTAssertEqual(urls, [], "nor any while it's off")

        NetworkLog.shared.settings = .init(recording: true, known: true) // back on
        XCTAssertEqual(urls, [], "the dropped ones don't come back")
        record("https://a.example/4")
        XCTAssertEqual(urls, ["https://a.example/4"])
    }

    func testOnlyTheFirstAnswerDropsWhatWasKept() {
        NetworkLog.shared.settings = .init(recording: true, known: true)
        record("https://a.example/1")
        NetworkLog.shared.settings = .init(recording: false, known: true) // paused later in the run
        XCTAssertEqual(urls, ["https://a.example/1"], "kept, as the helper's always were: nothing is sent while it's paused")
    }

    func testCallsBeforeTheSettingsAreKnownAreTheMostRecentFifty() {
        NetworkLog.shared.settings = .init()
        for i in 0..<70 { record("https://a.example/\(i)") }
        XCTAssertEqual(urls, (20..<70).map { "https://a.example/\($0)" }, "the default maxCalls before start")

        NetworkLog.shared.settings = .init(recording: true, known: false, maxCalls: 4) // the app's, while the defaults stand in
        record("https://a.example/70")
        XCTAssertEqual(urls, (67..<71).map { "https://a.example/\($0)" })
        NetworkLog.shared.settings = .init(recording: true, known: true, maxCalls: 4)
        XCTAssertEqual(urls.count, 4)
    }

    // MARK: From any thread

    func testCallsFromManyThreadsAreEachKeptOnce() {
        NetworkLog.shared.settings = .init(recording: true, known: true, maxCalls: 200)
        DispatchQueue.concurrentPerform(iterations: 200) { i in record("https://a.example/\(i)") }
        XCTAssertEqual(Set(urls), Set((0..<200).map { "https://a.example/\($0)" }))
    }

    func testCallsBeforeTheSettingsFromManyThreadsStayWithinTheBound() {
        NetworkLog.shared.settings = .init()
        DispatchQueue.concurrentPerform(iterations: 500) { i in record("https://a.example/\(i)") }
        XCTAssertEqual(urls.count, 50)
        XCTAssertEqual(Set(urls).count, 50, "no call twice")
        NetworkLog.shared.settings = .init(recording: true, known: true, maxCalls: 200)
        XCTAssertEqual(urls.count, 50)
    }

    func testTheFirstAnswerArrivingWhileCallsAreRecordedLosesOrRepeatsNone() {
        for round in 0..<20 {
            NetworkLog.shared.clear()
            NetworkLog.shared.settings = .init(recording: true, known: false, maxCalls: 200)
            let calls = 100
            DispatchQueue.concurrentPerform(iterations: calls + 1) { i in
                if i == calls / 2 {
                    NetworkLog.shared.settings = .init(recording: round % 2 == 0, known: true, maxCalls: 200)
                } else {
                    record("https://a.example/\(i)")
                }
            }
            let kept = urls
            XCTAssertEqual(Set(kept).count, kept.count, "round \(round): no call twice")
            if round % 2 == 0 {
                XCTAssertEqual(kept.count, calls, "round \(round): on, so every call is kept")
            } else {
                // Off: those before the answer dropped, those after not kept.
                XCTAssertEqual(kept, [], "round \(round)")
            }
        }
    }

    func testSettingsChangingWhileCallsAreRecordedNeverLeaveAnOffCallBehind() {
        NetworkLog.shared.settings = .init(recording: true, known: true, maxCalls: 200)
        DispatchQueue.concurrentPerform(iterations: 400) { i in
            if i % 50 == 0 {
                NetworkLog.shared.settings = .init(recording: i % 100 == 0, known: true, maxCalls: 200)
            } else {
                record("https://a.example/\(i)")
            }
        }
        NetworkLog.shared.settings = .init(recording: false, known: true, maxCalls: 200)
        let before = urls.count
        DispatchQueue.concurrentPerform(iterations: 50) { i in record("https://b.example/\(i)") }
        XCTAssertEqual(urls.count, before, "nothing while it's off")
        XCTAssertLessThanOrEqual(before, 200)
    }
}
