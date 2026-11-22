import XCTest
@testable import VentiladorMacOS

final class BatteryCacheTests: XCTestCase {
    func testFailureAfterSuccessRetriesSoonWithoutPretendingTheValueIsNew() {
        let start = ContinuousClock.now
        var cache = BatteryCapacityCachePolicy()
        XCTAssertTrue(cache.beginRefresh(at: start))
        cache.recordResult(82, at: start)
        XCTAssertFalse(cache.beginRefresh(at: start.advanced(by: .seconds(299))))
        XCTAssertTrue(cache.beginRefresh(at: start.advanced(by: .seconds(300))))
        cache.recordResult(nil, at: start.advanced(by: .seconds(301)))
        XCTAssertEqual(cache.maximumCapacity(at: start.advanced(by: .seconds(350))), 82)
        XCTAssertFalse(cache.beginRefresh(at: start.advanced(by: .seconds(359))))
        XCTAssertTrue(cache.beginRefresh(at: start.advanced(by: .seconds(360))))
        cache.recordResult(.nan, at: start.advanced(by: .seconds(361)))
        XCTAssertNil(cache.maximumCapacity(at: start.advanced(by: .seconds(600))))
    }

    func testSuccessfulRefreshRenewsExpiryAndRejectsImpossiblePercentages() {
        let start = ContinuousClock.now
        var cache = BatteryCapacityCachePolicy()
        XCTAssertTrue(cache.beginRefresh(at: start))
        cache.recordResult(82, at: start)
        XCTAssertTrue(cache.beginRefresh(at: start.advanced(by: .seconds(300))))
        cache.recordResult(81, at: start.advanced(by: .seconds(301)))
        XCTAssertEqual(cache.maximumCapacity(at: start.advanced(by: .seconds(900))), 81)
        XCTAssertNil(cache.maximumCapacity(at: start.advanced(by: .seconds(901))))
        cache.recordResult(101, at: start.advanced(by: .seconds(902)))
        XCTAssertNil(cache.maximumCapacity(at: start.advanced(by: .seconds(902))))
        XCTAssertNil(cache.maximumCapacity(at: start.advanced(by: .seconds(-1))))
    }

    func testMacOSReportCanProvideHealthWithoutRegistryCapacityKeys() {
        let battery = BatteryHealthPolicy.telemetry(properties: [:], reportedMaximumCapacity: 82)
        XCTAssertTrue(battery.isAvailable)
        XCTAssertEqual(battery.healthPercentage, 82)
        XCTAssertEqual(battery.healthSource, .macOS)
        XCTAssertNil(battery.rawMaxCapacity)
        XCTAssertNil(battery.designCapacity)
    }
}
