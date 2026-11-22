import AppKit
import SwiftUI
import XCTest
@testable import VentiladorMacOS

@MainActor
final class BackgroundControlFailureTests: XCTestCase {
    func testFailedAutomaticRequestDoesNotPresentTheHiddenDashboard() async throws {
        try await assertAutomaticRequestStaysInBackground(resetSucceeds: false)
    }

    func testSuccessfulAutomaticRequestDoesNotPresentTheHiddenDashboard() async throws {
        try await assertAutomaticRequestStaysInBackground(resetSucceeds: true)
    }

    private func assertAutomaticRequestStaysInBackground(resetSucceeds: Bool) async throws {
        let monitor = FanMonitorService(previewMode: true)
        let controller = NSHostingController(rootView: DashboardView().environmentObject(monitor))
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1080, height: 720))
        var promotedToDock = false
        let coordinator = AppWindowCoordinator(
            setRegular: { promotedToDock = promotedToDock || $0 },
            activate: { XCTFail("A background mode change must not activate the app") },
            present: { _ in XCTFail("A background mode change must not present the dashboard") }
        )
        coordinator.register(window, as: .dashboard)
        defer {
            window.close()
            withExtendedLifetime(coordinator) {}
        }
        controller.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(
            monitor.installSimulatedFanControl(
                applyState: { _, _, _ in true }, resetAll: { resetSucceeds }))

        XCTAssertTrue(monitor.activateQuickPreset(.macOSAuto))
        for _ in 0..<100 where !monitor.pendingFanControls.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(monitor.pendingFanControls.isEmpty)
        // Give the hosted SwiftUI view time to process the published error.
        try await Task.sleep(for: .milliseconds(300))
        controller.view.layoutSubtreeIfNeeded()
        coordinator.synchronizeActivationPolicy()

        XCTAssertFalse(window.isVisible, "A control error must not reveal a suppressed dashboard")
        XCTAssertNil(window.attachedSheet, "The error belongs inline, never in a modal alert")
        XCTAssertFalse(promotedToDock, "The hidden dashboard must not promote the app to the Dock")
        XCTAssertEqual(monitor.isAutomaticRecoveryPending, !resetSucceeds)
        if resetSucceeds {
            XCTAssertNil(monitor.controlErrorMessage)
        } else {
            XCTAssertNotNil(monitor.controlErrorMessage, "The failure must remain available in the menu")
            XCTAssertFalse(monitor.canControlFans, "Do not hide uncertainty about the hardware reset")
        }
    }
}
