import Foundation
import XCTest
@testable import VentiladorMacOS

final class SettingsPreferenceMigrationTests: XCTestCase {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let suite = "SettingsPreferenceMigrationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    func testLegacyDualDisplayBecomesTwoIndependentlyControllableValues() {
        withDefaults { defaults in
            defaults.set(true, forKey: "menuBarDualDisplay")
            defaults.set(false, forKey: "showMenuBarTemp")
            defaults.set(false, forKey: "showMenuBarFanSpeed")

            SettingsPreferenceMigration.apply(defaults: defaults)

            XCTAssertTrue(defaults.bool(forKey: "showMenuBarTemp"))
            XCTAssertTrue(defaults.bool(forKey: "showMenuBarFanSpeed"))
            XCTAssertFalse(defaults.bool(forKey: "menuBarDualDisplay"))

            // Hiding one value must keep working after a later launch.
            defaults.set(false, forKey: "showMenuBarTemp")
            SettingsPreferenceMigration.apply(defaults: defaults)
            XCTAssertFalse(defaults.bool(forKey: "showMenuBarTemp"))
            XCTAssertTrue(defaults.bool(forKey: "showMenuBarFanSpeed"))
        }
    }

    func testSeparateMenuBarChoicesRemainUnchangedWithoutLegacyDualDisplay() {
        withDefaults { defaults in
            defaults.set(false, forKey: "showMenuBarTemp")
            defaults.set(true, forKey: "showMenuBarFanSpeed")
            SettingsPreferenceMigration.apply(defaults: defaults)
            XCTAssertFalse(defaults.bool(forKey: "showMenuBarTemp"))
            XCTAssertTrue(defaults.bool(forKey: "showMenuBarFanSpeed"))
            XCTAssertNil(defaults.object(forKey: "menuBarDualDisplay"))
        }
    }

    func testLegacyColorsKeepTheirIntentWithoutDuplicateReds() {
        XCTAssertEqual(
            Set(AppThemeColor.allCases.map(\.rawValue)),
            ["blue", "red", "pink", "yellow", "graphite", "system"])
        for (stored, expected) in [("tomato", "red"), ("burgundy", "pink"), ("pink", "pink")] {
            withDefaults { defaults in
                defaults.set(stored, forKey: "appThemeColor")
                XCTAssertEqual(AppThemeColor.resolved(storedValue: stored).rawValue, expected)
                SettingsPreferenceMigration.apply(defaults: defaults)
                XCTAssertEqual(defaults.string(forKey: "appThemeColor"), expected)
            }
        }
        XCTAssertEqual(AppThemeColor.resolved(storedValue: nil), .blue)
        XCTAssertEqual(AppThemeColor.resolved(storedValue: "unknown"), .blue)
    }

    func testMigrationNormalizesAnIneffectiveIntervalWithoutChangingControlOrLearning() {
        withDefaults { defaults in
            defaults.set(1.5, forKey: "pollingInterval")
            defaults.set("gpu", forKey: "fan_thermal_binding_0")
            defaults.set(0.3, forKey: "coolingPreference")
            defaults.set(false, forKey: "adaptiveLearningEnabled")
            defaults.set("fanless", forKey: "equipmentTypeOverride")

            SettingsPreferenceMigration.apply(defaults: defaults)
            SettingsPreferenceMigration.apply(defaults: defaults)

            XCTAssertEqual(
                defaults.double(forKey: "pollingInterval"), PollingPolicy.allowedForegroundInterval.lowerBound)
            XCTAssertEqual(defaults.string(forKey: "fan_thermal_binding_0"), "gpu")
            XCTAssertEqual(defaults.double(forKey: "coolingPreference"), 0.3)
            XCTAssertFalse(defaults.bool(forKey: "adaptiveLearningEnabled"))
            XCTAssertEqual(defaults.string(forKey: "equipmentTypeOverride"), "fanless")
            XCTAssertNil(defaults.object(forKey: "launchAtLogin"))
        }
    }

    func testPollingControlRejectsInvalidOrUnsupportedIntervals() {
        XCTAssertEqual(SettingsPreferenceMigration.normalizedPollingInterval(.nan), PollingPolicy.defaultInterval)
        XCTAssertEqual(SettingsPreferenceMigration.normalizedPollingInterval(.infinity), PollingPolicy.defaultInterval)
        XCTAssertEqual(
            SettingsPreferenceMigration.normalizedPollingInterval(1), PollingPolicy.allowedForegroundInterval.lowerBound
        )
        XCTAssertEqual(
            SettingsPreferenceMigration.normalizedPollingInterval(99),
            PollingPolicy.allowedForegroundInterval.upperBound)
        XCTAssertEqual(SettingsPreferenceMigration.normalizedPollingInterval(4.5), 4.5)
    }
}
