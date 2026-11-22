import XCTest
import UserNotifications
@testable import VentiladorMacOS

@MainActor
final class ThermalNotificationDeliveryTests: XCTestCase {
    @MainActor
    private final class DeliveryState {
        var now: TimeInterval = 100
        var authorization: UNAuthorizationStatus = .denied
        var attempts = 0
        var failures = 0
        var pendingDelivery: CheckedContinuation<Void, Never>?
        var holdsDelivery = false
        var statusRequests = 0
        var holdsFirstStatus = false
        var pendingStatus: CheckedContinuation<UNAuthorizationStatus, Never>?

        var client: ThermalAlertNotificationClient {
            ThermalAlertNotificationClient(
                authorizationStatus: {
                    self.statusRequests += 1
                    if self.holdsFirstStatus && self.statusRequests == 1 {
                        return await withCheckedContinuation { self.pendingStatus = $0 }
                    }
                    return self.authorization
                },
                requestAuthorization: { self.authorization = .authorized },
                deliver: { _ in
                    self.attempts += 1
                    if self.holdsDelivery {
                        await withCheckedContinuation { self.pendingDelivery = $0 }
                    }
                    if self.failures > 0 {
                        self.failures -= 1
                        throw POSIXError(.EIO)
                    }
                }
            )
        }
    }

    func testDeniedPermissionDoesNotConsumeTheFirstAuthorizedAlert() async throws {
        try await withService { service, state in
            await self.waitForAuthorization(service, expected: .denied)
            service.evaluate(composite: 90, maximum: 95, decision: nil)
            await service.waitForPendingDelivery()
            XCTAssertEqual(state.attempts, 0)
            service.requestAuthorization()
            await self.waitForAuthorization(service, expected: .authorized)
            service.evaluate(composite: 90, maximum: 95, decision: nil)
            await service.waitForPendingDelivery()
            XCTAssertEqual(state.attempts, 1)
        }
    }

    func testFailureRetriesAfterThirtySecondsAndSuccessStartsTheFullCooldown() async throws {
        try await withService { service, state in
            state.authorization = .authorized
            service.refreshAuthorizationStatus()
            await self.waitForAuthorization(service, expected: .authorized)
            state.failures = 1
            service.evaluate(composite: 90, maximum: 95, decision: nil)
            await service.waitForPendingDelivery()
            XCTAssertEqual(state.attempts, 1)
            state.now = 129
            service.evaluate(composite: 90, maximum: 95, decision: nil)
            XCTAssertEqual(state.attempts, 1)
            state.now = 130
            service.evaluate(composite: 90, maximum: 95, decision: nil)
            await service.waitForPendingDelivery()
            XCTAssertEqual(state.attempts, 2)
            state.now = 729
            service.evaluate(composite: 90, maximum: 95, decision: nil)
            await service.waitForPendingDelivery()
            XCTAssertEqual(state.attempts, 2)
            state.now = 730
            service.evaluate(composite: 90, maximum: 95, decision: nil)
            await service.waitForPendingDelivery()
            XCTAssertEqual(state.attempts, 3)
        }
    }

    func testOverlappingEvaluationsCannotDeliverDuplicateAlerts() async throws {
        try await withService { service, state in
            state.authorization = .authorized
            service.refreshAuthorizationStatus()
            await self.waitForAuthorization(service, expected: .authorized)
            state.holdsDelivery = true
            service.evaluate(composite: 90, maximum: 95, decision: nil)
            service.evaluate(composite: 90, maximum: 96, decision: nil)
            for _ in 0..<100 {
                if state.pendingDelivery != nil { break }
                await Task.yield()
            }
            XCTAssertEqual(state.attempts, 1)
            let release = state.pendingDelivery
            state.pendingDelivery = nil
            release?.resume()
            await service.waitForPendingDelivery()
        }
    }

    func testLatePermissionReplyCannotReplaceNewAuthorization() async throws {
        let suite = "ThermalNotificationDeliveryTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let state = DeliveryState()
        state.holdsFirstStatus = true
        let service = ThermalAlertService(preferences: preferences, notificationCenterAvailable: true,
            notificationClient: state.client, monotonicTime: { state.now })
        for _ in 0..<100 {
            if state.pendingStatus != nil { break }
            await Task.yield()
        }
        XCTAssertNotNil(state.pendingStatus)
        state.authorization = .authorized
        service.refreshAuthorizationStatus()
        await waitForAuthorization(service, expected: .authorized)
        state.pendingStatus?.resume(returning: .denied)
        state.pendingStatus = nil
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(service.authorizationStatus, .authorized)
        service.evaluate(composite: 90, maximum: 95, decision: nil)
        await service.waitForPendingDelivery()
        XCTAssertEqual(state.attempts, 1)
    }

    private func waitForAuthorization(_ service: ThermalAlertService, expected: UNAuthorizationStatus) async {
        for _ in 0..<100 {
            if service.authorizationStatus == expected { return }
            await Task.yield()
        }
        XCTFail("Authorization status did not refresh")
    }

    private func withService(_ operation: (ThermalAlertService, DeliveryState) async throws -> Void) async throws {
        let suite = "ThermalNotificationDeliveryTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let state = DeliveryState()
        let service = ThermalAlertService(preferences: preferences, notificationCenterAvailable: true,
            notificationClient: state.client, monotonicTime: { state.now })
        try await operation(service, state)
    }
}
