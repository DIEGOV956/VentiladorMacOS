import XCTest
import VentiladorSMCCore
import VentiladorXPCProtocol

final class FanAcquisitionBudgetTests: XCTestCase {
    func testAgedLeaseKeepsRollbackReserveWithoutRenewingTheAcquisitionWindow() {
        let heartbeat = ContinuousClock().now
        let receivedAt = heartbeat.advanced(by: .seconds(7))
        let requested = receivedAt.advanced(by: .seconds(FanControlXPC.manualAcquisitionTimeout))
        let deadline = FanAcquisitionDeadlinePolicy.boundedDeadline(requested: requested, lastHeartbeat: heartbeat)
        XCTAssertEqual(deadline, heartbeat.advanced(by: .seconds(8)))
        XCTAssertLessThan(deadline, heartbeat.advanced(by: .seconds(FanControlXPC.watchdogTimeout)))

        var instant = receivedAt
        var attempts = 0
        XCTAssertFalse(
            FanControlAcquisition.retry(
                until: deadline, interval: 0.1,
                now: { instant }, sleep: { instant = instant.advanced(by: .seconds($0)) },
                shouldContinue: { true },
                operation: {
                    attempts += 1; return false
                }
            ))
        XCTAssertGreaterThan(attempts, 0)
        XCTAssertEqual(instant, deadline)
        let priorAttempts = attempts
        XCTAssertFalse(
            FanControlAcquisition.retry(
                until: FanAcquisitionDeadlinePolicy.boundedDeadline(requested: requested, lastHeartbeat: heartbeat),
                interval: 0.1, now: { instant }, sleep: { _ in XCTFail("An expired lease must not wait") },
                shouldContinue: { true },
                operation: {
                    attempts += 1; return true
                }
            ))
        XCTAssertEqual(attempts, priorAttempts)
    }

    func testNestedUnlockExhaustsOneBudgetWithoutStartingAnotherAttempt() {
        let start = ContinuousClock().now
        let deadline = start.advanced(by: .seconds(FanControlXPC.manualAcquisitionTimeout))
        var instant = start
        var acquisitions = 0
        var modeWrites = 0
        let accepted = FanControlAcquisition.retry(
            until: deadline,
            interval: 0.1,
            now: { instant },
            sleep: { instant = instant.advanced(by: .seconds($0)) },
            shouldContinue: { true },
            operation: {
                acquisitions += 1
                // A firmware accepts the diagnostic lease but never the mode.
                guard
                    FanControlAcquisition.pause(
                        0.5, until: deadline, now: { instant },
                        sleep: { instant = instant.advanced(by: .seconds($0)) }
                    )
                else { return false }
                return FanControlAcquisition.retry(
                    until: deadline,
                    interval: 0.1,
                    now: { instant },
                    sleep: { instant = instant.advanced(by: .seconds($0)) },
                    shouldContinue: { true },
                    operation: {
                        modeWrites += 1
                        XCTAssertLessThan(instant, deadline)
                        return false
                    }
                )
            }
        )
        XCTAssertFalse(accepted)
        XCTAssertEqual(acquisitions, 1)
        XCTAssertGreaterThan(modeWrites, 0)
        XCTAssertEqual(instant, deadline)
        XCTAssertLessThan(FanControlXPC.manualAcquisitionTimeout, FanControlXPC.watchdogTimeout)
        XCTAssertLessThan(FanControlXPC.manualAcquisitionTimeout, FanControlXPC.controlOperationTimeout)
    }

    func testQueuedRequestAlreadyExpiredCannotStartAcquisition() {
        let receivedAt = ContinuousClock().now
        let deadline = receivedAt.advanced(by: .seconds(FanControlXPC.manualAcquisitionTimeout))
        var attempts = 0
        let accepted = FanControlAcquisition.retry(
            until: deadline, interval: 0.1,
            now: { deadline }, sleep: { _ in XCTFail("Expired work must not wait") },
            shouldContinue: { true },
            operation: {
                attempts += 1; return true
            }
        )
        XCTAssertFalse(accepted)
        XCTAssertEqual(attempts, 0)
    }

