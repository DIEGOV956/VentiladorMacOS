import XCTest
@testable import VentiladorMacOS

final class HistoryRetentionTests: XCTestCase {
    func testFirstNewSamplePreservesLoadedDayOfTemperatureAndRPMHistory() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let yesterday = now.addingTimeInterval(-24 * 60 * 60)
        var temperatures = [
            TemperatureDataPoint(timestamp: yesterday, sensorId: "thermal.maximum", temperature: 72)
        ]
        var rpms = [
            FanRPMDataPoint(timestamp: yesterday, seriesID: "rpm.actual", rpm: 3_000)
        ]

        // This is the launch sequence: load yesterday's persisted points,
        // append the first fresh sample, then perform periodic pruning.
        temperatures.append(TemperatureDataPoint(timestamp: now, sensorId: "thermal.maximum", temperature: 51))
        rpms.append(FanRPMDataPoint(timestamp: now, seriesID: "rpm.actual", rpm: 2_000))
        ThermalHistoryRetentionPolicy.trimDashboardHistory(&temperatures, timestamp: \.timestamp, now: now)
        ThermalHistoryRetentionPolicy.trimDashboardHistory(&rpms, timestamp: \.timestamp, now: now)

        XCTAssertEqual(temperatures.map(\.timestamp), [yesterday, now])
        XCTAssertEqual(rpms.map(\.timestamp), [yesterday, now])
        XCTAssertEqual(temperatures.first?.temperature, 72)
        XCTAssertEqual(rpms.first?.rpm, 3_000)
    }

    func testDashboardPruningKeepsSevenDayBoundaryAndRemovesOlderPoints() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let boundary = now.addingTimeInterval(-7 * 24 * 60 * 60)
        let expired = boundary.addingTimeInterval(-1)
        var history = [
            TemperatureDataPoint(timestamp: now, sensorId: "thermal.composite", temperature: 50),
            TemperatureDataPoint(timestamp: expired, sensorId: "thermal.composite", temperature: 90),
            TemperatureDataPoint(timestamp: boundary, sensorId: "thermal.composite", temperature: 60)
        ]

        ThermalHistoryRetentionPolicy.trimDashboardHistory(&history, timestamp: \.timestamp, now: now)

        XCTAssertEqual(history.map(\.timestamp), [now, boundary])
    }

    func testLiveWindowIsIndependentFromSelectableDashboardWindow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let yesterday = now.addingTimeInterval(-24 * 60 * 60)

        XCTAssertEqual(now.timeIntervalSince(ThermalHistoryRetentionPolicy.liveCutoff(now: now)), 15 * 60)
        XCTAssertEqual(now.timeIntervalSince(ThermalHistoryRetentionPolicy.dashboardCutoff(now: now)), 7 * 24 * 60 * 60)
        XCTAssertLessThan(yesterday, ThermalHistoryRetentionPolicy.liveCutoff(now: now))
        XCTAssertGreaterThan(yesterday, ThermalHistoryRetentionPolicy.dashboardCutoff(now: now))
    }
}
