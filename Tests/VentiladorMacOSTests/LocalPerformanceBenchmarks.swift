import Foundation
import XCTest
@testable import VentiladorMacOS

/// Opt-in Release benchmarks with deterministic inputs and no SMC or personal
/// learning data. Run with VENTILADOR_BENCHMARKS=1 and --filter LocalPerformanceBenchmarks.
/// References repeat current validation/fit work; they are not an archived binary.
final class LocalPerformanceBenchmarks: XCTestCase {
    private func requireBenchmarks() throws {
        #if DEBUG
        throw XCTSkip("Benchmarks require swift test -c release")
        #else
        guard ProcessInfo.processInfo.environment["VENTILADOR_BENCHMARKS"] == "1" else {
            throw XCTSkip("Run explicitly in Release with VENTILADOR_BENCHMARKS=1")
        }
        #endif
    }

    private func record(name: String, iterations: Int, operation: () -> Double) {
        var samples: [Double] = []
        var checksum = 0.0
        for trial in 0..<6 {
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<iterations {
                checksum += operation()
            }
            let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            if trial > 0 { samples.append(milliseconds) }
        }
        let median = samples.sorted()[samples.count / 2]
        XCTAssertTrue(checksum.isFinite)
        XCTAssertGreaterThan(checksum, 0)
        print("PERF_METRIC name=\(name) iterations=\(iterations) median_ms=\(median) checksum=\(checksum)")
    }

    func testNeuralInferenceReleaseBenchmark() throws {
        try requireBenchmarks()
        var network = ThermalNeuralNetwork()
        // Replace random initialization so before/after use identical weights.
        network.layer1 = deterministicLayer(inputs: 10, outputs: 16)
        network.layer2 = deterministicLayer(inputs: 16, outputs: 8)
        network.layer3 = deterministicLayer(inputs: 8, outputs: 1)
        network.layer3.biases = [0.75]
        let features = [0.65, 0.42, 0.38, 0.71, 0.26, 0.55, 0.12, 0.83, 0.33, 0.61]
        let reference = repeatedValidationPrediction(network: network, features: features)
        let optimized = network.predictReadOnly(features: features)
        XCTAssertGreaterThan(reference, 30)
        XCTAssertLessThan(reference, 115)
        XCTAssertEqual(optimized, reference, accuracy: 1e-9)
        record(name: "neural_inference_repeated_validation_reference", iterations: 20_000) {
            repeatedValidationPrediction(network: network, features: features)
        }
        record(name: "neural_inference_single_validation", iterations: 20_000) {
            network.predictReadOnly(features: features)
        }
    }

    @MainActor
    func testForecastPipelineReleaseBenchmark() throws {
        try requireBenchmarks()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let history: [(date: Date, temperature: Double)] = (0..<180).map { index in
            let offset = Double(index - 179) * 0.5
            let base = 50.0 + Double(index) * 0.08
            let noise = Double(index % 7) * 0.02
            return (date: now.addingTimeInterval(offset), temperature: base + noise)
        }
        let forecast = ThermalForecastService()
        let reference = repeatedFitForecast(history: history, now: now)
        forecast.update(history: history, now: now)
        assertForecastsEqual(snapshot(forecast), reference)
        record(name: "forecast_pipeline_repeated_fit_reference", iterations: 2_000) {
            repeatedFitForecast(history: history, now: now).checksum
        }
        // Identical inputs isolate forecast calculation. Publication is already
        // settled, so neither this metric nor its reference measures UI updates.
        record(name: "forecast_pipeline_shared_fit", iterations: 2_000) {
            forecast.update(history: history, now: now)
            return snapshot(forecast).checksum
        }
    }

