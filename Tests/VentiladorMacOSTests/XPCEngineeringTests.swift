import XCTest
@testable import VentiladorMacOS

final class XPCEngineeringTests: XCTestCase {
    func testFailureRetiresConnectionBeforeAwaiterCanRetry() async {
        let events = XPCReplyEventLog()
        let result = await withCheckedContinuation { continuation in
            let gate = XPCReplyGate<String>(continuation)
            XCTAssertTrue(gate.finish("failure") {
                events.record("connection retired")
                // A reply arriving during teardown has already lost the gate.
                XCTAssertFalse(gate.finish("late success") {
                    events.record("unexpected cleanup")
                })
            })
            events.record("finish returned")
        }
        events.record("awaiter resumed")

        XCTAssertEqual(result, "failure")
        XCTAssertEqual(events.entries, ["connection retired", "finish returned", "awaiter resumed"])
    }

    func testSuccessfulReplyPreventsLateFailureFromRetiringConnection() async {
        let events = XPCReplyEventLog()
        let result = await withCheckedContinuation { continuation in
            let gate = XPCReplyGate<Bool>(continuation)
            XCTAssertTrue(gate.finish(true))
            XCTAssertFalse(gate.finish(false) {
                events.record("late error retired connection")
            })
            XCTAssertFalse(gate.finish(false) {
                events.record("late timeout retired connection")
            })
        }

        XCTAssertTrue(result)
        XCTAssertTrue(events.entries.isEmpty)
    }

    func testConcurrentRepliesResumeExactlyOnceAndRunCleanupOnce() async {
        let events = XPCReplyEventLog()
        let result = await withCheckedContinuation { continuation in
            let gate = XPCReplyGate<Int>(continuation)
            DispatchQueue.concurrentPerform(iterations: 128) { index in
                gate.finish(index) {
                    events.record("winner \(index)")
                }
            }
        }

        XCTAssertTrue((0..<128).contains(result))
        XCTAssertEqual(events.entries, ["winner \(result)"])
    }

    @MainActor
    func testImmediateReinstallAfterRemovalUsesFreshInstallation() async {
        let coordinator = HelperLifecycleCoordinator()
        let firstInstallationStarted = XPCEngineeringGate()
        let releaseFirstInstallation = XPCEngineeringGate()
        let removalRequested = XPCEngineeringGate()
        let operations = XPCLifecycleOperations()
        let oldGeneration = coordinator.currentGeneration
        let oldWaiter = Task {
            await coordinator.install {
                operations.installations += 1
                firstInstallationStarted.open()
                await releaseFirstInstallation.wait()
                operations.oldInstallationWasCancelled = Task.isCancelled
                return true
            }
        }
        await firstInstallationStarted.wait()

        let removeThenReinstall = Task {
            removalRequested.open()
            let removed = await coordinator.uninstall {
                operations.removals += 1
                return true
            }
            // Do not wait for the old caller to consume its cancelled result.
            let installed = await coordinator.install {
                operations.installations += 1
                return true
            }
            return (removed, installed)
        }
        await removalRequested.wait()
        XCTAssertTrue(coordinator.isRemoving)
        XCTAssertFalse(coordinator.acceptsInstallationResult(from: oldGeneration))
        releaseFirstInstallation.open()

        let (removed, installed) = await removeThenReinstall.value
        let staleResult = await oldWaiter.value
        XCTAssertTrue(removed)
        XCTAssertTrue(installed)
        XCTAssertFalse(staleResult)
        XCTAssertTrue(operations.oldInstallationWasCancelled)
        XCTAssertEqual(operations.installations, 2)
        XCTAssertEqual(operations.removals, 1)
        XCTAssertFalse(coordinator.isRemoving)
    }
}

private final class XPCReplyEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var entries: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func record(_ entry: String) {
        lock.lock()
        storage.append(entry)
        lock.unlock()
    }
}

@MainActor
private final class XPCEngineeringGate {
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
private final class XPCLifecycleOperations {
    var installations = 0
    var removals = 0
    var oldInstallationWasCancelled = false
}
