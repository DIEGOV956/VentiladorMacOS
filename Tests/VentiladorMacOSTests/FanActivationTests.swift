import XCTest
@testable import VentiladorMacOS

@MainActor
final class FanActivationTests: XCTestCase {
    func testRejectedProfileDoesNotPublishSelectionPreferenceOrPartialModes() throws {
        let monitor = FanMonitorService(previewMode: true)
        let profile = try fixedProfile(monitor)
        let selected = monitor.profileStore.selectedProfileID
        let modes = monitor.fans.map(\.mode)
        let preference = monitor.coolingPreference
        monitor.helperAvailable = false

        XCTAssertFalse(monitor.activateProfile(profile))
        XCTAssertFalse(monitor.activateQuickPreset(.silent))
        XCTAssertFalse(monitor.activateSmartMode())
        XCTAssertFalse(monitor.activateGamerMode())
        XCTAssertEqual(monitor.profileStore.selectedProfileID, selected)
        XCTAssertEqual(monitor.fans.map(\.mode), modes)
        XCTAssertEqual(monitor.coolingPreference, preference)
        XCTAssertNil(monitor.currentQuickPreset)
    }

    func testOneInvalidFanRejectsTheEntireGroupBeforeChangingAnotherFan() {
        let monitor = FanMonitorService(previewMode: true)
        let first = monitor.fans[0]
        monitor.fans[1].maximumRPM = 0
        XCTAssertFalse(monitor.activateQuickPreset(.maxPerformance))
        XCTAssertEqual(monitor.fans[0].mode, first.mode)
        XCTAssertEqual(monitor.fans[0].targetRPM, first.targetRPM)
        XCTAssertNil(monitor.currentQuickPreset)
    }

    func testDiagnosticBlocksProfilesAndPresetsWithoutChangingSelection() async throws {
        let monitor = FanMonitorService(previewMode: true)
        let fixed = try fixedProfile(monitor)
        monitor.startFanTest()
        let selected = monitor.profileStore.selectedProfileID
        let preference = monitor.coolingPreference
        XCTAssertFalse(monitor.activateProfile(fixed))
        XCTAssertFalse(monitor.activateQuickPreset(.silent))
        XCTAssertFalse(monitor.activateGamerMode())
        XCTAssertEqual(monitor.profileStore.selectedProfileID, selected)
        XCTAssertEqual(monitor.coolingPreference, preference)
        monitor.cancelFanTest()
        await waitForDiagnostic(monitor)
    }

