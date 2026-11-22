import XCTest
@testable import VentiladorMacOS

final class FanDiagnosticTests: XCTestCase {
    private func samples(_ rpms: [Double], interval: Double = 0.5) -> [FanDiagnosticPolicy.Sample] {
        rpms.enumerated().map { .init(elapsed: Double($0.offset + 1) * interval, rpm: $0.element) }
    }

    func testTargetUsesValidatedHardwareLimitsAndNeverRequestsSlowdown() {
        XCTAssertNil(FanDiagnosticPolicy.targetRPM(baseline: 1800, minimumRPM: 0, maximumRPM: 0))
        XCTAssertNil(FanDiagnosticPolicy.targetRPM(baseline: .nan, minimumRPM: 1200, maximumRPM: 6000))
        XCTAssertNil(FanDiagnosticPolicy.targetRPM(baseline: 1800, minimumRPM: 6000, maximumRPM: 1200))
        XCTAssertEqual(FanDiagnosticPolicy.targetRPM(baseline: 1800, minimumRPM: 1200, maximumRPM: 6000), 2760)
        XCTAssertEqual(FanDiagnosticPolicy.targetRPM(baseline: 5900, minimumRPM: 1200, maximumRPM: 6000), 6000)
    }

    func testRetainedBaselineAtSeventyFivePercentOfTargetDoesNotPass() {
        let assessment = FanDiagnosticPolicy.assess(baseline: 3000, target: 4000, maximumRPM: 6000,
                                                     samples: samples([3000, 3000, 3000, 3000]))
        XCTAssertEqual(assessment.outcome, .inconclusive)
        XCTAssertNil(assessment.observedRiseRPMPerSecond)
    }

    func testSingleSpikeDoesNotEstablishResponse() {
        let assessment = FanDiagnosticPolicy.assess(baseline: 1800, target: 3000, maximumRPM: 6000,
                                                     samples: samples([1800, 3000, 1800, 1800]))
        XCTAssertEqual(assessment.outcome, .inconclusive)
        XCTAssertEqual(assessment.peakRPM, 3000)
    }

    func testRecentSustainedResponseUsesActualElapsedTime() {
        let assessment = FanDiagnosticPolicy.assess(baseline: 1800, target: 3000, maximumRPM: 6000,
                                                     samples: samples([2200, 2900, 2950, 3000], interval: 2))
        XCTAssertEqual(assessment.outcome, .responseObserved)
        XCTAssertEqual(assessment.duration, 8)
        XCTAssertEqual(assessment.sampleCount, 4)
        XCTAssertEqual(assessment.observedRiseRPMPerSecond ?? -1, 150, accuracy: 0.01)
    }

    func testNearMaximumReportsRotationWithoutInventingAcceleration() {
        let assessment = FanDiagnosticPolicy.assess(baseline: 5900, target: 6000, maximumRPM: 6000,
                                                     samples: samples([5910, 5950, 5990]))
        XCTAssertEqual(assessment.outcome, .rotationObserved)
        XCTAssertNil(assessment.observedRiseRPMPerSecond)
    }

    func testFailedFinalReadCannotReuseEarlierSuccessfulReadings() {
        let assessment = FanDiagnosticPolicy.assess(baseline: 1800, target: 3000, maximumRPM: 6000,
                                                     samples: samples([2900, 2950, 3000, .nan, .nan]))
        XCTAssertEqual(assessment.outcome, .inconclusive)
        XCTAssertEqual(assessment.sampleCount, 3)
        XCTAssertEqual(assessment.duration, 2.5)
    }

    func testInvalidAndRepeatedTimesCannotProvideThreeMeasurements() {
        let assessment = FanDiagnosticPolicy.assess(baseline: 1800, target: 3000, maximumRPM: 6000,
            samples: [.init(elapsed: 0.5, rpm: 3000), .init(elapsed: 0.5, rpm: 3000),
                      .init(elapsed: .nan, rpm: 3000), .init(elapsed: 1, rpm: .infinity),
                      .init(elapsed: 1.5, rpm: -1), .init(elapsed: 2, rpm: 100_000)])
        XCTAssertEqual(assessment.outcome, .inconclusive)
        XCTAssertEqual(assessment.sampleCount, 1)
    }

