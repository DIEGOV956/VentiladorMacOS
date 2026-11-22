import Foundation
import XCTest
@testable import VentiladorMacOS

final class DerivedThermalMetricsTests: XCTestCase {
    func testSinglePassMatchesPreviousComputationAcrossCategoriesAndSensorProvenance() {
        let cases: [[TemperatureSensor]] = [
            [],
            [.sample("Tp00", .cpu, 60)],
            [.sample("Tp00", .cpu, 60), .sample("Tp01", .cpu, 80), .sample("Tg00", .gpu, 70)],
            [.sample("TB00", .battery, 30), .sample("TB01", .battery, 40), .sample("TA00", .ambient, 20)],
            [.sample("COMPOSITE_PEAK", .cpu, 110), .sample("unknown", .gpu, 114)],
            [.sample("HID_CPU", .cpu, 70), .sample("HID_GPU", .gpu, 90)],
        ]
        for sensors in cases {
            assertEquivalent(sensors: sensors, stale: [])
            assertEquivalent(sensors: sensors, stale: Set(sensors.map(\.id)))
        }
        let sensors = Self.fixture(count: 400)
        let stale = Set(sensors.enumerated().filter { $0.offset.isMultiple(of: 5) }.map { $0.element.id })
        assertEquivalent(sensors: sensors, stale: stale)
        assertEquivalent(sensors: sensors.reversed(), stale: stale)
    }

    func testInvalidAndBoundaryValuesPreserveDifferentDisplayAndControlRules() {
        let values: [Double] = [.nan, -.infinity, .infinity, -1, 0, 0.1, 4.99, 5, 114.999, 115, 130]
        for category in SensorCategory.allCases {
            for (index, value) in values.enumerated() {
                let sensors = [TemperatureSensor.sample("T000", category, value), .sample("T001", category, 50)]
                assertEquivalent(sensors: sensors, stale: [])
                assertEquivalent(sensors: sensors, stale: index.isMultiple(of: 2) ? ["T000"] : ["T001"])
            }
        }
    }

    func testUnrelatedAndStaleChannelsCannotChangeControlPeakOrComposite() {
        let base = [TemperatureSensor.sample("Tp00", .cpu, 55), .sample("Tg00", .gpu, 70)]
        let expected = DerivedThermalMetrics.calculate(sensors: base, staleSensorIDs: [])
        let mixed =
            base + [
                .sample("COMPOSITE_PEAK", .cpu, 114), .sample("unknown", .cpu, 113),
                .sample("HID_STALE", .cpu, 112),
            ]
        XCTAssertEqual(DerivedThermalMetrics.calculate(sensors: mixed, staleSensorIDs: ["HID_STALE"]), expected)
        XCTAssertEqual(expected.cpuTemperature, 55)
        XCTAssertEqual(expected.maximumTemperature, 70)
    }

    func testAllEqualComponentsStillTriggerTheExistingBatteryRefreshPath() {
        let metrics = DerivedThermalMetrics.calculate(sensors: [.sample("Tp00", .cpu, 55)], staleSensorIDs: [])
        XCTAssertTrue(metrics.hasCompositeComponents)
        XCTAssertEqual(metrics.maximumTemperature, metrics.compositeTemperature)
        let ambientOnly = DerivedThermalMetrics.calculate(sensors: [.sample("TA00", .ambient, 25)], staleSensorIDs: [])
        XCTAssertFalse(ambientOnly.hasCompositeComponents)
        XCTAssertEqual(ambientOnly.compositeTemperature, 25)
    }

    @MainActor
    func testMonitorPublishesTheSameRepresentativesAndDefaultsForMenuBarSelection() {
        let defaults = UserDefaults.standard
        let previousSelection = defaults.object(forKey: "selectedMenuBarSensorId")
        defer {
            if let previousSelection {
                defaults.set(previousSelection, forKey: "selectedMenuBarSensorId")
            } else {
                defaults.removeObject(forKey: "selectedMenuBarSensorId")
            }
        }
        let monitor = FanMonitorService(previewMode: true)
        monitor.sensors = [.sample("Tp00", .cpu, 55), .sample("Tp01", .cpu, 75), .sample("Tg00", .gpu, 80)]
        monitor.recalculateDerivedThermalMetrics()
        XCTAssertEqual(monitor.cpuTemperature, 75)
        XCTAssertEqual(monitor.maxTemperature, 80)
        XCTAssertEqual(monitor.categoryTemperatureAverages[.cpu], 65)
        monitor.selectedMenuBarSensorId = "Tg00"
        XCTAssertEqual(monitor.menuBarTemperature, 80)
        monitor.selectedMenuBarSensorId = "missing"
        XCTAssertEqual(monitor.menuBarTemperature, 75)
    }

