import Foundation
import XCTest
@testable import VentiladorMacOS

final class MacMaintenanceTests: XCTestCase {
    @MainActor
    func testEnergyAndThermalConditionsDeferWithoutExecutingWork() async {
        for conditions in [
            MacMaintenanceConditions(isLowPowerModeEnabled: true),
            MacMaintenanceConditions(thermalState: .serious),
            MacMaintenanceConditions(thermalState: .critical),
            MacMaintenanceConditions(isSuspended: true),
        ] {
            let scheduler = Scheduler()
            var operations = 0
            let coordinator = MacMaintenanceCoordinator(scheduler: scheduler, conditions: { conditions }) {
                operations += 1
                return true
            }
            coordinator.start()
            let done = expectation(description: "Deferred completion")
            scheduler.fire { result in
                XCTAssertEqual(result, .deferred)
                done.fulfill()
            }
            await fulfillment(of: [done], timeout: 2)
            XCTAssertEqual(operations, 0)
            coordinator.stop()
        }
    }

    @MainActor
    func testSystemDeferralIsRespectedEvenWithNominalAppConditions() async {
        let scheduler = Scheduler()
        scheduler.shouldDefer = true
        var operations = 0
        let coordinator = MacMaintenanceCoordinator(scheduler: scheduler, conditions: { .init() }) {
            operations += 1
            return true
        }
        coordinator.start()
        let done = expectation(description: "System deferral")
        scheduler.fire { result in
            XCTAssertEqual(result, .deferred)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(operations, 0)
        coordinator.stop()
    }

    @MainActor
    func testOnlyOneMaintenanceOperationCanRunAtATime() async {
        let scheduler = Scheduler()
        let started = expectation(description: "First operation started")
        let firstDone = expectation(description: "First operation completed")
        let secondDone = expectation(description: "Overlapping invocation deferred")
        var continuation: CheckedContinuation<Bool, Never>?
        var operations = 0
        let coordinator = MacMaintenanceCoordinator(scheduler: scheduler, conditions: { .init() }) {
            operations += 1
            started.fulfill()
            return await withCheckedContinuation { continuation = $0 }
        }
        coordinator.start()
        scheduler.fire { result in
            XCTAssertEqual(result, .finished)
            firstDone.fulfill()
        }
        await fulfillment(of: [started], timeout: 2)
        scheduler.fire { result in
            XCTAssertEqual(result, .deferred)
            secondDone.fulfill()
        }
        await fulfillment(of: [secondDone], timeout: 2)
        continuation?.resume(returning: true)
        await fulfillment(of: [firstDone], timeout: 2)
        XCTAssertEqual(operations, 1)
        coordinator.stop()
    }

    @MainActor
    func testStoppingDefersInFlightCompletionAndInvalidatesSchedule() async {
        let scheduler = Scheduler()
        let started = expectation(description: "Started")
        let done = expectation(description: "Cancelled completion")
        var continuation: CheckedContinuation<Bool, Never>?
        let coordinator = MacMaintenanceCoordinator(scheduler: scheduler, conditions: { .init() }) {
            started.fulfill()
            return await withCheckedContinuation { continuation = $0 }
        }
        coordinator.start()
        coordinator.start()
        XCTAssertEqual(scheduler.handlers.count, 1)
        scheduler.fire { result in
            XCTAssertEqual(result, .deferred)
            done.fulfill()
        }
        await fulfillment(of: [started], timeout: 2)
        coordinator.stop()
        coordinator.stop()
        continuation?.resume(returning: true)
        await fulfillment(of: [done], timeout: 2)
        XCTAssertFalse(coordinator.isScheduled)
        XCTAssertEqual(scheduler.invalidations, 1)
    }

    @MainActor
    func testRestartRejectsDeliveryFromAnInvalidatedSchedule() async {
        let scheduler = Scheduler()
        var operations = 0
        let coordinator = MacMaintenanceCoordinator(scheduler: scheduler, conditions: { .init() }) {
            operations += 1
            return true
        }
        coordinator.start()
        coordinator.stop()
        coordinator.start()
        let oldDone = expectation(description: "Obsolete schedule")
        scheduler.fire(index: 0) { result in
            XCTAssertEqual(result, .finished)
            oldDone.fulfill()
        }
        await fulfillment(of: [oldDone], timeout: 2)
        XCTAssertEqual(operations, 0)
        let newDone = expectation(description: "Current schedule")
        scheduler.fire(index: 1) { result in
            XCTAssertEqual(result, .finished)
            newDone.fulfill()
        }
        await fulfillment(of: [newDone], timeout: 2)
        XCTAssertEqual(operations, 1)
        coordinator.stop()
    }

    @MainActor
    private final class Scheduler: MacMaintenanceScheduling {
        typealias Completion = @Sendable (NSBackgroundActivityScheduler.Result) -> Void
        var shouldDefer = false
        var handlers: [@Sendable (@escaping Completion) -> Void] = []
        var invalidations = 0
        func schedule(_ handler: @escaping @Sendable (@escaping Completion) -> Void) { handlers.append(handler) }
        func invalidate() { invalidations += 1 }
        func fire(index: Int = 0, completion: @escaping Completion) { handlers[index](completion) }
    }
}
