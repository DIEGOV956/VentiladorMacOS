import XCTest
@testable import VentiladorMacOS
import VentiladorXPCProtocol

final class FanControlResumptionTests: XCTestCase {
    func testDeferredFansDoNotMaintainDiagnosticOverride() {
        XCTAssertFalse(FanManualSessionPolicy.shouldMaintainOverride(
            controlledFanIndices: [], pendingFanIndices: []))
        XCTAssertFalse(FanManualSessionPolicy.shouldMaintainOverride(
            controlledFanIndices: [0, 1], pendingFanIndices: [0, 1]))
        XCTAssertTrue(FanManualSessionPolicy.shouldMaintainOverride(
            controlledFanIndices: [0, 1], pendingFanIndices: [1]))
        XCTAssertTrue(FanManualSessionPolicy.shouldMaintainOverride(
            controlledFanIndices: [0], pendingFanIndices: []))
    }

    private func fan(mode: FanMode, actual: Double = 2200, target: Double = 5500) -> Fan {
        Fan(id: 0, name: "Left", actualRPM: actual, minimumRPM: 1200,
            maximumRPM: 6000, targetRPM: target, mode: mode)
    }

    func testResumptionUsesMeasuredRPMInsteadOfPreviousTarget() {
        for mode in [FanMode.smart, .gamer, .manual] {
            XCTAssertEqual(FanControlResumptionPolicy.initialTarget(
                fan: fan(mode: mode), controlTemperature: 40
            ), 2200)
        }
    }

    func testAutoResumptionDoesNotWriteTarget() {
        XCTAssertNil(FanControlResumptionPolicy.initialTarget(
            fan: fan(mode: .auto), controlTemperature: 99
        ))
    }

    func testStoppedFanResumesWithinPhysicalRange() {
        XCTAssertEqual(FanControlResumptionPolicy.initialTarget(
            fan: fan(mode: .smart, actual: 0), controlTemperature: 40
        ), 1200)
    }

    func testCriticalHeatOverridesGentleResumption() {
        let initial = FanControlResumptionPolicy.initialTarget(
            fan: fan(mode: .manual, actual: 0), controlTemperature: 96
        )
        XCTAssertEqual(initial, 6000)
        XCTAssertEqual(FanRampPolicy.nextRPM(current: 2200, target: 6000,
            controlTemperature: 96, normalStepUp: 100, normalStepDown: 50, interval: 1), 6000)
    }

    func testNormalResumptionApproachesRetainedTargetGradually() {
        XCTAssertEqual(FanRampPolicy.nextRPM(current: 2200, target: 5500,
            controlTemperature: 40, normalStepUp: 100, normalStepDown: 50, interval: 1), 2300)
        XCTAssertEqual(FanRampPolicy.nextRPM(current: 5500, target: 2200,
            controlTemperature: 40, normalStepUp: 100, normalStepDown: 50, interval: 1), 5450)
    }

    func testCustomRPMRejectsMalformedAndOutOfRangeValues() {
        for text in ["", "abc", "nan", "inf", "-3000", "3000.5", "1e4", "1199", "6001"] {
            XCTAssertNil(ManualRPMEntryPolicy.validatedRPM(text, minimumRPM: 1200, maximumRPM: 6000))
        }
        XCTAssertEqual(ManualRPMEntryPolicy.validatedRPM(" 3000 ", minimumRPM: 1200, maximumRPM: 6000), 3000)
        XCTAssertEqual(ManualRPMEntryPolicy.validatedRPM("1200", minimumRPM: 1200, maximumRPM: 6000), 1200)
        XCTAssertEqual(ManualRPMEntryPolicy.validatedRPM("6000", minimumRPM: 1200, maximumRPM: 6000), 6000)
    }

    @MainActor
    func testPreviewManualEntryRetainsRequestedRPMAndSmartStillWorks() {
        let monitor = FanMonitorService(previewMode: true)
        let fanID = monitor.fans[0].id
        monitor.setFanTargetRPM(fanID, rpm: 3000)
        XCTAssertEqual(monitor.fans[0].mode, .manual)
        XCTAssertEqual(monitor.fans[0].targetRPM, 3000)
        monitor.activateSmartMode()
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .smart })
    }
}