    func testStoppedFanCanDemonstrateResponseWithoutAssumingTachometerFailure() {
        let assessment = FanDiagnosticPolicy.assess(baseline: 0, target: 1200, maximumRPM: 6000,
                                                     samples: samples([0, 1160, 1190, 1200]))
        XCTAssertEqual(assessment.outcome, .responseObserved)
    }

    func testRisingThermalDemandAbortsTheFixedDiagnosticTarget() {
        XCTAssertFalse(FanDiagnosticPolicy.shouldAbortForThermalDemand(
            targetRPM: 3000, controlTemperature: 40, minimumRPM: 1200, maximumRPM: 6000))
        XCTAssertTrue(FanDiagnosticPolicy.shouldAbortForThermalDemand(
            targetRPM: 3000, controlTemperature: 90, minimumRPM: 1200, maximumRPM: 6000))
        XCTAssertTrue(FanDiagnosticPolicy.shouldAbortForThermalDemand(
            targetRPM: 3000, controlTemperature: 95, minimumRPM: 1200, maximumRPM: 6000))
        XCTAssertFalse(FanDiagnosticPolicy.shouldAbortForThermalDemand(
            targetRPM: 6000, controlTemperature: 95, minimumRPM: 1200, maximumRPM: 6000))
    }

    func testThermalDemandGuardRejectsInvalidTelemetryAndTargets() {
        for temperature in [Double.nan, .infinity, -.infinity, 0, 115] {
            XCTAssertTrue(FanDiagnosticPolicy.shouldAbortForThermalDemand(
                targetRPM: 6000, controlTemperature: temperature, minimumRPM: 1200, maximumRPM: 6000))
        }
        for target in [Double.nan, .infinity, -1, 6001] {
            XCTAssertTrue(FanDiagnosticPolicy.shouldAbortForThermalDemand(
                targetRPM: target, controlTemperature: 40, minimumRPM: 1200, maximumRPM: 6000))
        }
        XCTAssertTrue(FanDiagnosticPolicy.shouldAbortForThermalDemand(
            targetRPM: 3000, controlTemperature: 40, minimumRPM: 6000, maximumRPM: 1200))
    }

    func testInvalidBaselineCannotProduceAResponseAssessment() {
        for baseline in [Double.nan, .infinity, -1000, 100_000] {
            let assessment = FanDiagnosticPolicy.assess(baseline: baseline, target: 3000, maximumRPM: 6000,
                                                         samples: samples([2900, 2950, 3000]))
            XCTAssertEqual(assessment.outcome, .inconclusive)
        }
    }

    func testSparseOrLateReadingsCannotClaimAResponse() {
        for values in [
            [FanDiagnosticPolicy.Sample(elapsed: 1, rpm: 3000), .init(elapsed: 5, rpm: 3000), .init(elapsed: 9, rpm: 3000)],
            [FanDiagnosticPolicy.Sample(elapsed: 14, rpm: 3000), .init(elapsed: 14.5, rpm: 3000), .init(elapsed: 15, rpm: 3000)]
        ] {
            let assessment = FanDiagnosticPolicy.assess(
                baseline: 1800, target: 3000, maximumRPM: 6000, samples: values
            )
            XCTAssertEqual(assessment.outcome, .inconclusive)
            XCTAssertNil(assessment.observedRiseRPMPerSecond)
        }
    }

    @MainActor
    func testFailedAutomaticRestorationCannotReportSuccessOrPermitAnotherTest() async {
        let monitor = FanMonitorService(previewMode: true)
        XCTAssertTrue(monitor.installSimulatedFanControl(applyState: { _, _, _ in true }, resetAll: { false }))
        monitor.startFanTest()
        await waitForCompletion(monitor)
        XCTAssertTrue(monitor.isAutomaticRecoveryPending)
        XCTAssertFalse(monitor.canControlFans)
        XCTAssertTrue(monitor.fanTestResults.isEmpty)
        monitor.startFanTest()
        XCTAssertFalse(monitor.isFanTestRunning)
        XCTAssertTrue(monitor.isAutomaticRecoveryPending)
    }