    func testShortcutProfileRemainsQueuedDuringDiagnosticThenApplies() async throws {
        let monitor = FanMonitorService(previewMode: true)
        let suite = "FanActivationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = try fixedProfile(monitor)
        FanAutomationBridge.enqueue(profileID: profile.id, defaults: defaults)
        monitor.startFanTest()
        monitor.applyPendingShortcutAction(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: FanAutomationBridge.pendingProfileIDKey), profile.id.uuidString)
        monitor.cancelFanTest()
        await waitForDiagnostic(monitor)
        monitor.applyPendingShortcutAction(defaults: defaults)
        XCTAssertNil(defaults.string(forKey: FanAutomationBridge.pendingProfileIDKey))
        XCTAssertEqual(monitor.profileStore.selectedProfileID, profile.id)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .manual })
    }

    func testAutomaticShortcutCancelsDiagnosticInsteadOfBeingDiscardedAsAlreadyAuto() async throws {
        let monitor = FanMonitorService(previewMode: true)
        let suite = "FanActivationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        monitor.startFanTest() // Its initial desired state is already Auto.
        FanAutomationBridge.enqueue(action: .automatic, defaults: defaults)
        monitor.applyPendingShortcutAction(defaults: defaults)
        await waitForDiagnostic(monitor)
        XCTAssertTrue(monitor.fanTestStatusMessage.contains("cancelada"))
        XCTAssertNil(defaults.string(forKey: FanAutomationBridge.pendingActionKey))
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto })
    }

    func testAutomaticShortcutWaitsForFanDiscoveryBeforeAcknowledgingRelease() throws {
        let monitor = FanMonitorService(previewMode: true)
        let discoveredFans = monitor.fans
        monitor.fans = []
        let suite = "FanActivationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        FanAutomationBridge.enqueue(action: .automatic, defaults: defaults)

        monitor.applyPendingShortcutAction(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: FanAutomationBridge.pendingActionKey), "automatic")

        monitor.fans = discoveredFans
        XCTAssertTrue(monitor.activateSmartMode())
        monitor.applyPendingShortcutAction(defaults: defaults)
        XCTAssertNil(defaults.string(forKey: FanAutomationBridge.pendingActionKey))
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto && $0.targetRPM == nil })
    }

    func testAutoReleaseDoesNotRequireActiveControlAuthorizationOrLimits() {
        let monitor = FanMonitorService(previewMode: true)
        monitor.helperAvailable = false
        monitor.fans[0].maximumRPM = 0
        XCTAssertTrue(monitor.activateQuickPreset(.macOSAuto))
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto && $0.targetRPM == nil })
        XCTAssertEqual(monitor.currentQuickPreset, .macOSAuto)
    }

    func testTemporaryReleaseRetainsRequestedModeAndExplicitReleaseClearsIt() async {
        let monitor = FanMonitorService(previewMode: true)
        XCTAssertTrue(monitor.activateQuickPreset(.silent))
        let requested = monitor.fans.map(\.mode)
        let temporarilyReleased = await monitor.resetAllFansToAuto(preserveRequestedModes: true)
        XCTAssertTrue(temporarilyReleased)
        XCTAssertEqual(monitor.fans.map(\.mode), requested)
        XCTAssertEqual(monitor.currentQuickPreset, .silent)
        let explicitlyReleased = await monitor.resetAllFansToAuto()
        XCTAssertTrue(explicitlyReleased)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto && $0.targetRPM == nil })
        XCTAssertEqual(monitor.currentQuickPreset, .macOSAuto)
    }

    func testProfileActivationUsesStoredProfileAndRejectsUnknownIdentifier() throws {
        let monitor = FanMonitorService(previewMode: true)
        let profile = try fixedProfile(monitor)
        var staleCopy = profile
        staleCopy.fixedSpeedRPM = 100_000
        XCTAssertTrue(monitor.activateProfile(staleCopy))
        XCTAssertEqual(monitor.profileStore.selectedProfileID, profile.id)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.targetRPM == Double(profile.fixedSpeedRPM!) })
        let selected = monitor.profileStore.selectedProfileID
        XCTAssertFalse(monitor.activateProfile(FanControlProfile(name: "Perfil inexistente")))
        XCTAssertEqual(monitor.profileStore.selectedProfileID, selected)
    }

    func testPowerAutomationDoesNotOverrideManualSelectionWithoutPowerOrConfiguredProfileChange() throws {
        let monitor = FanMonitorService(previewMode: true)
        let automated = try fixedProfile(monitor)
        let manual = try fixedProfile(monitor, rpm: 4500)
        monitor.profileStore.autoPowerSwitchEnabled = true
        monitor.profileStore.acProfileID = automated.id
        monitor.profileStore.batteryProfileID = automated.id
        XCTAssertTrue(monitor.activateSmartMode())
        monitor.evaluateAutoPowerSwitch()
        XCTAssertEqual(monitor.profileStore.selectedProfileID, automated.id)
        XCTAssertTrue(monitor.activateProfile(manual))
        monitor.evaluateAutoPowerSwitch()
        XCTAssertEqual(monitor.profileStore.selectedProfileID, manual.id)
        monitor.profileStore.autoPowerSwitchEnabled = false
        monitor.evaluateAutoPowerSwitch()
        monitor.profileStore.autoPowerSwitchEnabled = true
        monitor.evaluateAutoPowerSwitch()
        XCTAssertEqual(monitor.profileStore.selectedProfileID, automated.id)
    }

    func testRejectedPowerAutomationDoesNotCommitSelectionAndCanRetryWhenAuthorized() throws {
        let monitor = FanMonitorService(previewMode: true)
        let automated = try fixedProfile(monitor)
        monitor.profileStore.autoPowerSwitchEnabled = true
        monitor.profileStore.acProfileID = automated.id
        monitor.profileStore.batteryProfileID = automated.id
        XCTAssertTrue(monitor.activateSmartMode())
        let previous = monitor.profileStore.selectedProfileID
        monitor.helperAvailable = false
        monitor.evaluateAutoPowerSwitch()
        XCTAssertEqual(monitor.profileStore.selectedProfileID, previous)
        monitor.helperAvailable = true
        monitor.evaluateAutoPowerSwitch()
        XCTAssertEqual(monitor.profileStore.selectedProfileID, automated.id)
    }

    func testMaximumShortcutUsesEachFansOwnValidatedMaximum() throws {
        let monitor = FanMonitorService(previewMode: true)
        monitor.fans[0].maximumRPM = 5000
        monitor.fans[1].maximumRPM = 6500
        let suite = "FanActivationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        FanAutomationBridge.enqueue(action: .maximum, defaults: defaults)
        monitor.applyPendingShortcutAction(defaults: defaults)
        XCTAssertEqual(monitor.fans.map(\.targetRPM), [5000, 6500])
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .manual })
    }

    func testSecondFanFailureRollsBackWholeGroupWithoutCommittingProfile() async throws {
        let monitor = FanMonitorService(previewMode: true)
        let profile = try fixedProfile(monitor)
        let previousSelection = monitor.profileStore.selectedProfileID
        let writer = SimulatedWriter()
        writer.rejectedManualFanID = monitor.fans[1].id
        install(writer, in: monitor)

        XCTAssertTrue(monitor.activateProfile(profile))
        XCTAssertEqual(monitor.pendingFanControls.count, 2)
        XCTAssertEqual(monitor.profileStore.selectedProfileID, previousSelection)
        await waitForControl(monitor)

        XCTAssertEqual(writer.manualFanIDs, monitor.fans.map(\.id))
        XCTAssertEqual(writer.resetCount, 1)
        XCTAssertEqual(monitor.profileStore.selectedProfileID, previousSelection)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto && $0.targetRPM == nil })
        XCTAssertFalse(monitor.isAutomaticRecoveryPending)
        XCTAssertEqual(monitor.currentQuickPreset, .macOSAuto)
    }

    func testFailedGroupReleaseStaysPendingUntilConfirmedReset() async throws {
        let monitor = FanMonitorService(previewMode: true)
        let profile = try fixedProfile(monitor)
        let writer = SimulatedWriter()
        writer.rejectedManualFanID = monitor.fans[1].id
        writer.resetSucceeds = false
        install(writer, in: monitor)

        XCTAssertTrue(monitor.activateProfile(profile))
        await waitForControl(monitor)
        XCTAssertTrue(monitor.isAutomaticRecoveryPending)
        XCTAssertNil(monitor.currentQuickPreset)
        XCTAssertFalse(monitor.activateSmartMode())
        XCTAssertNotNil(monitor.controlErrorMessage)

        writer.resetSucceeds = true
        let recovered = await monitor.resetAllFansToAuto()
        XCTAssertTrue(recovered)
        XCTAssertFalse(monitor.isAutomaticRecoveryPending)
        XCTAssertEqual(monitor.currentQuickPreset, .macOSAuto)
        XCTAssertEqual(writer.resetCount, 2)
        XCTAssertNil(monitor.controlErrorMessage, "Confirmed recovery must clear the pending-recovery warning")
    }

    func testAutoWaitsForLateManualReplyAndOldCleanupCannotEraseNewOperation() async throws {
        let monitor = FanMonitorService(previewMode: true)
        let profile = try fixedProfile(monitor)
        let previousSelection = monitor.profileStore.selectedProfileID
        let writer = SimulatedWriter()
        writer.pauseNextManualReply = true
        install(writer, in: monitor)

        XCTAssertTrue(monitor.activateProfile(profile))
        for _ in 0..<100 where !writer.hasPausedReply { await Task.yield() }
        XCTAssertTrue(writer.hasPausedReply)
        XCTAssertTrue(monitor.activateQuickPreset(.macOSAuto))
        await Task.yield()
        XCTAssertEqual(writer.resetCount, 0, "Auto must wait for the already-dispatched manual write")
        XCTAssertFalse(monitor.pendingFanControls.isEmpty)
        XCTAssertFalse(monitor.activateProfile(profile))
        writer.completePausedReply(success: true)
        await waitForControl(monitor)

        XCTAssertEqual(writer.manualFanIDs.count, 1, "The cancelled group must not write its second fan")
        XCTAssertEqual(writer.resetCount, 1)
        XCTAssertEqual(monitor.profileStore.selectedProfileID, previousSelection)
        XCTAssertEqual(monitor.currentQuickPreset, .macOSAuto)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto })

        XCTAssertTrue(monitor.activateProfile(profile))
        await waitForControl(monitor)
        XCTAssertEqual(monitor.profileStore.selectedProfileID, profile.id)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .manual })
    }

    func testStaleTelemetryResetFailureKeepsRecoveryPendingAndCanRetry() async {
        let monitor = FanMonitorService(previewMode: true)
        let writer = SimulatedWriter()
        writer.resetSucceeds = false
        install(writer, in: monitor)

        await monitor.enterThermalTelemetryFailSafe()
        XCTAssertFalse(monitor.isThermalTelemetryFresh)
        XCTAssertTrue(monitor.isAutomaticRecoveryPending)
        XCTAssertFalse(monitor.canControlFans)
        XCTAssertNil(monitor.currentQuickPreset)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto && $0.targetRPM == nil })
        XCTAssertTrue(monitor.controlErrorMessage?.contains("pendiente") == true)

        writer.resetSucceeds = true
        await monitor.enterThermalTelemetryFailSafe()
        XCTAssertEqual(writer.resetCount, 2)
        XCTAssertFalse(monitor.isAutomaticRecoveryPending)
        XCTAssertEqual(monitor.currentQuickPreset, .macOSAuto)
    }

    func testStaleTelemetryHandoffWaitsForAlreadyDispatchedManualWrite() async throws {
        let monitor = FanMonitorService(previewMode: true)
        let profile = try fixedProfile(monitor)
        let writer = SimulatedWriter()
        writer.pauseNextManualReply = true
        install(writer, in: monitor)
        XCTAssertTrue(monitor.activateProfile(profile))
        for _ in 0..<100 where !writer.hasPausedReply { await Task.yield() }
        XCTAssertTrue(writer.hasPausedReply)

        let handoff = Task { await monitor.enterThermalTelemetryFailSafe() }
        for _ in 0..<100 where !monitor.isAutomaticRecoveryPending { await Task.yield() }
        XCTAssertTrue(monitor.isAutomaticRecoveryPending)
        XCTAssertFalse(monitor.canControlFans)
        XCTAssertEqual(writer.resetCount, 0)
        XCTAssertNil(monitor.currentQuickPreset)
        XCTAssertFalse(monitor.activateProfile(profile))
        writer.completePausedReply(success: true)
        await handoff.value

        XCTAssertEqual(writer.manualFanIDs.count, 1)
        XCTAssertGreaterThanOrEqual(writer.resetCount, 1)
        XCTAssertFalse(monitor.isAutomaticRecoveryPending)
        XCTAssertTrue(monitor.pendingFanControls.isEmpty)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto })
        XCTAssertEqual(monitor.currentQuickPreset, .macOSAuto)
    }

    private func waitForDiagnostic(_ monitor: FanMonitorService) async {
        for _ in 0..<50 {
            if !monitor.isFanTestRunning { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Cancelled synthetic diagnostic did not finish")
    }

    private func fixedProfile(_ monitor: FanMonitorService, rpm: Int = 4000) throws -> FanControlProfile {
        try XCTUnwrap(monitor.profileStore.addFixedSpeedProfile(
            name: "Prueba \(rpm)", rpm: rpm, selectOnCreate: false))
    }

    private func install(_ writer: SimulatedWriter, in monitor: FanMonitorService) {
        XCTAssertTrue(monitor.installSimulatedFanControl(
            applyState: { id, manual, _ in await writer.apply(id: id, manual: manual) },
            resetAll: { writer.resetCount += 1; return writer.resetSucceeds }))
    }

    private func waitForControl(_ monitor: FanMonitorService) async {
        for _ in 0..<100 {
            if monitor.pendingFanControls.isEmpty { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Simulated fan-control transaction did not quiesce")
    }
}

@MainActor
private final class SimulatedWriter {
    var manualFanIDs: [Int] = []
    var rejectedManualFanID: Int?
    var resetSucceeds = true
    var resetCount = 0
    var pauseNextManualReply = false
    private var pausedReply: CheckedContinuation<Bool, Never>?

    var hasPausedReply: Bool { pausedReply != nil }

    func apply(id: Int, manual: Bool) async -> Bool {
        guard manual else { return true }
        manualFanIDs.append(id)
        if pauseNextManualReply {
            pauseNextManualReply = false
            return await withCheckedContinuation { pausedReply = $0 }
        }
        return id != rejectedManualFanID
    }

    func completePausedReply(success: Bool) {
        let pending = pausedReply
        pausedReply = nil
        pending?.resume(returning: success)
    }
}
