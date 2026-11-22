import Foundation
import XCTest
@testable import VentiladorMacOS

final class BatteryAndHardwareTests: XCTestCase {
    // Regression from the host: macOS reports 82%, while raw/design is 77.73%
    // and even nominal/design is only 80.20%. These are different quantities.
    private let managedBattery: [String: Any] = [
        "CycleCount": 654,
        "DesignCycleCount9C": 1000,
        "MaxCapacity": 100,
        "BatteryData": [
            "AppleRawMaxCapacity": 4722,
            "DesignCapacity": 6075,
            "NominalChargeCapacity": 4872,
            "MaxCapacity": 100
        ]
    ]

    func testCalibratedMacOSCapacityTakesPrecedenceOverManagedCharge() throws {
        let data = Data(#"{"SPPowerDataType":[{"sppower_battery_health_info":{"sppower_battery_health_maximum_capacity":"82%"}}]}"#.utf8)
        let percentage = try XCTUnwrap(BatteryHealthPolicy.reportedMaximumCapacity(from: data))
        let battery = BatteryHealthPolicy.telemetry(properties: managedBattery, reportedMaximumCapacity: percentage)
        XCTAssertEqual(battery.healthPercentage, 82)
        XCTAssertEqual(battery.healthSource, .macOS)
        XCTAssertEqual(battery.rawMaxCapacity, 4722)
        XCTAssertEqual(battery.nominalCapacity, 4872)
        XCTAssertEqual(battery.cycleCount, 654)
        XCTAssertNil(battery.aiEstimatedRemainingMonths)
        XCTAssertNil(battery.aiThermalStressRating)
    }

    func testMissingSystemCapacityRemainsAnExplicitRawEstimate() throws {
        let battery = BatteryHealthPolicy.telemetry(properties: managedBattery)
        XCTAssertEqual(try XCTUnwrap(battery.healthPercentage), 77.728395, accuracy: 0.00001)
        XCTAssertEqual(battery.healthSource, .rawEstimate)
        XCTAssertTrue(battery.isAvailable)
    }

    func testNormalizedChargeCapacityIsNeverInterpretedAsMilliampHours() {
        let battery = BatteryHealthPolicy.telemetry(properties: ["MaxCapacity": 100, "DesignCapacity": 6075])
        XCTAssertNil(battery.rawMaxCapacity)
        XCTAssertNil(battery.healthPercentage)
        XCTAssertEqual(battery.healthSource, .unavailable)
        XCTAssertNil(battery.designCycleCount)
    }

    func testMalformedBatteryDataDoesNotInventCyclesCapacityOrTemperature() {
        let battery = BatteryHealthPolicy.telemetry(properties: [
            "CycleCount": -1, "DesignCycleCount": true,
            "AppleRawMaxCapacity": -10, "DesignCapacity": 0,
            "NominalChargeCapacity": Double.infinity
        ], reportedMaximumCapacity: .nan, batteryTemperature: .infinity)
        XCTAssertFalse(battery.isAvailable)
        XCTAssertNil(battery.cycleCount)
        XCTAssertNil(battery.designCycleCount)
        XCTAssertNil(battery.temperature)
        XCTAssertNil(battery.healthPercentage)
    }

    func testReportParserRejectsInvalidValuesAndUnrelatedChargePercentages() {
        for value in ["\"101%\"", "\"-1%\"", "\"NaN%\"", "true", "\"82\"", "null"] {
            let data = Data("{\"SPPowerDataType\":[{\"sppower_battery_health_info\":{\"sppower_battery_health_maximum_capacity\":\(value)}}]}".utf8)
            XCTAssertNil(BatteryHealthPolicy.reportedMaximumCapacity(from: data), value)
        }
        XCTAssertNil(BatteryHealthPolicy.reportedMaximumCapacity(from: Data(#"{"SPPowerDataType":[{"sppower_battery_state_of_charge":82}]}"#.utf8)))
        XCTAssertNil(BatteryHealthPolicy.reportedMaximumCapacity(from: Data(repeating: 32, count: BatteryHealthPolicy.maximumReportBytes + 1)))
    }

    func testCPUDetectionUsesFullTokensForFutureChipsAndA18Pro() {
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple M1 Pro"), .m1)
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple M10 Max"), .mSeries)
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple M11"), .mSeries)
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple M20"), .mSeries)
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple A18 Pro"), .a18Pro)
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple A18"), .unknown)
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Apple A180 Pro"), .unknown)
        XCTAssertEqual(AppleSiliconGeneration.detect(from: "Intel Core m1"), .unknown)
    }

    func testRosettaHardwareDetectionDoesNotDependOnExecutableArchitecture() {
        XCTAssertTrue(SystemHardware.isAppleSiliconHardware(processIsARM: false, supportsARM64: 1, isTranslated: 1))
        XCTAssertTrue(SystemHardware.isAppleSiliconHardware(processIsARM: false, supportsARM64: nil, isTranslated: 1))
        XCTAssertTrue(SystemHardware.isAppleSiliconHardware(processIsARM: true, supportsARM64: nil, isTranslated: nil))
        XCTAssertFalse(SystemHardware.isAppleSiliconHardware(processIsARM: false, supportsARM64: 0, isTranslated: nil))
    }

    func testUnknownAppleSiliconAndNeoAreRecognizedWithoutClaimingFanCapabilities() {
        for brand in ["Apple A18 Pro", "Apple M10 Max", "Apple Silicon"] {
            let report = SystemCompatibilityReport.make(modelIdentifier: "MacFuture,1", cpuBrand: brand,
                osVersion: "test", osMajorVersion: 27, isAppleSilicon: true)
            XCTAssertTrue(report.isSupportedArchitecture)
            XCTAssertTrue(report.isSupportedOS)
            XCTAssertTrue(report.status.contains("capacidades verificadas por equipo"))
        }
        let intel = SystemCompatibilityReport.make(modelIdentifier: "MacBookPro16,1", cpuBrand: "Intel Core i9",
            osVersion: "test", osMajorVersion: 27, isAppleSilicon: false)
        XCTAssertFalse(intel.isSupportedArchitecture)
        XCTAssertEqual(intel.chipDisplayName, "Intel Core i9")
    }

    @MainActor
    func testReadOnlyHostBatteryCapacityWhenExplicitlyRequested() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VENTILADOR_VERIFY_HOST_BATTERY"] == "1")
        await BatteryHealthReader.refreshReportedMaximumCapacity()
        let battery = BatteryHealthReader.query()
        guard battery.isAvailable else { throw XCTSkip("The host has no readable internal battery") }
        XCTAssertEqual(battery.healthSource, .macOS)
        XCTAssertNotNil(battery.healthPercentage)
        print("Read-only host battery capacity reported by macOS: \(battery.healthPercentage ?? -1)%")
    }
}
