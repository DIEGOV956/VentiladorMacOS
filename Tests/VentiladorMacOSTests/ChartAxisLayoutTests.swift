import XCTest
@testable import VentiladorMacOS

final class ChartAxisLayoutTests: XCTestCase {
    func testCompactForecastDoesNotStackEveryTenDegreeLabel() {
        let axis = ChartAxisLayout(values: [50, 55, 60, 75], height: 55, minimumSpan: 20)
        XCTAssertLessThanOrEqual(axis.ticks.count, 2)
        XCTAssertTrue(axis.domain.contains(50))
        XCTAssertTrue(axis.domain.contains(75))
    }

    func testForecastAxisFocusesOnMeasuredRangeWithoutAnArbitraryZeroBaseline() {
        let axis = ChartAxisLayout(values: [50, 55, 60, 75], height: 132, minimumSpan: 20)
        XCTAssertGreaterThan(axis.domain.lowerBound, 0)
        XCTAssertLessThanOrEqual(axis.ticks.count, 3)
        XCTAssertTrue(axis.domain.contains(50))
        XCTAssertTrue(axis.domain.contains(75))
    }

    func testConstantAndMalformedSeriesKeepFiniteNondegenerateScales() {
        for values in [[55.0, 55], [.nan, 55, .infinity], []] {
            let axis = ChartAxisLayout(values: values, height: 132, minimumSpan: 20)
            XCTAssertTrue(axis.domain.lowerBound.isFinite)
            XCTAssertTrue(axis.domain.upperBound.isFinite)
            XCTAssertGreaterThan(axis.domain.upperBound, axis.domain.lowerBound)
            XCTAssertTrue(axis.ticks.allSatisfy(\.isFinite))
        }
    }

    func testRpmAxisUsesAReadableCountAndRetainsStoppedAndRunningValues() {
        let axis = ChartAxisLayout(values: [0, 2500, 6000], height: 120, minimumSpan: 1000)
        XCTAssertLessThanOrEqual(axis.ticks.count, 3)
        XCTAssertTrue(axis.domain.contains(0))
        XCTAssertTrue(axis.domain.contains(6000))
    }
}