    func testMultipleFansShareRemainingBudgetAndFinalPauseIsClamped() {
        let start = ContinuousClock().now
        let deadline = start.advanced(by: .seconds(8))
        var instant = start
        var attemptedFans: [Int] = []
        var sleeps: [TimeInterval] = []
        for fan in 0..<3 {
            _ = FanControlAcquisition.retry(
                until: deadline, interval: 0.1,
                now: { instant },
                sleep: {
                    sleeps.append($0); instant = instant.advanced(by: .seconds($0))
                },
                shouldContinue: { true },
                operation: {
                    attemptedFans.append(fan)
                    if fan == 0 {
                        instant = instant.advanced(by: .seconds(7.95))
                        return true
                    }
                    return false
                }
            )
        }
        XCTAssertEqual(attemptedFans, [0, 1])
        XCTAssertEqual(sleeps.count, 1)
        XCTAssertEqual(sleeps[0], 0.05, accuracy: 0.000_001)
        XCTAssertEqual(instant, deadline)
    }

    func testSafetyTransitionStopsRetriesAndLateSuccessIsRejected() {
        let start = ContinuousClock().now
        let deadline = start.advanced(by: .seconds(8))
        var instant = start
        var safe = true
        var attempts = 0
        XCTAssertFalse(
            FanControlAcquisition.retry(
                until: deadline, interval: 0.1, now: { instant },
                sleep: { _ in XCTFail("Safety transition must stop immediately") },
                shouldContinue: { safe },
                operation: {
                    attempts += 1; safe = false; return true
                }
            ))
        XCTAssertEqual(attempts, 1)

        XCTAssertFalse(
            FanControlAcquisition.retry(
                until: deadline, interval: 0.1, now: { instant },
                sleep: { _ in XCTFail("Late success must not retry") },
                shouldContinue: { true },
                operation: {
                    instant = deadline; return true
                }
            ))
    }

    func testEitherConfirmedManualMechanismCanEstablishOwnership() {
        for mode in [UInt8(0), 1, 3] {
            XCTAssertTrue(FanManualStatePolicy.isVerifiedManual(observedMode: mode, observedForceBit: true))
        }
        XCTAssertTrue(FanManualStatePolicy.isVerifiedManual(observedMode: 1, observedForceBit: false))
        XCTAssertTrue(
            FanManualStatePolicy.isVerifiedManual(
                observedMode: nil, observedForceBit: true, modeKeyConfirmedAbsent: true
            ))
        XCTAssertTrue(
            FanManualStatePolicy.isVerifiedManual(
                observedMode: 1, observedForceBit: nil, forceKeyConfirmedAbsent: true
            ))
        for mode in [UInt8(0), 3] {
            XCTAssertFalse(FanManualStatePolicy.isVerifiedManual(observedMode: mode, observedForceBit: false))
        }
    }

    func testUnreadableAbsentOrUnknownMechanismsCannotEstablishOwnership() {
        XCTAssertFalse(FanManualStatePolicy.isVerifiedManual(observedMode: nil, observedForceBit: true))
        XCTAssertFalse(FanManualStatePolicy.isVerifiedManual(observedMode: 1, observedForceBit: nil))
        XCTAssertFalse(
            FanManualStatePolicy.isVerifiedManual(
                observedMode: nil, observedForceBit: nil, modeKeyConfirmedAbsent: true, forceKeyConfirmedAbsent: true
            ))
        for mode in [UInt8(2), 4, 255] {
            XCTAssertFalse(FanManualStatePolicy.isVerifiedManual(observedMode: mode, observedForceBit: true))
            XCTAssertFalse(
                FanManualStatePolicy.isVerifiedManual(
                    observedMode: mode, observedForceBit: nil, forceKeyConfirmedAbsent: true
                ))
        }
    }
}