    @MainActor
    func testDiagnosticWaitsForConfirmedAutomaticRecoveryBeforeTryingAFan() async {
        let monitor = FanMonitorService(previewMode: true)
        var releases = 0
        var checks = 0
        XCTAssertTrue(
            monitor.installSimulatedFanControl(
                applyState: { _, _, _ in true },
                resetAll: {
                    releases += 1
                    return releases > 1
                },
                diagnostics: {
                    XCTAssertTrue(monitor.isAutomaticRecoveryPending)
                    XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto })
                    XCTAssertEqual(monitor.fanTestProgress, 0)
                    checks += 1
                    let recovered = checks == 2
                    return try? JSONSerialization.data(withJSONObject: [
                        "automaticRecoveryPending": !recovered,
                        "lastAutomaticRecoverySucceeded": recovered,
                        "manualFanIndices": recovered ? [] : [0],
                        "pendingFanIndices": [],
                        "powerTransitionSafetyActive": false,
                    ])
                }))
        monitor.startFanTest()
        await waitForCompletion(monitor)

        XCTAssertEqual(checks, 2)
        XCTAssertEqual(releases, 2, "Only the initial handoff and the final cleanup send a reset")
        XCTAssertEqual(monitor.fanTestResults.count, monitor.fans.count)
        XCTAssertFalse(monitor.isAutomaticRecoveryPending)
    }

    @MainActor
    func testCancellationOwnsSessionUntilCleanupAndCannotPublishSuccessLater() async {
        let monitor = FanMonitorService(previewMode: true)
        monitor.startFanTest()
        monitor.cancelFanTest()
        monitor.startFanTest() // Must not replace the still-cleaning-up session.
        XCTAssertTrue(monitor.isFanTestRunning)
        await waitForCompletion(monitor)
        XCTAssertFalse(monitor.isFanTestRunning)
        XCTAssertTrue(monitor.fanTestStatusMessage.contains("cancelada"))
        XCTAssertTrue(monitor.fanTestResults.isEmpty)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto && $0.targetRPM == nil })
        monitor.startFanTest()
        await waitForCompletion(monitor)
        XCTAssertFalse(monitor.isFanTestRunning)
        XCTAssertEqual(monitor.fanTestResults.count, monitor.fans.count)
        XCTAssertTrue(monitor.fanTestResults.allSatisfy(\.isSimulated))
        XCTAssertTrue(monitor.fanTestResults.allSatisfy { $0.mechanicalHealthScore == nil && $0.aiAssessment == nil })
    }

    @MainActor
    func testActiveDiagnosticRejectsCompetingManualCommands() async {
        let monitor = FanMonitorService(previewMode: true)
        let fan = monitor.fans[0]
        monitor.startFanTest()
        monitor.setFanTargetRPM(fan.id, rpm: fan.maximumRPM)
        monitor.setFanMode(fan.id, mode: .smart)
        XCTAssertTrue(monitor.fans.allSatisfy { $0.mode == .auto })
        monitor.cancelFanTest()
        await waitForCompletion(monitor)
    }

    @MainActor
    func testPreviewCannotBypassMissingPhysicalLimits() {
        let monitor = FanMonitorService(previewMode: true)
        monitor.fans[0].maximumRPM = 0
        monitor.startFanTest()
        XCTAssertFalse(monitor.isFanTestRunning)
        XCTAssertTrue(monitor.fanTestResults.isEmpty)
    }

    @MainActor
    private func waitForCompletion(_ monitor: FanMonitorService) async {
        for _ in 0..<60 {
            if !monitor.isFanTestRunning { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Synthetic fan test did not finish its cleanup")
    }
}
