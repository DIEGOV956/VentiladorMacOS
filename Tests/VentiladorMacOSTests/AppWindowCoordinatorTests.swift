import AppKit
import XCTest
@testable import VentiladorMacOS

final class AppWindowCoordinatorTests: XCTestCase {
    @MainActor
    func testImplicitReopenKeepsSuppressedWindowsHiddenWithoutActivatingApp() {
        let effects = WindowEffects()
        let coordinator = makeCoordinator(effects)
        let dashboard = SimulatedUserWindow()
        let report = SimulatedUserWindow()
        coordinator.register(dashboard, as: .dashboard)
        coordinator.register(report, as: .learningReport)

        XCTAssertFalse(coordinator.handleApplicationReopen())

        XCTAssertEqual(effects.regularChanges, [false])
        XCTAssertTrue(effects.presentedWindows.isEmpty)
        XCTAssertEqual(effects.activationCount, 0)
    }

    @MainActor
    func testImplicitReopenPreservesVisibleSettingsWithoutSelectingDashboard() {
        let effects = WindowEffects()
        let coordinator = makeCoordinator(effects)
        let settings = SimulatedUserWindow()
        let dashboard = SimulatedUserWindow()
        settings.simulatedVisible = true
        coordinator.register(settings, as: .settings)
        coordinator.register(dashboard, as: .dashboard)

        XCTAssertFalse(coordinator.handleApplicationReopen())

        XCTAssertEqual(effects.regularChanges, [true])
        XCTAssertTrue(effects.presentedWindows.isEmpty)
        XCTAssertEqual(effects.activationCount, 0)
    }

    @MainActor
    func testExplicitDashboardRequestStillWorksAfterSilentReopen() {
        let effects = WindowEffects()
        let coordinator = makeCoordinator(effects)
        let dashboard = SimulatedUserWindow()
        coordinator.register(dashboard, as: .dashboard)
        XCTAssertFalse(coordinator.handleApplicationReopen())

        coordinator.open(.dashboard) { XCTFail("The registered dashboard should be reused") }

        XCTAssertEqual(effects.presentedWindows, [ObjectIdentifier(dashboard)])
        XCTAssertEqual(effects.activationCount, 1)
        XCTAssertEqual(effects.regularChanges.last, true)
    }

    @MainActor
    func testSettingsRequestPromotesAccessoryAppAndWaitsForItsOwnRegistration() {
        let effects = WindowEffects()
        let coordinator = makeCoordinator(effects)
        defer { withExtendedLifetime(coordinator) {} }
        let dashboard = SimulatedUserWindow()
        let settings = SimulatedUserWindow()
        var sceneOpenCount = 0

        coordinator.open(.settings) { sceneOpenCount += 1 }

        XCTAssertEqual(sceneOpenCount, 1)
        XCTAssertEqual(effects.regularChanges.last, true)
        XCTAssertEqual(effects.activationCount, 1)
        XCTAssertTrue(effects.presentedWindows.isEmpty)

        // A suppressed dashboard can register first without stealing the focus
        // or cancelling the request for a not-yet-created Settings window.
        coordinator.register(dashboard, as: .dashboard)
        coordinator.synchronizeActivationPolicy()
        XCTAssertTrue(effects.presentedWindows.isEmpty)
        XCTAssertEqual(effects.regularChanges.last, true)

        coordinator.register(settings, as: .settings)

        XCTAssertEqual(effects.presentedWindows, [ObjectIdentifier(settings)])
        XCTAssertEqual(effects.activationCount, 2)
        XCTAssertEqual(effects.regularChanges.last, true)
    }

    @MainActor
    func testOpeningKnownWindowOnlyPresentsRequestedDestination() {
        let effects = WindowEffects()
        let coordinator = makeCoordinator(effects)
        defer { withExtendedLifetime(coordinator) {} }
        let dashboard = SimulatedUserWindow()
        let settings = SimulatedUserWindow()
        dashboard.simulatedVisible = true
        settings.simulatedVisible = true
        coordinator.register(dashboard, as: .dashboard)
        coordinator.register(settings, as: .settings)
        var sceneOpenCount = 0

        coordinator.open(.settings) { sceneOpenCount += 1 }

        XCTAssertEqual(sceneOpenCount, 0)
        XCTAssertEqual(effects.presentedWindows, [ObjectIdentifier(settings)])
        XCTAssertEqual(effects.activationCount, 1)

        coordinator.open(.dashboard) { sceneOpenCount += 1 }

        XCTAssertEqual(sceneOpenCount, 0)
        XCTAssertEqual(effects.presentedWindows, [ObjectIdentifier(settings), ObjectIdentifier(dashboard)])
        XCTAssertEqual(effects.activationCount, 2)
    }

    @MainActor
    func testClosingDashboardPreservesRegularPolicyWhileSettingsRemainsVisible() {
        let effects = WindowEffects()
        let coordinator = makeCoordinator(effects)
        defer { withExtendedLifetime(coordinator) {} }
        let dashboard = SimulatedUserWindow()
        let settings = SimulatedUserWindow()
        dashboard.simulatedVisible = true
        settings.simulatedVisible = true
        coordinator.register(dashboard, as: .dashboard)
        coordinator.register(settings, as: .settings)

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: dashboard)

