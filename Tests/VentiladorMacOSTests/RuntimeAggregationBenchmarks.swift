import Foundation
import XCTest
@testable import VentiladorMacOS

/// Opt-in microbenchmark: calculation only, with synthetic readings. It does
/// not measure whole-app CPU usage, fan performance, or physical hardware.
final class RuntimeAggregationBenchmarks: XCTestCase {
    func testSinglePassSensorAggregationReleaseBenchmark() throws {
        #if DEBUG
            throw XCTSkip("Benchmarks require Release")
        #else
            guard ProcessInfo.processInfo.environment["VENTILADOR_BENCHMARKS"] == "1" else {
                throw XCTSkip("Run explicitly with VENTILADOR_BENCHMARKS=1")
            }
            for count in [100, 400] {
                let sensors = DerivedThermalMetricsTests.fixture(count: count)
                let staleSets: [Set<String>] = (0..<4).map { offset in
                    Set(sensors.enumerated().filter { ($0.offset + offset).isMultiple(of: 7) }.map { $0.element.id })
                }
                for stale in staleSets {
                    XCTAssertEqual(
                        DerivedThermalMetrics.calculate(sensors: sensors, staleSensorIDs: stale),
                        DerivedThermalMetricsTests.reference(sensors: sensors, stale: stale))
                }
                let baseline = record(name: "sensor_aggregation_multi_pass_\(count)") { index in
                    DerivedThermalMetricsTests.reference(sensors: sensors, stale: staleSets[index % staleSets.count])
                }
                let optimized = record(name: "sensor_aggregation_single_pass_\(count)") { index in
                    DerivedThermalMetrics.calculate(
                        sensors: sensors, staleSensorIDs: staleSets[index % staleSets.count])
                }
                XCTAssertEqual(baseline.checksum, optimized.checksum)
                print(
                    "PERF_COMPARISON sensors=\(count) speedup=\(baseline.medianMilliseconds / optimized.medianMilliseconds)"
                )
            }
        #endif
    }

    #if !DEBUG
        private func record(name: String, operation: (Int) -> DerivedThermalMetrics)
            -> (medianMilliseconds: Double, checksum: Double)
        {
            let iterations = 2000
            var elapsed: [Double] = []
            var checksum = 0.0
            for trial in 0..<6 {
                let start = DispatchTime.now().uptimeNanoseconds
                for index in 0..<iterations {
                    let metrics = operation(index)
                    checksum += metrics.cpuTemperature + metrics.maximumTemperature + metrics.compositeTemperature
                }
                let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                if trial > 0 { elapsed.append(milliseconds) }
            }
            let median = elapsed.sorted()[elapsed.count / 2]
            XCTAssertTrue(checksum.isFinite)
            XCTAssertGreaterThan(checksum, 0)
            print("PERF_METRIC name=\(name) iterations=\(iterations) median_ms=\(median) checksum=\(checksum)")
            return (median, checksum)
        }
    #endif
}
