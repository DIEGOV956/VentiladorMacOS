import XCTest
@testable import VentiladorMacOS

final class ThermalAlertTests: XCTestCase {
    @MainActor
    func testSavedThresholdIsNormalizedBeforeSettingsReadIt() throws {
        let suiteName = "VentiladorMacOSTests.thermalAlerts.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { preferences.removePersistentDomain(forName: suiteName) }

        let missing = ThermalAlertService(preferences: preferences, notificationCenterAvailable: false)
        XCTAssertEqual(missing.threshold, 85)
        XCTAssertTrue(missing.isEnabled)
        for (saved, expected) in [
            (0.0, 65.0), (-100, 65), (64, 65), (90, 90), (500, 100),
            (.nan, 85), (.infinity, 85), (-.infinity, 85)
        ] {
            preferences.set(saved, forKey: "thermalAlertThreshold")
            let service = ThermalAlertService(preferences: preferences, notificationCenterAvailable: false)
            XCTAssertEqual(service.threshold, expected)
            XCTAssertTrue(service.threshold.isFinite)
        }
    }

    @MainActor
    func testThresholdUpdatesPersistNormalizedValues() throws {
        let suiteName = "VentiladorMacOSTests.thermalAlerts.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { preferences.removePersistentDomain(forName: suiteName) }
        let service = ThermalAlertService(preferences: preferences, notificationCenterAvailable: false)

        for (value, expected) in [
            (90.0, 90.0), (90, 90), (.nan, 85), (.infinity, 85), (-.infinity, 85), (20, 65), (200, 100)
        ] {
            service.threshold = value
            XCTAssertEqual(service.threshold, expected)
            XCTAssertEqual(preferences.double(forKey: "thermalAlertThreshold"), expected)
        }
        service.isEnabled = true
        XCTAssertTrue(preferences.bool(forKey: "thermalAlertsEnabled"))
    }

    @MainActor
    func testPreviewDoesNotReadOrWriteAlertPreferences() throws {
        let suiteName = "VentiladorMacOSTests.thermalAlerts.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { preferences.removePersistentDomain(forName: suiteName) }
        preferences.set(true, forKey: "thermalAlertsEnabled")
        preferences.set(95.0, forKey: "thermalAlertThreshold")
        let service = ThermalAlertService(previewMode: true, preferences: preferences)

        XCTAssertFalse(service.isEnabled)
        XCTAssertEqual(service.threshold, 85)
        service.isEnabled = true
        service.isEnabled = false
        service.threshold = 70
        service.requestAuthorization()
        service.evaluate(composite: 100, maximum: 110, decision: nil)

        XCTAssertTrue(preferences.bool(forKey: "thermalAlertsEnabled"))
        XCTAssertEqual(preferences.double(forKey: "thermalAlertThreshold"), 95)
        XCTAssertEqual(service.authorizationStatus, .notDetermined)
    }

    func testCooldownSurvivesThresholdOscillationAndInvalidSamples() {
        var policy = ThermalAlertPolicy()
        XCTAssertEqual(policy.notificationTemperature(composite: 90, maximum: 95, threshold: 85, now: 100), 95)
        XCTAssertNil(policy.notificationTemperature(composite: 70, maximum: 75, threshold: 85, now: 110))
        XCTAssertNil(policy.notificationTemperature(composite: 90, maximum: 95, threshold: 85, now: 120))
        XCTAssertNil(policy.notificationTemperature(composite: .nan, maximum: .infinity, threshold: 85, now: 130))
        XCTAssertNil(policy.notificationTemperature(composite: 90, maximum: 95, threshold: 85, now: 140))
        XCTAssertNil(policy.notificationTemperature(composite: 90, maximum: 95, threshold: 85, now: 699))
        XCTAssertEqual(policy.notificationTemperature(composite: 90, maximum: 95, threshold: 85, now: 700), 95)
        XCTAssertNil(policy.notificationTemperature(composite: 90, maximum: 95, threshold: 85, now: 701))
    }

    func testAlertUsesOnlyPlausibleSensorsBeforeIntegerConversion() {
        var policy = ThermalAlertPolicy()
        XCTAssertNil(policy.notificationTemperature(composite: .greatestFiniteMagnitude, maximum: .nan, threshold: 85, now: 0))
        XCTAssertNil(policy.notificationTemperature(composite: .infinity, maximum: -.infinity, threshold: 85, now: 1))
        XCTAssertEqual(policy.notificationTemperature(composite: .greatestFiniteMagnitude, maximum: 100.9, threshold: 85, now: 2), 100)
    }
}
