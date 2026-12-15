import XCTest
@testable import KeroseenDiagnostics

/// MetricKit's own subscriber, as far as a Simulator takes it: MetricKit
/// delivers nothing there, and its payloads can't be made in a test, so what
/// a payload becomes is `ReductionTests`' and `DiagnosticsTests`' (through a
/// fake source), and a real crash and hang are the device checks in
/// RELEASING.md.
final class MetricKitSourceTests: XCTestCase {
    func testTheLibraryUsesMetricKitsSubscriberOnIOS16Point1AndLater() {
        let d = Diagnostics(folder: Fixture.folder(), host: FakeCore(nil).host, configuration: .ephemeral)
        XCTAssertTrue(d.makeSource?() is MetricKitSource)
        XCTAssertTrue(d.subscribes)
    }

    func testItSubscribesReadsWhatWasHandedOverBeforeAndStops() {
        let source = MetricKitSource()
        // Subscribes and reads the past payloads: none on a Simulator.
        source.start { _ in XCTFail("a Simulator has no MetricKit payloads") }
        source.didReceive([])
        source.stop()
        source.stop()
        // After `stop` nothing reaches the library, even if MetricKit's queue is still delivering.
        source.didReceive([])
        // And it can start again (the project turns crash reports back on).
        source.start { _ in XCTFail("a Simulator has no MetricKit payloads") }
        source.stop()
    }

    /// Answers `dictionaryRepresentation` as a payload does: here by raising
    /// (inside Foundation, or by name) or with what it's given.
    final class FakePayload: NSObject {
        let answer: () -> NSDictionary?
        init(_ answer: @escaping () -> NSDictionary?) { self.answer = answer }
        @objc func dictionaryRepresentation() -> NSDictionary? { answer() }
    }

    func testTheShimSendsTheSerializerInsideACatchAndNamesWhatItRaised() throws {
        // Raised inside Foundation, as MetricKit's serializer raised one.
        XCTAssertThrowsError(try DiagnosticPayload.dictionary(of: FakePayload { NSArray().object(at: 1) as? NSDictionary })) { error in
            XCTAssertEqual((error as? SerializerThrew)?.name, "NSRangeException")
        }
        // Raised by name.
        XCTAssertThrowsError(try DiagnosticPayload.dictionary(of: FakePayload {
            NSException(name: NSExceptionName("KeroseenTestException"), reason: "never sent", userInfo: nil).raise()
            return nil
        })) { error in
            XCTAssertEqual((error as? SerializerThrew)?.name, "KeroseenTestException")
        }
        // Nothing raised: what it answered.
        XCTAssertEqual(try DiagnosticPayload.dictionary(of: FakePayload { ["crashDiagnostics": []] }) as NSDictionary?, ["crashDiagnostics": []])
        XCTAssertNil(try DiagnosticPayload.dictionary(of: FakePayload { nil }))
    }
}
