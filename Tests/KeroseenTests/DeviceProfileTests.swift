import XCTest
@testable import Keroseen

final class DeviceProfileTests: XCTestCase {
    private func sample(_ memory: Int) -> AppDeviceSample {
        ["memory_free_mb": memory, "thermal_level": 1]
    }

    func testKeepsOnlyTheLastMinuteOldestFirst() {
        let p = DeviceProfile()
        for i in 0..<20 { p.record(sample(i), at: i * 5) } // 0 to 95 s
        let out = p.samples(now: 95)
        XCTAssertEqual(out.first?["memory_free_mb"], 7) // 35 s, exactly a minute old
        XCTAssertEqual(out.last?["memory_free_mb"], 19)
        XCTAssertEqual(out.first?["seconds_ago"], 60)
        XCTAssertEqual(out.last?["seconds_ago"], 0)
        XCTAssertLessThanOrEqual(out.count, 13, "the API takes up to 20")
    }

    func testOlderThanAMinuteIsLeftOutEvenWithNoNewReading() {
        let p = DeviceProfile()
        p.record(sample(1), at: 0)
        XCTAssertEqual(p.samples(now: 61), [])
        XCTAssertEqual(p.samples(now: 10).count, 1)
    }

    func testStartReadsOnAUtilityQueueAndStopStops() {
        let p = DeviceProfile()
        XCTAssertFalse(p.isRunning)
        p.start()
        p.start() // twice is once
        XCTAssertTrue(p.isRunning)
        let read = expectation(description: "a reading")
        DispatchQueue.global().async {
            for _ in 0..<100 where p.samples().isEmpty { usleep(20_000) }
            read.fulfill()
        }
        wait(for: [read], timeout: 5)
        p.stop()
        XCTAssertFalse(p.isRunning)
        XCTAssertNotNil(p.samples().first?["thermal_level"])
    }

    /// Readings every 50 ms: once stopped, the count stays where it was.
    func testNoReadingsAfterStop() {
        let p = DeviceProfile(interval: 50)
        p.start()
        for _ in 0..<250 where p.samples().count < 2 { usleep(20_000) }
        XCTAssertGreaterThanOrEqual(p.samples().count, 2, "it reads at its interval")
        p.stop()
        p.stop() // twice is once
        usleep(120_000) // a reading already under way finishes
        let stopped = p.samples().count
        XCTAssertLessThan(stopped, DeviceProfile.capacity, "room to grow, so a timer still running would show")
        usleep(500_000) // ten intervals
        XCTAssertEqual(p.samples().count, stopped, "no readings after stop()")
        p.start()
        for _ in 0..<250 where p.samples().count <= stopped { usleep(20_000) }
        XCTAssertGreaterThan(p.samples().count, stopped, "and it starts again")
        p.stop()
    }

    func testThermalLevelsAreTheSystemsZeroToThree() {
        XCTAssertEqual(ProcessInfo.ThermalState.nominal.rawValue, 0)
        XCTAssertEqual(ProcessInfo.ThermalState.critical.rawValue, 3)
    }

    func testOnTheWireInTheContractsKeysAndLeftOutWhenTheDeviceSwitchIsOff() throws {
        var context = WireEncodingTests.context()
        context.deviceProfile = [["seconds_ago": 5, "memory_free_mb": 900, "thermal_level": 2]]
        let json = try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(context)) as? [String: Any]
        let first = (json?["device_profile"] as? [[String: Any]])?.first
        XCTAssertEqual(Set(first?.keys.map { $0 } ?? []), ["seconds_ago", "memory_free_mb", "thermal_level"])
        XCTAssertEqual(first?["thermal_level"] as? Int, 2)
        XCTAssertNil(ReportBuilder.minimalContext(context).deviceProfile)

        let without = try JSONSerialization.jsonObject(with: WireJSON.encoder().encode(WireEncodingTests.context())) as? [String: Any]
        XCTAssertNil(without?["device_profile"], "an empty profile isn't sent")
    }

    func testSurvivesARetryThroughTheQueue() throws {
        var context = WireEncodingTests.context()
        context.deviceProfile = [sample(1)]
        let back = try JSONDecoder().decode(AppContext.self, from: WireJSON.encoder().encode(context))
        XCTAssertEqual(back.deviceProfile, [sample(1)])
    }
}
