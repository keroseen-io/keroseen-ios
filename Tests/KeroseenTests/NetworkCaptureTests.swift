import XCTest
@testable import Keroseen

/// `Keroseen.instrument(_:)`: requests still work exactly as before, and
/// what's recorded is method, address, status and timing only.
/// `Authorization` and `Cookie` are never recorded; bodies only when on.
final class NetworkCaptureTests: XCTestCase {
    var session: URLSession!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        NetworkLog.shared.clear()
        NetworkLog.shared.settings = .init(recording: true, bodies: false, maxBodyBytes: 4096, maxCalls: 50)
        let config = MockURLProtocol.configuration() // the "network" behind the helper
        Keroseen.instrument(config)
        session = URLSession(configuration: config)
    }

    override func tearDown() {
        session.invalidateAndCancel()
        NetworkLog.shared.settings = .init()
        NetworkLog.shared.clear()
        super.tearDown()
    }

    private func secretRequest() -> URLRequest {
        var request = URLRequest(url: URL(string: "https://jo:hunter2@api.example.com/v1/cards?token=abc123&page=2#frag")!)
        request.setValue("Bearer sk_live_secret", forHTTPHeaderField: "Authorization")
        request.setValue("session=cookie-value", forHTTPHeaderField: "Cookie")
        return request
    }

    func testInstrumentPutsTheHelperFirstOnce() {
        let config = URLSessionConfiguration.ephemeral
        Keroseen.instrument(config)
        Keroseen.instrument(config)
        XCTAssertEqual(config.protocolClasses?.filter { $0 == KeroseenURLProtocol.self }.count, 1)
        XCTAssertTrue(config.protocolClasses?.first == KeroseenURLProtocol.self)
    }

    func testRequestsPassThroughUnchangedAndOnlyMetadataIsRecorded() async throws {
        MockURLProtocol.enqueue(.json(200, ["cards": [["last4": "4242"]]]))
        let (data, response) = try await session.data(for: secretRequest())

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(try jsonObject(data)["cards"] as? [[String: String]], [["last4": "4242"]], "the app gets the real body")
        let sent = try XCTUnwrap(MockURLProtocol.seen.first)
        XCTAssertEqual(sent.header("Authorization"), "Bearer sk_live_secret", "the server still gets the app's headers")
        XCTAssertEqual(sent.request.url?.query, "token=abc123&page=2", "and the query")

        let entry = try XCTUnwrap(NetworkLog.shared.snapshot().last)
        XCTAssertEqual(entry.url, "https://api.example.com/v1/cards")
        XCTAssertEqual(entry.method, "GET")
        XCTAssertEqual(entry.status, 200)
        XCTAssertTrue(entry.ok)
        XCTAssertNil(entry.errorMessage)
        XCTAssertGreaterThanOrEqual(entry.durationMs, 0)
        XCTAssertNil(entry.requestBody)
        XCTAssertNil(entry.responseBody)

        let json = String(decoding: try WireJSON.encoder().encode(entry), as: UTF8.self)
        for secret in ["sk_live_secret", "Bearer", "cookie-value", "session=", "abc123", "hunter2", "jo:", "frag", "4242", "Authorization", "Cookie"] {
            XCTAssertFalse(json.contains(secret), "\(secret) must never be recorded: \(json)")
        }
        XCTAssertEqual(Set(try jsonObject(Data(json.utf8)).keys), WireEncodingTests.networkRequestKeys)
    }

    func testFailuresAreRecordedAndPassedOn() async throws {
        MockURLProtocol.enqueue(.offline())
        do {
            _ = try await session.data(from: URL(string: "https://api.example.com/health")!)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
        let entry = try XCTUnwrap(NetworkLog.shared.snapshot().last)
        XCTAssertNil(entry.status)
        XCTAssertFalse(entry.ok)
        XCTAssertNotNil(entry.errorMessage)
    }

    func testServerErrorsAreNotOK() async throws {
        MockURLProtocol.enqueue(.status(503))
        var request = URLRequest(url: URL(string: "https://api.example.com/pay")!)
        request.httpMethod = "post"
        _ = try await session.data(for: request)
        let entry = try XCTUnwrap(NetworkLog.shared.snapshot().last)
        XCTAssertEqual(entry.status, 503)
        XCTAssertEqual(entry.method, "POST")
        XCTAssertFalse(entry.ok)
    }

    func testBodiesWhenOnAreRedactedAndCapped() async throws {
        NetworkLog.shared.settings = .init(recording: true, bodies: true, maxBodyBytes: 200, maxCalls: 50)
        MockURLProtocol.enqueue(.json(200, ["name": "Jo", "access_token": "tok_123", "card": ["number": "4242424242424242"], "items": [["password": "pw"]]]))
        var request = URLRequest(url: URL(string: "https://api.example.com/login")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["email": "jo@example.com", "password": "hunter2"])
        _ = try await session.data(for: request)

        let sent = try XCTUnwrap(MockURLProtocol.seen.first)
        XCTAssertEqual(try jsonObject(sent.body)["password"] as? String, "hunter2", "the real body still goes to the server")

        let entry = try XCTUnwrap(NetworkLog.shared.snapshot().last)
        let requestBody = try XCTUnwrap(entry.requestBody)
        let responseBody = try XCTUnwrap(entry.responseBody)
        XCTAssertTrue(requestBody.contains("jo@example.com"))
        XCTAssertFalse(requestBody.contains("hunter2"))
        XCTAssertFalse(responseBody.contains("tok_123"))
        XCTAssertFalse(responseBody.contains("4242"))
        XCTAssertFalse(responseBody.contains("\"pw\""))
        XCTAssertTrue(responseBody.contains("Jo"))

        MockURLProtocol.enqueue(.json(200, ["big": String(repeating: "x", count: 500)]))
        _ = try await session.data(from: URL(string: "https://api.example.com/big")!)
        XCTAssertEqual(NetworkLog.shared.snapshot().last?.responseBody, "[over 200 bytes, not kept]", "a cut-off body can't be redacted, so it isn't kept")
    }

    func testNothingIsRecordedWhileTheSDKIsOff() async throws {
        NetworkLog.shared.settings = .init(recording: false)
        MockURLProtocol.enqueue(.json(200, ["ok": true]))
        let (data, _) = try await session.data(from: URL(string: "https://api.example.com/x")!)
        XCTAssertEqual(try jsonObject(data)["ok"] as? Bool, true, "the request still works")
        XCTAssertTrue(NetworkLog.shared.snapshot().isEmpty)
    }

    func testOnlyTheMostRecentCallsAreKept() {
        NetworkLog.shared.settings = .init(recording: true, bodies: false, maxBodyBytes: 0, maxCalls: 3)
        for i in 0..<5 {
            NetworkLog.shared.record(NetworkRequest(url: "u\(i)", method: "GET", status: 200, durationMs: 1, ok: true, errorMessage: nil, timestamp: "t"))
        }
        XCTAssertEqual(NetworkLog.shared.snapshot().map(\.url), ["u2", "u3", "u4"])
    }

    func testRedactionRules() {
        XCTAssertEqual(NetworkRedaction.sanitizedURL(URL(string: "http://a:b@localhost:8787/api/x?y=1#z")), "http://localhost:8787/api/x")
        XCTAssertEqual(NetworkRedaction.sanitizedURL(URL(string: "https://h.example/app;jsessionid=ABC123/x;v=2?y=1")), "https://h.example/app/x",
                       "`;` path parameters dropped, as keroseen-android drops them")
        XCTAssertEqual(NetworkRedaction.redactForm("user=jo&password=x&otp_code=1&page=2"), "user=jo&password=[redacted]&otp_code=[redacted]&page=2")
        XCTAssertTrue(NetworkRedaction.isSensitiveKey("X-Api-Key".replacingOccurrences(of: "-", with: "_")))
        XCTAssertTrue(NetworkRedaction.isSensitiveKey("refreshToken"))
        XCTAssertFalse(NetworkRedaction.isSensitiveKey("name"))
        XCTAssertEqual(NetworkRedaction.body(Data([0xFF, 0xD8]), contentType: "image/jpeg", cap: 100, complete: true), "[2 bytes, image/jpeg, not kept]")
        XCTAssertNil(NetworkRedaction.body(nil, contentType: "application/json", cap: 100, complete: true))
        XCTAssertEqual(NetworkRedaction.body(Data("hello".utf8), contentType: "text/plain", cap: 100, complete: true), "hello")
        XCTAssertEqual(NetworkRedaction.body(Data("hello".utf8), contentType: "text/plain", cap: 100, complete: false), "[over 100 bytes, not kept]")
    }
}
