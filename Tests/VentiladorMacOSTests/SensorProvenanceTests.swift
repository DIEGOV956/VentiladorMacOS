import XCTest
import CSMCBridge
@testable import VentiladorSMCCore
@testable import VentiladorMacOS

final class SensorProvenanceTests: XCTestCase {
    func testOriginsDistinguishTransportChannelsCalculatedSeriesAndUnknownIDs() {
        XCTAssertEqual(sensor("Tp0T", .cpu, 50).origin, .smc)
        XCTAssertEqual(sensor("HID_TP0s_0", .other, 35).origin, .iohid)
        XCTAssertEqual(sensor("COMPOSITE_CPU_AVG", .cpu, 50).origin, .calculated)
        XCTAssertEqual(sensor("cpu", .cpu, 50).origin, .unknown)
        XCTAssertFalse(sensor("COMPOSITE_PEAK", .cpu, 80).isHardwareChannel)
        XCTAssertFalse(sensor("cpu", .cpu, 50).isHardwareChannel)
        XCTAssertTrue(sensor("HID_TP0s_0", .other, 35).isHardwareChannel)
    }

    func testActualPMUProductNamesAndSuffixesNeverInventCPUOrGPUChannels() {
        for (product, key) in [
            ("PMU TP0s", "TP0s"), ("PMU TP1g", "TP1g"), ("PMU tdie8", "TP8b"),
            ("PMU tdie1", "TP1l"), ("PMU tdie1", "TP1b"), ("PMU tdev1", "TP1d")
        ] {
            XCTAssertEqual(category(product: product, key: key), "other")
        }
        for key in ["XX0g", "XX0l", "XX0b", "XX0p", "XX0s", "XX0d"] {
            XCTAssertEqual(category(product: "Unidentified provider", key: key), "other")
        }
    }

    func testProviderProductEvidencePrecedesMisleadingLocationPrefixes() {
        XCTAssertEqual(category(product: "gas gauge battery", key: "TG0B"), "battery")
        XCTAssertEqual(category(product: "NAND CH0 temp", key: "TN0n"), "ssd")
        XCTAssertEqual(category(product: "GPU temperature", key: "XX00"), "gpu")
        XCTAssertEqual(category(product: "pACC temperature", key: "XX00"), "cpu")
        XCTAssertEqual(category(product: "PMU temperature", key: "Tp00"), "other")
    }

    func testSMCNamesRetainObservableKeysWithoutClaimingCoreOrBoardLocation() {
        for key in ["Tp09", "TC0P", "Tn0T", "TI0P", "TT0P", "Ts0S", "XXXX"] {
            XCTAssertEqual(SMCKey.getSensorInfo(key: key).name, "Canal SMC \(key)")
        }
    }

    @MainActor
    func testVirtualAndUnknownReadingsDoNotContaminatePhysicalRepresentativesOrWeightedComposite() {
        let monitor = FanMonitorService(previewMode: true)
        monitor.sensors = [sensor("Tp0T", .cpu, 50), sensor("Tg0f", .gpu, 80), sensor("TB0T", .battery, 30),
                           sensor("COMPOSITE_PEAK", .cpu, 110), sensor("COMPOSITE_CPU_AVG", .cpu, 90),
                           sensor("unknown-channel", .cpu, 114)]
        monitor.recalculateDerivedThermalMetrics()
        XCTAssertEqual(monitor.cpuTemperature, 50)
        XCTAssertEqual(monitor.representativeTemperature(for: .cpu), 50)
        XCTAssertEqual(monitor.representativeTemperature(for: .gpu), 80)
        XCTAssertEqual(monitor.categoryTemperatureAverages[.cpu], 50)
        XCTAssertEqual(monitor.maxTemperature, 80)
        XCTAssertEqual(monitor.compositeTemperature, 63, accuracy: 0.001)
        XCTAssertTrue(monitor.isUsingSimulatedTelemetry)
    }

    @MainActor
    func testCalculatedSeriesAloneDoNotCreateFallbackHardwareTemperatures() {
        let monitor = FanMonitorService(previewMode: true)
        monitor.sensors = [sensor("COMPOSITE_PEAK", .cpu, 90), sensor("COMPOSITE_CPU_AVG", .cpu, 70)]
        monitor.recalculateDerivedThermalMetrics()
        XCTAssertNil(monitor.representativeTemperature(for: .cpu))
        XCTAssertEqual(monitor.cpuTemperature, 0)
        XCTAssertEqual(monitor.maxTemperature, 0)
        XCTAssertEqual(monitor.compositeTemperature, 0)
        XCTAssertTrue(monitor.categoryTemperatureAverages.isEmpty)
    }

    func testUnknownOriginCannotAuthorizePhysicalControlFreshness() {
        let now = Date()
        let assessment = CriticalSensorFreshnessPolicy.assess(sensors: [sensor("unknown", .cpu, 70)],
            lastSuccessfulReadByID: ["unknown": now], consecutiveFailuresByID: [:], now: now, hasControlledFans: true)
        XCTAssertFalse(assessment.hasFreshControlSignal)
        XCTAssertTrue(assessment.requiredCategories.isEmpty)
    }

    func testCategoryAndHottestRulesExcludeDerivedSeriesButExplicitCalculatedRuleRemainsAvailable() {
        let readings = [sensor("Tp0T", .cpu, 50), sensor("COMPOSITE_PEAK", .cpu, 110),
                        sensor("unknown-channel", .cpu, 114)]
        let category = SensorFanRule(name: "CPU", source: .category, sourceID: "cpu", curve: [])
        let hottest = SensorFanRule(name: "Peak", source: .hottest, curve: [])
        let explicit = SensorFanRule(name: "Calculated", source: .sensor, sourceID: "COMPOSITE_PEAK", curve: [])
        XCTAssertEqual(category.observedTemperature(sensors: readings, compositeTemperature: 50), 50)
        XCTAssertEqual(hottest.observedTemperature(sensors: readings, compositeTemperature: 50), 50)
        XCTAssertEqual(explicit.observedTemperature(sensors: readings, compositeTemperature: 50), 110)
    }

    private func sensor(_ id: String, _ category: SensorCategory, _ value: Double) -> TemperatureSensor {
        TemperatureSensor(id: id, name: id, category: category, temperature: value, icon: "sensor")
    }

    private func category(product: String, key: String) -> String {
        product.withCString { name in key.withCString { location in
            String(cString: iohid_thermal_category(name, location))
        } }
    }
}
