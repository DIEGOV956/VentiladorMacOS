import XCTest
@testable import VentiladorMacOS

final class FanControlLifecycleTests: XCTestCase {
    func testScreenSleepInvalidatesRepliesEvenAfterFastWake() {
        var session = FanControlLifecycle()
        let pendingWrite = session.generation
        XCTAssertTrue(session.acceptsCompletion(from: pendingWrite))

        session.setScreenAsleep(true)
        XCTAssertFalse(session.allowsActiveControl)
        XCTAssertFalse(session.acceptsCompletion(from: pendingWrite))
        session.setScreenAsleep(false)
        XCTAssertTrue(session.allowsActiveControl)
        XCTAssertFalse(session.acceptsCompletion(from: pendingWrite))
        XCTAssertTrue(session.acceptsCompletion(from: session.generation))
    }

    func testScreenWakeCannotEnableControlWhileSystemStillSleeping() {
        var session = FanControlLifecycle()
        session.setScreenAsleep(true)
        session.setSystemSleeping(true)
        session.setScreenAsleep(false)
        XCTAssertFalse(session.allowsActiveControl)
        XCTAssertFalse(session.acceptsCompletion(from: session.generation))
        session.setSystemSleeping(false)
        XCTAssertTrue(session.allowsActiveControl)
    }

    func testSafetyHandoffRejectsAnEarlierWriteWithoutChangingSleepState() {
        var session = FanControlLifecycle()
        let pendingWrite = session.generation
        session.invalidate()
        XCTAssertTrue(session.allowsActiveControl)
        XCTAssertFalse(session.acceptsCompletion(from: pendingWrite))
        XCTAssertTrue(session.acceptsCompletion(from: session.generation))
    }

    @MainActor
    func testNonFiniteManualTargetCannotCorruptPreviewFanState() {
        let monitor = FanMonitorService(previewMode: true)
        let fan = monitor.fans[0]
        for target in [Double.nan, .infinity, -.infinity] {
            monitor.setFanTargetRPM(fan.id, rpm: target)
            XCTAssertEqual(monitor.fans[0].mode, fan.mode)
            XCTAssertEqual(monitor.fans[0].targetRPM, fan.targetRPM)
            XCTAssertEqual(monitor.fans[0].actualRPM, fan.actualRPM)
        }
    }
}
