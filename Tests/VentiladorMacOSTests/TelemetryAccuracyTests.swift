import XCTest
@testable import VentiladorMacOS
import VentiladorXPCProtocol

final class TelemetryAccuracyTests: XCTestCase {
    func testFanTelemetryRejectsImplausibleRPMWithoutHidingStoppedFans() {
        XCTAssertFalse(TelemetryPublicationPolicy.shouldPublishFanRPM(
            previous: 2_000, next: 12_000, maximumRPM: 6_000))
        XCTAssertTrue(TelemetryPublicationPolicy.shouldPublishFanRPM(
            previous: 6_000, next: 6_500, maximumRPM: 6_000))
        XCTAssertTrue(TelemetryPublicationPolicy.shouldPublishFanRPM(
            previous: 2_000, next: 0, maximumRPM: 6_000))
        // Read-only hardware can expose tachometer values without fan limits.
        XCTAssertTrue(TelemetryPublicationPolicy.shouldPublishFanRPM(
            previous: 2_000, next: 3_000, maximumRPM: 0))
    }

    private func sample(ticks: UInt64, time: UInt64, birth: UInt64 = 123) -> ProcessCPUCounterSample {
        ProcessCPUCounterSample(totalTicks: ticks, sampledAtNanoseconds: time,
            startSeconds: birth, startMicroseconds: 456)
    }

    func testCPUClockConversionForAppleSiliconAndMulticoreWork() {
        XCTAssertEqual(ProcessCPUUsagePolicy.fraction(
            previous: sample(ticks: 0, time: 1_000_000_000),
            current: sample(ticks: 24_000_000, time: 2_000_000_000),
            nanosecondsPerTick: 125.0 / 3.0), 1, accuracy: 0.000001)
        XCTAssertEqual(ProcessCPUUsagePolicy.fraction(
            previous: sample(ticks: 0, time: 1_000_000_000),
            current: sample(ticks: 96_000_000, time: 2_000_000_000),
            nanosecondsPerTick: 125.0 / 3.0), 4, accuracy: 0.000001)
    }

    func testReusedPIDCannotInheritCPUTimeOrSmoothingIdentity() {
        let old = sample(ticks: 10, time: 1_000_000_000, birth: 123)
        let reused = sample(ticks: 100_000_000, time: 2_000_000_000, birth: 999)
        XCTAssertEqual(ProcessCPUUsagePolicy.fraction(previous: old, current: reused), 0)
        XCTAssertNotEqual(old.lifetimeKey, reused.lifetimeKey)
    }

    func testCPURejectsReversedOrMissingSamplingIntervals() {
        let old = sample(ticks: 10, time: 1_000_000_000)
        XCTAssertEqual(ProcessCPUUsagePolicy.fraction(previous: nil, current: old), 0)
        XCTAssertEqual(ProcessCPUUsagePolicy.fraction(previous: old,
            current: sample(ticks: 100_000, time: old.sampledAtNanoseconds)), 0)
        XCTAssertEqual(ProcessCPUUsagePolicy.fraction(previous: old,
            current: sample(ticks: 100_000, time: 999_999_999)), 0)
        XCTAssertEqual(ProcessCPUUsagePolicy.fraction(previous: old,
            current: sample(ticks: 9, time: 2_000_000_000)), 0)
    }

    func testCPUArithmeticCannotPublishInfinity() {
        XCTAssertEqual(ProcessCPUUsagePolicy.fraction(previousTicks: 0,
            currentTicks: UInt64.max, elapsed: .leastNonzeroMagnitude,
            nanosecondsPerTick: .greatestFiniteMagnitude), 0)
    }

    func testBatteryPercentageRejectsInvalidCapacityInsteadOfInventingCharge() {
        XCTAssertNil(BatteryTelemetryPolicy.percentage(current: nil, maximum: 100))
        XCTAssertNil(BatteryTelemetryPolicy.percentage(current: 10, maximum: 0))
        XCTAssertNil(BatteryTelemetryPolicy.percentage(current: -1, maximum: 100))
        XCTAssertNil(BatteryTelemetryPolicy.percentage(current: 101, maximum: 100))
        XCTAssertEqual(BatteryTelemetryPolicy.percentage(current: 2450, maximum: 5000), 49)
    }

    func testExternalPowerDoesNotImplyBatteryCharging() {
        XCTAssertEqual(BatteryTelemetryPolicy.charging(isOnBattery: false, reportedCharging: false), false)
        XCTAssertEqual(BatteryTelemetryPolicy.charging(isOnBattery: false, reportedCharging: true), true)
        XCTAssertNil(BatteryTelemetryPolicy.charging(isOnBattery: false, reportedCharging: nil))
        XCTAssertEqual(BatteryTelemetryPolicy.charging(isOnBattery: true, reportedCharging: true), false)
    }

    func testSystemCriticalStateRequiresNativeControlIndependentlyOfTemperature() {
        XCTAssertFalse(FanSystemSafetyPolicy.requiresAutomaticControl(thermalState: .nominal))
        XCTAssertFalse(FanSystemSafetyPolicy.requiresAutomaticControl(thermalState: .fair))
        XCTAssertFalse(FanSystemSafetyPolicy.requiresAutomaticControl(thermalState: .serious))
        XCTAssertTrue(FanSystemSafetyPolicy.requiresAutomaticControl(thermalState: .critical))
    }

    func testWatchdogReleasesControlWithInvalidTimingOrExpiredLease() {
        for elapsed in [Double.nan, .infinity, -.infinity, -1, 12] {
            XCTAssertTrue(FanWatchdogPolicy.shouldRestoreAutomatic(manualFanCount: 1, elapsed: elapsed))
        }
        for timeout in [Double.nan, .infinity, 0, -1] {
            XCTAssertTrue(FanWatchdogPolicy.shouldRestoreAutomatic(manualFanCount: 1, elapsed: 1, timeout: timeout))
        }
        XCTAssertFalse(FanWatchdogPolicy.shouldRestoreAutomatic(manualFanCount: 0, elapsed: .infinity))
    }

    func testTemperatureAloneDoesNotClaimMeasuredThrottling() {
        let message = ThermalHeadroom.alertMessage(for: 96)
        XCTAssertNotNil(message)
        XCTAssertFalse(message!.contains("Throttling activo"))
        XCTAssertTrue(message!.contains("umbral de la app"))
    }
}