    private func assertEquivalent(
        sensors: [TemperatureSensor], stale: Set<String>, file: StaticString = #filePath, line: UInt = #line
    ) {
        let expected = Self.reference(sensors: sensors, stale: stale)
        let actual = DerivedThermalMetrics.calculate(sensors: sensors, staleSensorIDs: stale)
        assertEqual(actual.cpuTemperature, expected.cpuTemperature, file: file, line: line)
        assertEqual(actual.maximumTemperature, expected.maximumTemperature, file: file, line: line)
        assertEqual(actual.compositeTemperature, expected.compositeTemperature, file: file, line: line)
        XCTAssertEqual(actual.hasCompositeComponents, expected.hasCompositeComponents, file: file, line: line)
        XCTAssertEqual(actual.categoryAverages, expected.categoryAverages, file: file, line: line)
        XCTAssertEqual(actual.categoryRepresentatives, expected.categoryRepresentatives, file: file, line: line)
    }

    private func assertEqual(_ actual: Double, _ expected: Double, file: StaticString, line: UInt) {
        if expected.isNaN {
            XCTAssertTrue(actual.isNaN, file: file, line: line)
        } else {
            XCTAssertEqual(actual, expected, file: file, line: line)
        }
    }

    static func fixture(count: Int) -> [TemperatureSensor] {
        let categories = SensorCategory.allCases
        return (0..<count).map { index in
            let id = index.isMultiple(of: 23) ? "COMPOSITE_\(index)" : String(format: "T%03X", index)
            return .sample(id, categories[index % categories.count], 10 + Double((index * 37) % 10_000) / 100)
        }
    }

    /// The previous production implementation, retained only as a benchmark
    /// and equivalence reference. It deliberately performs the old array passes.
    static func reference(sensors: [TemperatureSensor], stale: Set<String>) -> DerivedThermalMetrics {
        let valid = sensors.filter { !stale.contains($0.id) }.filter(\.isHardwareChannel)
        func positiveAverage(_ category: SensorCategory) -> Double {
            let values = valid.filter { $0.category == category }.map(\.temperature).filter { $0 > 0 }
            return values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
        }
        let cpu =
            ThermalSignalPolicy.representativeTemperature(
                category: .cpu,
                values: valid.filter { $0.category == .cpu }.map(\.temperature)) ?? 0
        let maximum =
            valid.map(\.temperature).filter { ThermalSignalPolicy.validTemperatureRange.contains($0) }.max() ?? 0
        let averages = Dictionary(
            uniqueKeysWithValues: SensorCategory.allCases.compactMap { category -> (SensorCategory, Double)? in
                let values = valid.filter { $0.category == category && $0.temperature.isFinite && $0.temperature >= 5 }
                    .map(\.temperature)
                return values.isEmpty ? nil : (category, values.reduce(0, +) / Double(values.count))
            })
        let representatives = Dictionary(
            uniqueKeysWithValues: SensorCategory.allCases.compactMap { category -> (SensorCategory, Double)? in
                let values = valid.filter { $0.category == category }.map(\.temperature)
                return ThermalSignalPolicy.representativeTemperature(category: category, values: values).map {
                    (category, $0)
                }
            })
        var components: [(average: Double, weight: Double)] = []
        for (category, weight) in [(SensorCategory.cpu, 0.40), (.gpu, 0.35), (.ssd, 0.15), (.battery, 0.10)] {
            let average = positiveAverage(category)
            if average > 0 { components.append((average, weight)) }
        }
        var composite = maximum
        if !components.isEmpty {
            let hottest = components.map(\.average).max() ?? 0
            var totalWeight = 0.0
            var sum = 0.0
            for component in components {
                let weight = component.weight + (component.average == hottest ? 0.15 : 0)
                sum += component.average * weight
                totalWeight += weight
            }
            composite = totalWeight > 0 ? sum / totalWeight : maximum
        }
        return DerivedThermalMetrics(
            cpuTemperature: cpu, maximumTemperature: maximum, compositeTemperature: composite,
            hasCompositeComponents: !components.isEmpty, categoryAverages: averages,
            categoryRepresentatives: representatives)
    }
}

private extension TemperatureSensor {
    static func sample(_ id: String, _ category: SensorCategory, _ temperature: Double) -> Self {
        Self(id: id, name: id, category: category, temperature: temperature, icon: "thermometer")
    }
}