        XCTAssertEqual(effects.regularChanges, [true])
        XCTAssertTrue(effects.presentedWindows.isEmpty)
        coordinator.open(.settings) { XCTFail("The existing Settings window should be reused") }
        XCTAssertEqual(effects.presentedWindows, [ObjectIdentifier(settings)])
    }

    @MainActor
    func testClosingLastUserWindowRestoresAccessoryPolicyBeforeVisibilityChanges() {
        let effects = WindowEffects()
        let coordinator = makeCoordinator(effects)
        defer { withExtendedLifetime(coordinator) {} }
        let settings = SimulatedUserWindow()
        settings.simulatedVisible = true
        coordinator.register(settings, as: .settings)

        // willClose can arrive while isVisible is still true. The closed
        // registration must be excluded when counting remaining windows.
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: settings)

        XCTAssertEqual(effects.regularChanges, [false])
        XCTAssertEqual(effects.activationCount, 0)
        XCTAssertTrue(effects.presentedWindows.isEmpty)
    }

    @MainActor
    func testReopeningClosedWindowRequestsSceneAgainAndFocusesNewInstance() {
        let effects = WindowEffects()
        let coordinator = makeCoordinator(effects)
        defer { withExtendedLifetime(coordinator) {} }
        let oldSettings = SimulatedUserWindow()
        coordinator.register(oldSettings, as: .settings)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: oldSettings)
        var sceneOpenCount = 0

        coordinator.open(.settings) { sceneOpenCount += 1 }

        XCTAssertEqual(sceneOpenCount, 1)
        XCTAssertTrue(effects.presentedWindows.isEmpty,
                      "A retained, closed NSWindow must first be reopened through its scene")

        let replacementSettings = SimulatedUserWindow()
        coordinator.register(replacementSettings, as: .settings)

        XCTAssertEqual(effects.presentedWindows, [ObjectIdentifier(replacementSettings)])
        XCTAssertEqual(effects.regularChanges.last, true)
    }

    @MainActor
    func testSwiftUICanReuseClosedSettingsWindowWithoutRegisteringItsViewAgain() {
        let effects = WindowEffects()
        let coordinator = makeCoordinator(effects)
        defer { withExtendedLifetime(coordinator) {} }
        let settings = SimulatedUserWindow()
        settings.simulatedVisible = true
        coordinator.register(settings, as: .settings)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: settings)
        XCTAssertEqual(effects.regularChanges.last, false)
        settings.simulatedVisible = false
        var sceneOpenCount = 0

        // SwiftUI can retain both NSWindow and its hosting view. In that case
        // reopening triggers didBecomeKey without a second registration.
        coordinator.open(.settings) {
            sceneOpenCount += 1
            settings.simulatedVisible = true
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: settings)
        }

        XCTAssertEqual(sceneOpenCount, 1)
        XCTAssertEqual(effects.regularChanges.last, true)
        XCTAssertEqual(effects.activationCount, 1)
        XCTAssertTrue(effects.presentedWindows.isEmpty,
                      "The scene has already presented the reused Settings window")

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: settings)
        coordinator.synchronizeActivationPolicy()

        XCTAssertEqual(Array(effects.regularChanges.suffix(2)), [false, false],
                       "Reusing a closed window must clear the pending request before its next close")
    }

    @MainActor
    func testMinimizedUserWindowKeepsRegularPolicyAndCanBeRequestedAgain() {
        let effects = WindowEffects()
        let coordinator = makeCoordinator(effects)
        defer { withExtendedLifetime(coordinator) {} }
        let settings = SimulatedUserWindow()
        settings.simulatedMiniaturized = true
        coordinator.register(settings, as: .settings)

        coordinator.synchronizeActivationPolicy()

        XCTAssertEqual(effects.regularChanges, [true])
        coordinator.open(.settings) { XCTFail("A minimized window should be restored, not recreated") }
        XCTAssertEqual(effects.presentedWindows, [ObjectIdentifier(settings)])
    }

    @MainActor
    func testOnlyRegisteredUserWindowsAffectActivationFromNotifications() {
        let effects = WindowEffects()
        let coordinator = makeCoordinator(effects)
        defer { withExtendedLifetime(coordinator) {} }
        let settings = SimulatedUserWindow()
        let untrackedWindow = SimulatedUserWindow()
        coordinator.register(settings, as: .settings)

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: untrackedWindow)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: untrackedWindow)
        XCTAssertTrue(effects.regularChanges.isEmpty)

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: settings)
        XCTAssertEqual(effects.regularChanges, [true])
    }

    @MainActor
    private func makeCoordinator(_ effects: WindowEffects) -> AppWindowCoordinator {
        AppWindowCoordinator(
            setRegular: { effects.regularChanges.append($0) },
            activate: { effects.activationCount += 1 },
            present: { effects.presentedWindows.append(ObjectIdentifier($0)) }
        )
    }
}

@MainActor
private final class WindowEffects {
    var regularChanges: [Bool] = []
    var activationCount = 0
    var presentedWindows: [ObjectIdentifier] = []
}

/// No real window is ordered on screen or minimized during these lifecycle
/// tests, and injected effects never change NSApplication's activation policy.
@MainActor
private final class SimulatedUserWindow: NSWindow {
    var simulatedVisible = false
    var simulatedMiniaturized = false

    override var isVisible: Bool { simulatedVisible }
    override var isMiniaturized: Bool { simulatedMiniaturized }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 160, height: 100),
                   styleMask: [.titled], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
    }
}
