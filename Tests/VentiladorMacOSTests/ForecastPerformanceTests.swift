import Foundation
import XCTest
@testable import VentiladorMacOS

final class ForecastPerformanceTests: XCTestCase {
    private typealias History = [(date: Date, temperature: Double)]
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    /// Reference to the previous per-horizon pipeline. Keep it independent of
    /// prepare so sharing the fit cannot silently change filtering or anchoring.
    private func legacyPrediction(
        _ history: History,
        ahead: Double,
        minR2: Double = 0.60
    ) -> (temperature: Double, slope: Double, r2: Double)? {
        let recent = history.filter {
            $0.temperature.isFinite && $0.date > now.addingTimeInterval(-90) &&
                $0.date <= now.addingTimeInterval(1)
        }.sorted { $0.date < $1.date }
        guard recent.count >= 4, let first = recent.first, let last = recent.last else { return nil }
        let points = recent.map { (t: $0.date.timeIntervalSince(first.date), temp: $0.temperature) }
        let fit = LinearRegressionForecaster.fit(points)
        guard fit.m.isFinite, fit.r2 >= minR2 else { return nil }
        let predicted = last.temperature + fit.m * (max(now.timeIntervalSince(last.date), 0) + ahead)
        guard predicted.isFinite else { return nil }
        return (min(max(predicted, 5), 115), fit.m, fit.r2)
    }

    private func legacyThreshold(_ history: History, threshold: Double) -> Double? {
        guard let current = legacyPrediction(history, ahead: 0), current.slope > 0.02 else { return nil }
        guard threshold > current.temperature else { return 0 }
        let seconds = (threshold - current.temperature) / current.slope
        return seconds.isFinite && seconds >= 0 && seconds <= 7200 ? seconds : nil
    }

    private func legacyTrend(_ history: History) -> LinearRegressionForecaster.TrendStatus {
        guard let current = legacyPrediction(history, ahead: 0, minR2: 0.50) else { return .stable }
        switch current.slope * 60 {
        case ...(-1.0): return .cooling
        case (-1.0)..<(0.5): return .stable
        case (0.5)..<(2.5): return .rising
        default: return .rapidRising
        }
    }

    private func assertEqual(
        _ actual: Double?, _ expected: Double?,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        switch (actual, expected) {
        case let (actual?, expected?):
            XCTAssertEqual(actual, expected, accuracy: 1e-9, file: file, line: line)
        case (nil, nil): break
        default: XCTFail("Forecast availability changed", file: file, line: line)
        }
    }

    private func history(_ temperatures: [Double], latestAge: Double = 0, interval: Double = 10) -> History {
        temperatures.enumerated().map { index, temperature in
            (now.addingTimeInterval(-latestAge - Double(temperatures.count - 1 - index) * interval), temperature)
        }
    }

    @MainActor
    func testSinglePreparedFitPreservesLegacyForecastOutputs() {
        var unordered = history([52, 54, 56, 58])
        unordered.append((now.addingTimeInterval(-2), .nan))
        unordered.append((now.addingTimeInterval(-90), 1_000))
        unordered.append((now.addingTimeInterval(2), 1_000))
        unordered.reverse()
        var nearFuture = history([52, 54, 56, 58])
        nearFuture.append((now.addingTimeInterval(0.5), 58.1))
        let cases: [History] = [
            history([52, 54, 56, 58]),
            history([70, 68, 66, 64]),
            history([40, 45, 50, 55], latestAge: 30),
            history([50, 54.5, 51.5, 57]),
            history([50, 50, 50, 50]),
            history([100, 105, 110, 115]),
            history([8, 7, 6, 5]),
            history([50, 51, 52]),
            history([50, 51, 52, 53], latestAge: 100),
            history([50, 51, 52, 53], interval: 0),
            unordered, nearFuture, []
        ]
        for samples in cases {
            let service = ThermalForecastService()
            service.update(history: samples, now: now)
            let expected30 = legacyPrediction(samples, ahead: 30)
            assertEqual(service.temp30s, expected30?.temperature)
            assertEqual(service.temp60s, legacyPrediction(samples, ahead: 60)?.temperature)
            assertEqual(service.secondsToWarning, legacyThreshold(samples, threshold: 75))
            assertEqual(service.secondsToThrottle, legacyThreshold(samples, threshold: 92))
            XCTAssertEqual(service.slopePerMinute, (expected30?.slope ?? 0) * 60, accuracy: 1e-9)
            XCTAssertEqual(service.r2, expected30?.r2 ?? 0, accuracy: 1e-9)
            XCTAssertEqual(service.trend, legacyTrend(samples))
        }
    }

    @MainActor
    func testTrendRetainsLowerConfidenceThresholdThanPredictions() throws {
        let samples = history([50, 54.5, 51.5, 57])
        let prepared = try XCTUnwrap(LinearRegressionForecaster.prepare(history: samples, now: now))
        XCTAssertGreaterThanOrEqual(prepared.r2, 0.50)
        XCTAssertLessThan(prepared.r2, 0.60)
        XCTAssertEqual(prepared.trend(), .rapidRising)
        XCTAssertNil(prepared.predict(secondsAhead: 30))
        XCTAssertNil(prepared.secondsToThreshold(75))
        let service = ThermalForecastService()
        service.update(history: samples, now: now)
        XCTAssertEqual(service.trend, .rapidRising)
        XCTAssertNil(service.temp30s)
        XCTAssertNil(service.temp60s)
        XCTAssertEqual(service.slopePerMinute, 0)
        XCTAssertEqual(service.r2, 0)
    }

    func testPreparedForecastRetainsInputValidationAndThresholdCap() throws {
        let prepared = try XCTUnwrap(LinearRegressionForecaster.prepare(
            history: history([50, 50.3, 50.6, 50.9]), now: now
        ))
        for invalid in [-1.0, .nan, .infinity, -.infinity] {
            XCTAssertNil(prepared.predict(secondsAhead: invalid))
        }
        for invalid in [-0.1, 1.1, .nan, .infinity] {
            XCTAssertNil(prepared.predict(secondsAhead: 30, minR2: invalid))
        }
        for invalid in [19.99, .nan, .infinity, -.infinity] {
            XCTAssertNil(prepared.secondsToThreshold(invalid))
        }
        XCTAssertNil(prepared.secondsToThreshold(1_000))
        XCTAssertEqual(prepared.secondsToThreshold(20), 0)
        XCTAssertEqual(prepared.predict(secondsAhead: 0)?.predictedTemp, 50.9)
        let duplicateTimes = try XCTUnwrap(LinearRegressionForecaster.prepare(
            history: history([50, 50, 50, 50], interval: 0), now: now
        ))
        XCTAssertNil(duplicateTimes.predict(secondsAhead: 30))
        XCTAssertEqual(duplicateTimes.predict(secondsAhead: 30, minR2: 0)?.predictedTemp, 50)
        XCTAssertEqual(duplicateTimes.trend(), .stable)
    }
}