    func testHistoryInspectionReleaseBenchmark() throws {
        try requireBenchmarks()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        // The dashboard retains up to 360 points for each temperature series.
        // Scramble both series to exercise the public unsorted-input contract.
        let points: [TemperatureDataPoint] = (0..<720).map { index in
            let scrambled = (index * 37) % 720
            return TemperatureDataPoint(
                timestamp: start.addingTimeInterval(Double(scrambled / 2) * 10),
                sensorId: scrambled.isMultiple(of: 2) ? "maximum" : "composite",
                temperature: Double(40 + scrambled % 50)
            )
        }
        let requests: [Date?] = (0..<128).map { index in
            index.isMultiple(of: 15) ? nil : start.addingTimeInterval(Double((index * 31) % 400) * 10 + 5)
        }
        for requested in requests {
            let expected = HistoryChartInspectionReference.nearest(to: requested, in: points)
            let actual = HistoryChartInspection.nearest(to: requested, in: points)
            XCTAssertEqual(actual?.timestamp, expected?.timestamp)
            XCTAssertEqual(actual?.readings.map(\.sensorId), expected?.readings.map(\.sensorId))
            XCTAssertEqual(actual?.readings.map(\.temperature), expected?.readings.map(\.temperature))
        }
        var referenceIndex = 0
        record(name: "history_inspection_multi_pass_reference", iterations: 4_000) {
            let requested = requests[referenceIndex % requests.count]
            referenceIndex += 1
            return HistoryChartInspectionReference.nearest(to: requested, in: points)?
                .readings.reduce(0) { $0 + $1.temperature } ?? 0
        }
        var optimizedIndex = 0
        record(name: "history_inspection_two_pass", iterations: 4_000) {
            let requested = requests[optimizedIndex % requests.count]
            optimizedIndex += 1
            return HistoryChartInspection.nearest(to: requested, in: points)?
                .readings.reduce(0) { $0 + $1.temperature } ?? 0
        }

        let timestamps = points.map(\.timestamp)
        let expectedDomain = HistoryChartInspectionReference.timeDomain(timestamps: timestamps, fallback: start)
        XCTAssertEqual(HistoryChartInspection.timeDomain(timestamps: timestamps, fallback: start), expectedDomain)
        record(name: "history_domain_multi_pass_reference", iterations: 4_000) {
            let domain = HistoryChartInspectionReference.timeDomain(timestamps: timestamps, fallback: start)
            return domain.upperBound.timeIntervalSince(domain.lowerBound)
        }
        record(name: "history_domain_single_pass", iterations: 4_000) {
            let domain = HistoryChartInspection.timeDomain(timestamps: timestamps, fallback: start)
            return domain.upperBound.timeIntervalSince(domain.lowerBound)
        }
    }

    func testHistoricalContextReleaseBenchmark() throws {
        try requireBenchmarks()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let count = HistoricalThermalContextBuffer.maximumSampleCount
        let records: [PersistentThermalRecord] = (0..<count).map { index in
            let offset = Double(index - count + 1) * 10
            let temperature = 5 + Double((index * 37) % 11_000) / 100
            return PersistentThermalRecord(
                timestamp: now.addingTimeInterval(offset), composite: temperature,
                maximum: temperature, categoryTemperatures: [:], averageActualRPM: nil,
                averageTargetRPM: nil, fanModes: []
            )
        }
        var buffer = HistoricalThermalContextBuffer()
        buffer.merge(records: records, now: now)
        let sortedTemperatures = records.dropLast().map(\.maximum).sorted()
        let expectedIndex = Int(ceil(Double(sortedTemperatures.count) * 0.95)) - 1
        let context = buffer.context(now: now)
        XCTAssertEqual(context.percentile95, sortedTemperatures[expectedIndex])
        XCTAssertEqual(context.observedDuration, Double(count - 1) * 10)
        XCTAssertEqual(context.sampleCount, count)
        record(name: "historical_context_100k_exact_weighted_percentile", iterations: 5) {
            let result = buffer.context(now: now)
            return result.percentile95 + result.peakTemperature + result.observedDuration
        }
    }

