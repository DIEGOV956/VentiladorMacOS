import XCTest
@testable import VentiladorMacOS

final class CompositeFreshnessTests: XCTestCase {
    func testVirtualPeakFromOtherComponentsCannotHideLostCPUReading() {
        let now = Date()
        let sensors = [
            sensor("HID_cpu", category: .cpu), sensor("HID_gpu", category: .gpu),
            sensor("COMPOSITE_PEAK", category: .cpu), sensor("COMPOSITE_CPU_AVG", category: .cpu)
        ]
        let assessment = CriticalSensorFreshnessPolicy.assess(sensors: sensors,
            lastSuccessfulReadByID: ["HID_cpu": now.addingTimeInterval(-60), "HID_gpu": now,
                                    "COMPOSITE_PEAK": now, "COMPOSITE_CPU_AVG": now],
            consecutiveFailuresByID: ["HID_cpu": 3], now: now, hasControlledFans: true)
        XCTAssertFalse(assessment.hasFreshControlSignal)
        XCTAssertEqual(assessment.staleRequiredCategories, [.cpu])
        XCTAssertTrue(assessment.freshSensorIDs.contains("COMPOSITE_PEAK"), "Virtual series may still be displayed")
    }

    func testBatteryAndVirtualCPUDoNotBecomePhysicalControlTelemetry() {
        let now = Date()
        let sensors = [sensor("TB0T", category: .battery), sensor("COMPOSITE_PEAK", category: .cpu)]
        let assessment = CriticalSensorFreshnessPolicy.assess(sensors: sensors,
            lastSuccessfulReadByID: ["TB0T": now, "COMPOSITE_PEAK": now],
            consecutiveFailuresByID: [:], now: now, hasControlledFans: true)
        XCTAssertTrue(assessment.requiredCategories.isEmpty)
        XCTAssertFalse(assessment.hasFreshControlSignal)
    }

    func testPhysicalFallbackDoesNotRequireArtificialCPUCategory() {
        let now = Date()
        let sensors = [sensor("TM0P", category: .memory), sensor("COMPOSITE_PEAK", category: .cpu)]
        let assessment = CriticalSensorFreshnessPolicy.assess(sensors: sensors,
            lastSuccessfulReadByID: ["TM0P": now, "COMPOSITE_PEAK": now],
            consecutiveFailuresByID: [:], now: now, hasControlledFans: true)
        XCTAssertEqual(assessment.requiredCategories, [.memory])
        XCTAssertTrue(assessment.hasFreshControlSignal)
    }

    private func sensor(_ id: String, category: SensorCategory) -> TemperatureSensor {
        TemperatureSensor(id: id, name: id, category: category, temperature: 55, icon: "thermometer")
    }
}
