import XCTest
@testable import VentiladorMacOS
import VentiladorXPCProtocol

final class ManualFanTargetTests: XCTestCase {
    func testProtectiveTargetCanFallBackToTheRetainedRequestAfterCooling() throws {
        let fan = manualFan()
        let warm = try XCTUnwrap(ManualFanTargetPolicy.status(for: fan, controlTemperature: 70))
        XCTAssertEqual(warm.requestedRPM, 3000)
        XCTAssertGreaterThan(warm.protectedRPM, 3000)
        XCTAssertTrue(warm.requiresThermalProtection)
        let cool = try XCTUnwrap(ManualFanTargetPolicy.status(for: fan, controlTemperature: 40))
        XCTAssertEqual(cool.requestedRPM, 3000)
        XCTAssertEqual(cool.protectedRPM, 3000)
        XCTAssertFalse(cool.requiresThermalProtection)
        XCTAssertEqual(fan.targetRPM, 3000)
        var command = warm.protectedRPM
        for _ in 0..<100 {
            let next = FanRampPolicy.nextRPM(current: command, target: cool.protectedRPM,
                controlTemperature: 40, normalStepUp: 100, normalStepDown: 50, interval: 1)
            XCTAssertLessThanOrEqual(next, command)
            XCTAssertGreaterThanOrEqual(next, cool.requestedRPM)
            command = next
        }
        XCTAssertEqual(command, cool.requestedRPM)
    }

    func testEmergencyRetainsRequestWhileProtectingAtEachFansMaximum() throws {
        var fan = manualFan()
        for maximum in [5000.0, 6800] {
            fan.maximumRPM = maximum
            let status = try XCTUnwrap(ManualFanTargetPolicy.status(for: fan, controlTemperature: 95))
            XCTAssertEqual(status.requestedRPM, 3000)
            XCTAssertEqual(status.protectedRPM, maximum)
        }
    }

    func testInvalidOrAutomaticStateDoesNotInventAProtectedOrAcknowledgedCommand() throws {
        var fan = manualFan()
        for temperature in [Double.nan, .infinity, 0, 150] {
            XCTAssertNil(ManualFanTargetPolicy.status(for: fan, controlTemperature: temperature))
        }
        let status = try XCTUnwrap(ManualFanTargetPolicy.status(for: fan, controlTemperature: 70, commandedRPM: .nan))
        XCTAssertNil(status.commandedRPM)
        XCTAssertEqual(fan.actualRPM, 3500)
        fan.mode = .auto
        XCTAssertNil(ManualFanTargetPolicy.status(for: fan, controlTemperature: 70, commandedRPM: 4000))
        fan.mode = .manual
        fan.maximumRPM = 0
        XCTAssertNil(ManualFanTargetPolicy.status(for: fan, controlTemperature: 70))
    }

    @MainActor
    func testFixedProfilePreviewRetainsRequestedValueBelowItsProtectedTarget() throws {
        let monitor = FanMonitorService(previewMode: true)
        let profile = try XCTUnwrap(monitor.profileStore.addFixedSpeedProfile(name: "Protected 3000", rpm: 3000, selectOnCreate: false))
        XCTAssertTrue(monitor.activateProfile(profile))
        for fan in monitor.fans {
            XCTAssertEqual(fan.targetRPM, 3000)
            let status = try XCTUnwrap(monitor.manualTargetStatus(for: fan.id))
            XCTAssertTrue(status.requiresThermalProtection)
            XCTAssertGreaterThan(fan.actualRPM, 3000)
            XCTAssertEqual(status.protectedRPM, fan.actualRPM)
        }
    }

    @MainActor
    func testIndividualPreviewUsesTheSameThermalProtectionAsAProfile() throws {
        let monitor = FanMonitorService(previewMode: true)
        let fanID = try XCTUnwrap(monitor.fans.first?.id)
        monitor.setFanTargetRPM(fanID, rpm: 3000)
        let fan = try XCTUnwrap(monitor.fans.first { $0.id == fanID })
        XCTAssertEqual(fan.targetRPM, 3000)
        let status = try XCTUnwrap(monitor.manualTargetStatus(for: fanID))
        XCTAssertEqual(status.protectedRPM, fan.actualRPM)
        XCTAssertGreaterThan(status.protectedRPM, status.requestedRPM)
    }

