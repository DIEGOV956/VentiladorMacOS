import XCTest
@testable import VentiladorMacOS

final class HistoryChartInspectionTests: XCTestCase {
    private func point(_ seconds: Double, _ id: String = "maximum", _ temperature: Double = 60) -> TemperatureDataPoint {
        .init(timestamp: Date(timeIntervalSinceReferenceDate: seconds), sensorId: id, temperature: temperature)
    }

    func testDefaultReadoutUsesLatestSampleEvenWhenInputIsUnsorted() {
        let result = HistoryChartInspection.nearest(to: nil, in: [point(20), point(10)])
        XCTAssertEqual(result?.timestamp, point(20).timestamp)
    }

    func testInspectionSnapsToMeasuredTimeAndKeepsSeriesTogether() {
        let result = HistoryChartInspection.nearest(to: point(19).timestamp,
            in: [point(10), point(20, "maximum", 70), point(20, "composite", 55)])
        XCTAssertEqual(result?.timestamp, point(20).timestamp)
        XCTAssertEqual(result?.readings.map(\.temperature), [55, 70])
    }

    func testInspectionDoesNotInventReadingsForAnUnsampledSeries() {
        let result = HistoryChartInspection.nearest(to: point(19).timestamp,
            in: [point(10, "composite"), point(20, "maximum")])
        XCTAssertEqual(result?.readings.map(\.sensorId), ["maximum"])
    }

    func testEquidistantSamplesPreferEarlierObservation() {
        let result = HistoryChartInspection.nearest(to: point(15).timestamp, in: [point(20), point(10)])
        XCTAssertEqual(result?.timestamp, point(10).timestamp)
    }

    func testEmptyOrNonfiniteDataCannotCreateAReadout() {
        XCTAssertNil(HistoryChartInspection.nearest(to: nil, in: []))
        XCTAssertNil(HistoryChartInspection.nearest(to: nil, in: [point(10, "maximum", .nan)]))
        XCTAssertNil(HistoryChartInspection.nearest(to: Date(timeIntervalSinceReferenceDate: .nan), in: [point(10)]))
    }

    func testSharedTimeDomainIncludesEarlierEventsAndBothChartEndpoints() {
        let domain = HistoryChartInspection.timeDomain(timestamps: [point(20).timestamp, point(3).timestamp, point(35).timestamp])
        XCTAssertEqual(domain.lowerBound, point(3).timestamp)
        XCTAssertEqual(domain.upperBound, point(35).timestamp)
    }

    func testSingleSampleAndEmptyDomainsRemainNondegenerate() {
        let time = point(10).timestamp
        for timestamps in [[], [time]] {
            let domain = HistoryChartInspection.timeDomain(timestamps: timestamps, fallback: time)
            XCTAssertGreaterThan(domain.upperBound, domain.lowerBound)
            XCTAssertTrue(domain.contains(time))
        }
    }

    func testInspectionMatchesOriginalForScrambledSparseAndInvalidSeries() {
        var points: [TemperatureDataPoint] = (0..<500).map { index in
            let seconds = Double((index * 37) % 71) * 0.5 - 10
            let sensorID = "sensor-\((index * 3) % 11)"
            let temperature = index % 13 == 0 ? Double.nan : Double(30 + index % 70)
            return point(seconds, sensorID, temperature)
        }
        points += [point(.nan), point(.infinity), point(-.infinity), point(100, "maximum", .infinity)]
        let requests: [Date?] = [nil, point(-100).timestamp, point(100).timestamp,
                                 point(.nan).timestamp, point(.infinity).timestamp] +
            (0..<150).map { point(Double($0) * 0.25 - 11).timestamp }
        for requested in requests {
            let expected = HistoryChartInspectionReference.nearest(to: requested, in: points)
            let actual = HistoryChartInspection.nearest(to: requested, in: points)
            XCTAssertEqual(actual?.timestamp, expected?.timestamp)
            XCTAssertEqual(actual?.readings.map(\.sensorId), expected?.readings.map(\.sensorId))
            XCTAssertEqual(actual?.readings.map(\.temperature), expected?.readings.map(\.temperature))
        }
    }

    func testInspectionPreservesTieBreakingWhenFiniteDateDistancesOverflow() {
        let points = [point(-Double.greatestFiniteMagnitude / 2), point(-Double.greatestFiniteMagnitude)]
        let requested = point(Double.greatestFiniteMagnitude).timestamp
        let expected = HistoryChartInspectionReference.nearest(to: requested, in: points)
        let actual = HistoryChartInspection.nearest(to: requested, in: points)
        XCTAssertEqual(actual?.timestamp, expected?.timestamp)
        XCTAssertEqual(actual?.readings.map(\.sensorId), expected?.readings.map(\.sensorId))
    }

    func testTimeDomainMatchesOriginalWithInvalidAndRepeatedDates() {
        let fallback = point(40).timestamp
        for timestamps in [[], [point(.nan).timestamp], [point(10).timestamp, point(10).timestamp],
                           [point(20).timestamp, point(.infinity).timestamp, point(-10).timestamp,
                            point(.nan).timestamp, point(35).timestamp]] {
            XCTAssertEqual(HistoryChartInspection.timeDomain(timestamps: timestamps, fallback: fallback),
                           HistoryChartInspectionReference.timeDomain(timestamps: timestamps, fallback: fallback))
        }
    }
}
