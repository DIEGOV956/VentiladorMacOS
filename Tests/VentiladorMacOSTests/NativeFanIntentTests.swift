import AppIntents
import Foundation
import XCTest
import VentiladorAutomationCore
@testable import VentiladorMacOS

final class NativeFanIntentTests: XCTestCase {
    func testNativeModeRequestsUseTheMainAppWithoutForegroundPresentation() {
        XCTAssertEqual(SetNativeFanModeIntent.supportedModes, .background)
        XCTAssertEqual(SetNativeFanModeIntent.allowedExecutionTargets, .main)
        XCTAssertEqual(SetFanAutomationIntent.supportedModes, .background)
        XCTAssertEqual(ActivateProfileIntent.supportedModes, .background)
        XCTAssertEqual(ActivateCoolingProfileEntityIntent.supportedModes, .background)
        XCTAssertEqual(
            OpenCoolingProfileIntent.supportedModes, .foreground,
            "Opening a profile is an explicit navigation action")
    }

    func testNativeExecutionContextRejectsTheWidgetAndUnknownProcesses() {
        XCTAssertTrue(NativeFanRequestStore.isMainApplication(bundleIdentifier: "com.teamstat.VentiladorMacOS"))
        for identifier in [nil, "com.teamstat.VentiladorMacOS.widgets", "com.example.Unrelated"] {
            XCTAssertFalse(NativeFanRequestStore.isMainApplication(bundleIdentifier: identifier))
        }
    }

    func testNativeRequestsReplacePendingProfilesAndRetainAValidExpiry() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for mode in [NativeFanMode.automatic, .intelligent] {
            defaults.set(UUID().uuidString, forKey: FanAutomationBridge.pendingProfileIDKey)
            let center = NotificationCenter()
            let delivery = expectation(description: "Request committed before delivery")
            let token = center.addObserver(
                forName: NativeFanRequestStore.didEnqueueNotification, object: nil, queue: nil
            ) { _ in
                // Reopen the isolated suite inside the Sendable callback.
                // UserDefaults itself must not cross the callback boundary.
                let committed = UserDefaults(suiteName: suite)
                XCTAssertNil(committed?.object(forKey: FanAutomationBridge.pendingProfileIDKey))
                XCTAssertEqual(committed?.string(forKey: FanAutomationBridge.pendingActionKey), mode.rawValue)
                XCTAssertEqual(committed?.object(forKey: FanAutomationBridge.pendingIssuedAtKey) as? Date, now)
                delivery.fulfill()
            }

            NativeFanRequestStore.enqueue(mode: mode, defaults: defaults, now: now, notificationCenter: center)

            wait(for: [delivery], timeout: 1)
            center.removeObserver(token)
            XCTAssertNil(defaults.object(forKey: FanAutomationBridge.pendingProfileIDKey))
            XCTAssertEqual(defaults.string(forKey: FanAutomationBridge.pendingActionKey), mode.rawValue)
            XCTAssertEqual(defaults.object(forKey: FanAutomationBridge.pendingIssuedAtKey) as? Date, now)
            XCTAssertFalse(FanAutomationBridge.discardExpiredRequest(defaults: defaults, now: now))
            XCTAssertTrue(
                FanAutomationBridge.discardExpiredRequest(defaults: defaults, now: now.addingTimeInterval(61)))
        }
    }

    func testURLReviewRemainsSeparateFromNativeDirectRequests() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let request = AutomationCommand(action: .automatic, now: now)

        XCTAssertNotNil(FanAutomationBridge.reviewRequest(url: request.url, defaults: defaults, now: now))

        XCTAssertNil(defaults.object(forKey: FanAutomationBridge.pendingActionKey))
        XCTAssertNil(defaults.object(forKey: FanAutomationBridge.pendingIssuedAtKey))
    }
}
