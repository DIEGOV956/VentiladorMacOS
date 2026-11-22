import XCTest
@testable import VentiladorMacOS

@MainActor
final class HelperLifecycleTests: XCTestCase {
    func testConcurrentInstallationsShareOneRegistrationAndNotification() async {
        let coordinator = HelperLifecycleCoordinator()
        let helper = SuspendedHelperLifecycle()
        let first = Task { await coordinator.install { await helper.install() } }
        await helper.installationStarted.wait()
        let secondEntered = LifecycleTestGate()
        let second = Task {
            secondEntered.open()
            return await coordinator.install { await helper.install() }
        }
        await secondEntered.wait()

        XCTAssertEqual(helper.registrationCount, 1)
        helper.continueInstallation.open()
        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertTrue(firstResult)
        XCTAssertTrue(secondResult)
        XCTAssertEqual(helper.registrationCount, 1)
        XCTAssertEqual(helper.retryRegistrationCount, 1)
        XCTAssertEqual(helper.installedNotificationCount, 1)
    }

    func testRemovalWaitsForCancelledInstallationAndPreventsReregistration() async {
        let coordinator = HelperLifecycleCoordinator()
        let helper = SuspendedHelperLifecycle()
        let installationGeneration = coordinator.currentGeneration
        let install = Task { await coordinator.install { await helper.install() } }
        await helper.installationStarted.wait()
        let removalEntered = LifecycleTestGate()
        let removal = Task {
            removalEntered.open()
            return await coordinator.uninstall { await helper.remove() }
        }
        await removalEntered.wait()

        XCTAssertTrue(coordinator.isRemoving)
        XCTAssertEqual(helper.removalCount, 0, "Unregister must wait for the in-flight installation")
        let overlappingInstall = await coordinator.install { await helper.install() }
        XCTAssertFalse(overlappingInstall)
        XCTAssertEqual(helper.registrationCount, 1)

        helper.continueInstallation.open()
        let installed = await install.value
        let removed = await removal.value
        XCTAssertFalse(installed)
        XCTAssertTrue(removed)
        XCTAssertEqual(helper.cancelledInstallationCount, 1)
        XCTAssertEqual(helper.retryRegistrationCount, 0)
        XCTAssertEqual(helper.installedNotificationCount, 0)
        XCTAssertEqual(helper.removalCount, 1)
        XCTAssertFalse(coordinator.isRemoving)
        XCTAssertFalse(coordinator.acceptsInstallationResult(from: installationGeneration))

        let newInstallation = await coordinator.install { await helper.install() }
        XCTAssertTrue(newInstallation, "An explicit installation after removal must still work")
        XCTAssertEqual(helper.registrationCount, 2)
    }

    func testConcurrentRemovalsShareOneUnregisterAndBlockInstallation() async {
        let coordinator = HelperLifecycleCoordinator()
        let helper = SuspendedHelperLifecycle()
        helper.suspendRemoval = true
        let first = Task { await coordinator.uninstall { await helper.remove() } }
        await helper.removalStarted.wait()
        let secondEntered = LifecycleTestGate()
        let second = Task {
            secondEntered.open()
            return await coordinator.uninstall { await helper.remove() }
        }
        await secondEntered.wait()

        let installed = await coordinator.install { await helper.install() }
        XCTAssertFalse(installed)
        XCTAssertEqual(helper.registrationCount, 0)
        XCTAssertEqual(helper.removalCount, 1)
        helper.continueRemoval.open()
        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertTrue(firstResult)
        XCTAssertTrue(secondResult)
        XCTAssertFalse(coordinator.isRemoving)
        XCTAssertEqual(helper.removalCount, 1)
    }

    func testCancellationOfOneWaiterDoesNotCancelSharedInstallation() async {
        let coordinator = HelperLifecycleCoordinator()
        let helper = SuspendedHelperLifecycle()
        let first = Task { await coordinator.install { await helper.install() } }
        await helper.installationStarted.wait()
        let secondEntered = LifecycleTestGate()
        let second = Task {
            secondEntered.open()
            return await coordinator.install { await helper.install() }
        }
        await secondEntered.wait()
        first.cancel()
        helper.continueInstallation.open()

        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertFalse(firstResult)
        XCTAssertTrue(secondResult)
        XCTAssertEqual(helper.cancelledInstallationCount, 0)
        XCTAssertEqual(helper.installedNotificationCount, 1)
    }

    func testPrecancelledRequestsDoNotMutateServiceManagement() async {
        let coordinator = HelperLifecycleCoordinator()
        let helper = SuspendedHelperLifecycle()
        let install = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await coordinator.install { await helper.install() }
        }
        let removal = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await coordinator.uninstall { await helper.remove() }
        }
        let installed = await install.value
        let removed = await removal.value
        XCTAssertFalse(installed)
        XCTAssertFalse(removed)
        XCTAssertEqual(helper.registrationCount, 0)
        XCTAssertEqual(helper.removalCount, 0)
    }
}

@MainActor
private final class LifecycleTestGate {
    private var isOpen = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class SuspendedHelperLifecycle {
    let installationStarted = LifecycleTestGate()
    let continueInstallation = LifecycleTestGate()
    let removalStarted = LifecycleTestGate()
    let continueRemoval = LifecycleTestGate()
    var suspendRemoval = false
    private(set) var registrationCount = 0
    private(set) var retryRegistrationCount = 0
    private(set) var installedNotificationCount = 0
    private(set) var cancelledInstallationCount = 0
    private(set) var removalCount = 0

    func install() async -> Bool {
        do {
            try Task.checkCancellation()
            registrationCount += 1
            installationStarted.open()
            await continueInstallation.wait()
            // Model the real reconnect path: no retry or installed callback
            // may run when removal cancelled its pending XPC response.
            try Task.checkCancellation()
            retryRegistrationCount += 1
            installedNotificationCount += 1
            return true
        } catch {
            cancelledInstallationCount += 1
            return false
        }
    }

    func remove() async -> Bool {
        do {
            try Task.checkCancellation()
            removalCount += 1
            removalStarted.open()
            if suspendRemoval {
                await continueRemoval.wait()
                try Task.checkCancellation()
            }
            return true
        } catch {
            return false
        }
    }
}