    /// Same inference math with the network guard plus three public layer guards.
    private func repeatedValidationPrediction(network: ThermalNeuralNetwork, features: [Double]) -> Double {
        guard features.count == 10, features.allSatisfy(\.isFinite), network.isHealthy else { return 55 }
        let h1 = network.layer1.forwardActivated(inputs: features)
        let h2 = network.layer2.forwardActivated(inputs: h1)
        let output = network.layer3.forwardActivated(inputs: h2, applyActivation: false)
        guard let raw = output.first, raw.isFinite else { return 55 }
        return min(max(raw * 100, 30), 115)
    }

    private struct ForecastSnapshot {
        let temp30s: Double?
        let temp60s: Double?
        let secondsToWarning: Double?
        let secondsToThrottle: Double?
        let slopePerMinute: Double
        let r2: Double
        let trend: LinearRegressionForecaster.TrendStatus

        var checksum: Double {
            let trendCode: Double
            switch trend {
            case .stable: trendCode = 1
            case .rising: trendCode = 2
            case .rapidRising: trendCode = 3
            case .cooling: trendCode = 4
            }
            return (temp30s ?? -1) + 2 * (temp60s ?? -1) +
                3 * (secondsToWarning ?? -1) + 4 * (secondsToThrottle ?? -1) +
                5 * slopePerMinute + 6 * r2 + 7 * trendCode
        }
    }

    /// Five wrappers each prepare their own fit using the current forecast rules.
    private func repeatedFitForecast(
        history: [(date: Date, temperature: Double)], now: Date
    ) -> ForecastSnapshot {
        let trend = LinearRegressionForecaster.trend(history: history, now: now)
        let next30 = LinearRegressionForecaster.predict(history: history, secondsAhead: 30, now: now)
        let next60 = LinearRegressionForecaster.predict(history: history, secondsAhead: 60, now: now)
        let warning = LinearRegressionForecaster.secondsToThreshold(history: history, threshold: 75, now: now)
        let throttle = LinearRegressionForecaster.secondsToThreshold(history: history, threshold: 92, now: now)
        return ForecastSnapshot(
            temp30s: next30?.predictedTemp, temp60s: next60?.predictedTemp,
            secondsToWarning: warning, secondsToThrottle: throttle,
            slopePerMinute: (next30?.slopePerSecond ?? 0) * 60,
            r2: next30?.r2 ?? 0, trend: trend
        )
    }

    @MainActor
    private func snapshot(_ forecast: ThermalForecastService) -> ForecastSnapshot {
        ForecastSnapshot(
            temp30s: forecast.temp30s, temp60s: forecast.temp60s,
            secondsToWarning: forecast.secondsToWarning,
            secondsToThrottle: forecast.secondsToThrottle,
            slopePerMinute: forecast.slopePerMinute, r2: forecast.r2, trend: forecast.trend
        )
    }

    private func assertForecastsEqual(_ actual: ForecastSnapshot, _ expected: ForecastSnapshot) {
        for (actualValue, expectedValue) in [
            (actual.temp30s, expected.temp30s), (actual.temp60s, expected.temp60s),
            (actual.secondsToWarning, expected.secondsToWarning),
            (actual.secondsToThrottle, expected.secondsToThrottle)
        ] {
            switch (actualValue, expectedValue) {
            case let (actual?, expected?): XCTAssertEqual(actual, expected, accuracy: 1e-9)
            case (nil, nil): break
            default: XCTFail("Forecast availability differs from repeated-fit reference")
            }
        }
        XCTAssertEqual(actual.slopePerMinute, expected.slopePerMinute, accuracy: 1e-9)
        XCTAssertEqual(actual.r2, expected.r2, accuracy: 1e-9)
        XCTAssertEqual(actual.trend, expected.trend)
    }

    private func deterministicLayer(inputs: Int, outputs: Int) -> NeuralDenseLayer {
        var layer = NeuralDenseLayer(numInputs: inputs, numOutputs: outputs)
        layer.weights = (0..<outputs).map { output in
            (0..<inputs).map { input in
                Double((output * 7 + input * 3) % 17 - 8) / 40
            }
        }
        layer.biases = (0..<outputs).map { Double($0 % 5 - 2) / 100 }
        return layer
    }
}
