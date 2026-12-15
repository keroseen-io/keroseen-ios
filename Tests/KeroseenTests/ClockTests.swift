import XCTest
@testable import Keroseen

/// The times the sheet and the recording bar show (`0:42`).
final class ClockTests: XCTestCase {
    func testTheClockReadsMinutesAndSeconds() {
        XCTAssertEqual(Duration.clock(0), "0:00")
        XCTAssertEqual(Duration.clock(42.9), "0:42", "whole seconds, rounded down")
        XCTAssertEqual(Duration.clock(180), "3:00")
        XCTAssertEqual(Duration.clock(-3), "0:00", "never negative")
        XCTAssertEqual(Duration.clock(3725), "62:05", "minutes past the hour")
    }
}