    @MainActor
    func testAsyncProfileSendsProtectedSpeedWithoutReplacingTheRequest() async throws {
        let monitor = FanMonitorService(previewMode: true)
        let profile = try XCTUnwrap(monitor.profileStore.addFixedSpeedProfile(name: "Protected 3000", rpm: 3000, selectOnCreate: false))
        let recorder = CommandRecorder()
        XCTAssertTrue(monitor.installSimulatedFanControl(applyState: { id, manual, rpm in
            recorder.apply(id: id, manual: manual, rpm: rpm)
        }, resetAll: { true }))
        XCTAssertTrue(monitor.activateProfile(profile))
        try await waitForControl(monitor)
        for fan in monitor.fans {
            let status = try XCTUnwrap(monitor.manualTargetStatus(for: fan.id))
            XCTAssertEqual(fan.targetRPM, 3000)
            XCTAssertGreaterThan(try XCTUnwrap(recorder.commands[fan.id]), 3000)
            XCTAssertEqual(status.commandedRPM, recorder.commands[fan.id])
            XCTAssertEqual(status.protectedRPM, status.commandedRPM)
        }
    }

    @MainActor
    func testRejectedIndividualEditRestoresRequestAndAcknowledgedCommand() async throws {
        let monitor = FanMonitorService(previewMode: true)
        let fanID = try XCTUnwrap(monitor.fans.first?.id)
        let recorder = CommandRecorder()
        XCTAssertTrue(monitor.installSimulatedFanControl(applyState: { id, manual, rpm in
            recorder.apply(id: id, manual: manual, rpm: rpm)
        }, resetAll: { true }))
        monitor.setFanTargetRPM(fanID, rpm: 3000)
        try await waitForControl(monitor)
        let accepted = try XCTUnwrap(monitor.manualTargetStatus(for: fanID))
        recorder.acceptsWrites = false
        monitor.setFanTargetRPM(fanID, rpm: 4000)
        XCTAssertNil(monitor.manualTargetStatus(for: fanID)?.commandedRPM)
        try await waitForControl(monitor)
        let restored = try XCTUnwrap(monitor.manualTargetStatus(for: fanID))
        XCTAssertEqual(restored.requestedRPM, 3000)
        XCTAssertEqual(restored.commandedRPM, accepted.commandedRPM)
        XCTAssertEqual(recorder.commands[fanID], accepted.commandedRPM)
    }

    @MainActor
    func testEnteringManualModeBoundsItsRetainedRequestToPhysicalLimits() async throws {
        for actualRPM in [7200.0, .nan] {
            let monitor = FanMonitorService(previewMode: true)
            monitor.fans[0].actualRPM = actualRPM
            let fan = monitor.fans[0]
            let recorder = CommandRecorder()
            XCTAssertTrue(monitor.installSimulatedFanControl(applyState: { id, manual, rpm in
                recorder.apply(id: id, manual: manual, rpm: rpm)
            }, resetAll: { true }))
            monitor.setFanMode(fan.id, mode: .manual)
            try await waitForControl(monitor)
            let status = try XCTUnwrap(monitor.manualTargetStatus(for: fan.id))
            XCTAssertEqual(status.requestedRPM, actualRPM.isFinite ? fan.maximumRPM : fan.minimumRPM)
            XCTAssertEqual(monitor.fans[0].targetRPM, status.requestedRPM)
            XCTAssertEqual(status.commandedRPM, recorder.commands[fan.id])
        }
    }

    @MainActor
    private func waitForControl(_ monitor: FanMonitorService) async throws {
        for _ in 0..<100 {
            if monitor.pendingFanControls.isEmpty { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Simulated fan-control transaction did not quiesce")
    }

    private func manualFan() -> Fan {
        Fan(id: 0, name: "Fan", actualRPM: 3500, minimumRPM: 2317, maximumRPM: 6800, targetRPM: 3000, mode: .manual)
    }
}

@MainActor
private final class CommandRecorder {
    var commands: [Int: Double] = [:]
    var acceptsWrites = true

    func apply(id: Int, manual: Bool, rpm: Double?) -> Bool {
        guard acceptsWrites else { return false }
        if manual, let rpm { commands[id] = rpm }
        return true
    }
}
