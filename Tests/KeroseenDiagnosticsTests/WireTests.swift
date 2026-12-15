import XCTest
@testable import KeroseenDiagnostics

/// The wire format, byte for byte: what the library writes to disk and sends
/// to `POST /api/app/diagnostics`. `Fixtures/` holds the golden copies;
/// `scripts/check-diagnostics-contract.sh` parses them with the API's own
/// schema (`AppDiagnosticItem`, `AppDiagnosticsInput` in keroseen's
/// `packages/api/src/contracts/diagnostics.ts`).
final class WireTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    static func golden(_ name: String) throws -> Data {
        var data = try Data(contentsOf: fixtures.appendingPathComponent(name))
        while data.last == UInt8(ascii: "\n") { data.removeLast() }
        return data
    }

    /// A handled error with every field: what `record` makes.
    static func fullItem() -> [String: Any] {
        let app = "229b9090-251a-38e3-998f-b2d5ac07e9e4"
        let uikit = "4b7f2e22-8c3d-3a5e-9f0a-1b2c3d4e5f60"
        return Wire.item(clientId: "0f8fad5b-d9cb-469f-a165-70867728950e", kind: .handled, context: Fixture.context,
                         occurredAt: "2026-11-07T08:00:00.123Z", images: [app: "AcmeShop", uikit: "UIKitCore"], appImages: ["AcmeShop"],
                         threads: [Wire.thread(attributed: true, frames: [Wire.frame(image: app, offset: 22292, address: 4_306_556_692),
                                                                           Wire.frame(image: uikit, offset: 1_234_567, address: 6_806_554_000)])],
                         fields: ["error": Wire.error(domain: "Acme.CheckoutError", code: 7, description: "Card declined for [redacted:email]",
                                                      context: "Checkout"),
                                  "screen": "Checkout › Payment"])
    }

    /// The fewest keys an item has: no app name, no description, context or screen.
    static func minimalItem() -> [String: Any] {
        var context = Fixture.context
        context.appName = nil
        let app = "229b9090-251a-38e3-998f-b2d5ac07e9e4"
        return Wire.item(clientId: "7c9e6679-7425-40de-944b-e07fc1f90ae7", kind: .handled, context: context, occurredAt: nil,
                         images: [app: "AcmeShop"], appImages: ["AcmeShop"],
                         threads: [Wire.thread(attributed: true, frames: [Wire.frame(image: app, offset: 16, address: 4_294_983_696)])],
                         fields: ["error": Wire.error(domain: "NSCocoaErrorDomain", code: -1, description: nil, context: nil)])
    }

    func testAHandledErrorIsByteForByteTheGoldenCopy() throws {
        XCTAssertEqual(String(decoding: try XCTUnwrap(Wire.encode(Self.fullItem())), as: UTF8.self),
                       String(decoding: try Self.golden("handled-item.json"), as: UTF8.self))
        XCTAssertEqual(String(decoding: try XCTUnwrap(Wire.encode(Self.minimalItem())), as: UTF8.self),
                       String(decoding: try Self.golden("handled-item-minimal.json"), as: UTF8.self))
    }

    func testAPostJoinsTheItemsAsTheyWereKept() throws {
        let items = [try XCTUnwrap(Wire.encode(Self.fullItem())), try XCTUnwrap(Wire.encode(Self.minimalItem()))]
        let body = Diagnostics.body(items)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), String(decoding: try Self.golden("post.json"), as: UTF8.self))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(Array(object.keys), ["items"], "only `items`: the API's post is strict")
        XCTAssertEqual(Diagnostics.body([]), Data(#"{"items":[]}"#.utf8))
    }

    func testOnlyTheContractsKeysAreWritten() throws {
        let item = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(Wire.encode(Self.fullItem()))) as? [String: Any])
        XCTAssertEqual(Set(item.keys), ["client_id", "kind", "app_context", "occurred_at", "images", "app_images", "threads", "error", "screen"])
        let context = try XCTUnwrap(item["app_context"] as? [String: Any])
        XCTAssertEqual(Set(context.keys), ["app_name", "app_version", "app_build", "channel", "device_model", "os_name", "os_version", "sdk_version"],
                       "never locale or pid: the API refuses them")
        let minimal = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(Wire.encode(Self.minimalItem()))) as? [String: Any])
        XCTAssertNil(minimal["occurred_at"], "a nil is left out")
        XCTAssertNil(minimal["screen"])
        XCTAssertEqual(Set((minimal["error"] as? [String: Any] ?? [:]).keys), ["domain", "code"])
        XCTAssertNil((minimal["app_context"] as? [String: Any])?["app_name"])
    }

    /// Step 0's out-of-bounds crash (its threads and binaries are the ones
    /// keroseen's API reduced from the same report for its own tests, step 4's
    /// `probe-crashes.json`), and the hang in Apple's documented shape, as the
    /// reduction makes them for a TestFlight 2.4 (118).
    static func metricKitItems() throws -> (crash: [String: Any], hang: [String: Any]) {
        func one(_ payload: DiagnosticPayload) throws -> [String: Any] {
            try XCTUnwrap(ReductionTests.reduce(payload).first?.item)
        }
        return (try one(try ReductionTests.probe("probe-out-of-bounds")), try one(try ReductionTests.hang()))
    }

    func testACrashAndAHangAreByteForByteTheGoldenCopies() throws {
        let (crash, hang) = try Self.metricKitItems()
        XCTAssertEqual(String(decoding: try XCTUnwrap(Wire.encode(crash)), as: UTF8.self),
                       String(decoding: try Self.golden("crash-item.json"), as: UTF8.self))
        XCTAssertEqual(String(decoding: try XCTUnwrap(Wire.encode(hang)), as: UTF8.self),
                       String(decoding: try Self.golden("hang-item.json"), as: UTF8.self))
    }

    func testACrashAndAHangCarryTheirKindsFieldsAndOnlyThose() throws {
        let (crash, hang) = try Self.metricKitItems()
        XCTAssertEqual(Set(crash.keys), ["client_id", "kind", "app_context", "occurred_at", "images", "app_images", "threads", "exception"])
        XCTAssertEqual(Set(hang.keys), ["client_id", "kind", "app_context", "occurred_at", "images", "app_images", "threads", "hang_duration_ms"])
        for item in [crash, hang] {
            XCTAssertEqual(Set((item["app_context"] as? [String: Any] ?? [:]).keys),
                           ["app_name", "app_version", "app_build", "channel", "device_model", "os_name", "os_version", "sdk_version"])
            let images = Set((item["images"] as? [String: String] ?? [:]).keys)
            for thread in item["threads"] as? [[String: Any]] ?? [] {
                XCTAssertEqual(Set(thread.keys), ["attributed", "frames"])
                for frame in thread["frames"] as? [[String: Any]] ?? [] {
                    XCTAssertTrue(images.contains(frame["image"] as? String ?? ""), "every frame names one of the item's binaries")
                    XCTAssertTrue(Set(frame.keys).isSubset(of: ["image", "offset", "address", "samples"]))
                }
            }
        }
    }

    func testAnEditKeepsTheRestAndAnUnreadableItemIsLeftAsItIs() throws {
        let crash = try XCTUnwrap(Wire.encode([
            "kind": "crash", "threads": [["attributed": true], ["attributed": false], ["attributed": false]],
            "exception": ["type": 1, "signal": 11, "composed_message": "Ana's card"],
        ]))
        let trimmed = Wire.edit(crash) { $0["threads"] = ($0["threads"] as? [Any])?.prefix(1).map { $0 } }
        XCTAssertEqual(String(decoding: trimmed, as: UTF8.self),
                       #"{"exception":{"composed_message":"Ana's card","signal":11,"type":1},"kind":"crash","threads":[{"attributed":true}]}"#)
        XCTAssertEqual(Wire.edit(Data("not json".utf8)) { $0 = [:] }, Data("not json".utf8))
    }

    // MARK: Answers

    func testEachAnswerIsActedOnAsTheAPISays() {
        let table: [(Int?, String?, Bool, PostOutcome)] = [
            (202, nil, false, .delete),
            (400, nil, false, .delete), // invalid_diagnostic
            (401, nil, false, .quiet),
            (403, nil, false, .delete),
            (404, nil, false, .delete), // the route isn't served
            (413, nil, false, .trim),
            (413, nil, true, .delete),  // still too large with one thread
            (429, "120", false, .wait(120)),
            (429, nil, false, .wait(60)),
            (429, "not a number", false, .wait(60)),
            (429, "0", false, .wait(1)),
            (429, "999999", false, .wait(86_400)),
            (503, "60", false, .backoff(atLeast: 60)), // backs off, at least as long as asked
            (500, nil, false, .backoff(atLeast: 0)),
            (408, nil, false, .backoff(atLeast: 0)),
            (200, nil, false, .backoff(atLeast: 0)), // something in front of the API
            (302, nil, false, .backoff(atLeast: 0)),
            (nil, nil, false, .backoff(atLeast: 0)), // no answer: DNS, TLS, a timeout
        ]
        for (status, retryAfter, trimmed, expected) in table {
            XCTAssertEqual(PostOutcome.decide(status: status, retryAfter: retryAfter, trimmed: trimmed), expected, "\(String(describing: status))")
        }
        XCTAssertEqual(PostOutcome.decide(status: nil, retryAfter: nil, trimmed: false, noPath: true), .offline, "no network to send on")
        for code: URLError.Code in [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive, .networkConnectionLost] {
            XCTAssertTrue(PostOutcome.isNoPath(code), "\(code)")
        }
        for code: URLError.Code in [.timedOut, .cannotFindHost, .secureConnectionFailed, .cancelled] {
            XCTAssertFalse(PostOutcome.isNoPath(code), "\(code)")
        }
    }

    func testBackoffDoublesToAnHourWithJitter() {
        XCTAssertEqual(PostOutcome.backoff(attempt: 1, random: 1), 5)
        XCTAssertEqual(PostOutcome.backoff(attempt: 2, random: 1), 10)
        XCTAssertEqual(PostOutcome.backoff(attempt: 1, random: 0), 2.5)
        XCTAssertEqual(PostOutcome.backoff(attempt: 40, random: 1), 3600)
        XCTAssertEqual(PostOutcome.backoff(attempt: 0, random: 2), 5)
    }

    // MARK: Text

    func testScrubbingTakesOutWhatCouldIdentifySomeoneOrLetThemIn() {
        let cases: [(String, String)] = [
            ("Card declined for ana@example.com", "Card declined for [redacted:email]"),
            ("GET https://api.acme.test/orders/42?token=abc&email=a%40b.c#x failed", "GET https://api.acme.test/orders/42 failed"),
            ("at https://ana:hunter2@acme.test/path", "at https://acme.test/path"),
            ("token eyJhbGciOi.eyJzdWIiOiIx.c2lnbmF0dXJl here", "token [redacted:jwt] here"),
            ("Authorization: Bearer abcdefghijklmnopqrstuvwxyz0123", "Authorization: Bearer [redacted:token]"),
            ("key sk_live_" + String(repeating: "a", count: 24), "key [redacted:key]"),
            ("ghp_" + String(repeating: "b", count: 36) + " and AKIA" + String(repeating: "C", count: 16), "[redacted:key] and [redacted:key]"),
            ("postgres://user@db.acme.test:5432/main down", "[redacted:db-url] down"),
            ("ssn 123-45-6789", "ssn [redacted:ssn]"),
            ("  The network connection was lost.  ", "The network connection was lost."),
        ]
        for (input, expected) in cases { XCTAssertEqual(Scrub.text(input, max: 1000), expected, input) }
        XCTAssertNil(Scrub.text(nil, max: 10))
        XCTAssertNil(Scrub.text("   ", max: 10), "nothing left is nothing")
        XCTAssertEqual(Scrub.text(String(repeating: "x", count: 1200), max: 1000)?.utf16.count, 1000)
        XCTAssertEqual(Scrub.text("o.brien+x@example.com wrote", max: 1000), "[redacted:email] wrote", "the email rule anchored, the same as before")
    }

    /// A long run of an email address's characters with no `@` was quadratic
    /// (20,000 characters, 3.9 s; 40,000, 14.6 s), on the caller's thread.
    func testALongTextIsScrubbedQuicklyAndCutFirstWithoutHalfAWord() {
        let started = Date()
        XCTAssertEqual(Scrub.text("Failed: " + String(repeating: "a", count: 400_000), max: 1000), "Failed:", "a word cut through is left out")
        XCTAssertEqual(Scrub.text(String(repeating: "a", count: 3_999), max: 1000)?.utf16.count, 1000, "under the cut, every rule runs over it all")
        XCTAssertEqual(Scrub.text(String(repeating: "a.b ", count: 100_000), max: 1000)?.utf16.count, 1000)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "linear, and cut first")
        // A token at the cut would be half there, too short for its rule: it's left out.
        let token = "Bearer " + String(repeating: "k", count: 40)
        XCTAssertEqual(Scrub.text(String(repeating: " ", count: 3_990) + token, max: 1000), "Bearer")
    }

    func testTextIsCutByUTF16CodeUnitsBetweenCharacters() {
        XCTAssertEqual("abc".cut(5), "abc")
        XCTAssertEqual("abcdef".cut(3), "abc")
        XCTAssertEqual("ab👍🏽cd".cut(3), "ab", "a character that doesn't fit whole is left out")
        XCTAssertEqual("ab👍🏽cd".cut(6), "ab👍🏽")
    }
}
