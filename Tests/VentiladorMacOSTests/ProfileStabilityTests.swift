import XCTest
@testable import VentiladorMacOS

final class ProfileStabilityTests: XCTestCase {
    @MainActor
    func testCustomCurveRemainsSelectedAndAvailableAfterRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "ProfileStabilityTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        let store = CoolingProfileStore(storageDirectory: directory, preferences: preferences)
        let custom = try XCTUnwrap(store.addLinearTwoPointProfile(name: "Curva de trabajo", source: .composite, minTemp: 48, maxTemp: 83))
        XCTAssertTrue(store.adaptiveProfiles.contains { $0.id == custom.id })
        await store.flushPendingSave()

        let restarted = CoolingProfileStore(storageDirectory: directory, preferences: preferences)
        XCTAssertEqual(restarted.selectedProfileID, custom.id)
        XCTAssertTrue(restarted.adaptiveProfiles.contains { $0.id == custom.id })
        XCTAssertEqual(restarted.selectedProfile?.rules, custom.rules)
        XCTAssertEqual(restarted.targetFraction(sensors: [], compositeTemperature: 83), 1)
        await restarted.flushPendingSave()
    }

    @MainActor
    func testTwoPointCurveRejectsNonfiniteAndOutOfBoundsTemperaturesWithoutCrashing() throws {
        let store = CoolingProfileStore(persistenceEnabled: false)
        for (minimum, maximum) in [
            (Double.nan, Double.infinity), (-Double.infinity, Double.nan),
            (Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude),
            (25, 110), (95, 25)
        ] {
            let curve = try XCTUnwrap(store.addLinearTwoPointProfile(name: "", minTemp: minimum, maxTemp: maximum))
            let points = try XCTUnwrap(curve.rules.first?.curve)
            XCTAssertEqual(points.count, 2)
            XCTAssertTrue(points.allSatisfy { $0.temperature.isFinite && (25...105).contains($0.temperature) })
            XCTAssertGreaterThanOrEqual(points[1].temperature - points[0].temperature, 5)
            XCTAssertEqual(points[0].fanFraction, 0)
            XCTAssertEqual(points[1].fanFraction, 1)
        }
    }

    @MainActor
    func testNonPersistentStoreDoesNotInheritPowerAutomationPreferences() throws {
        let suite = "ProfileStabilityTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let customID = UUID()
        preferences.set(true, forKey: "autoPowerSwitchEnabled")
        preferences.set(customID.uuidString, forKey: "acProfileID")
        let store = CoolingProfileStore(persistenceEnabled: false, preferences: preferences)

        XCTAssertFalse(store.autoPowerSwitchEnabled)
        XCTAssertNotEqual(store.acProfileID, customID)
        XCTAssertNil(store.applyPowerSourceProfile(isOnBattery: false))
        XCTAssertTrue(preferences.bool(forKey: "autoPowerSwitchEnabled"))
    }

    @MainActor
    func testProfileEditsRefreshObserversWithoutWaitingForTelemetry() {
        let monitor = FanMonitorService(previewMode: true)
        var publications = 0
        let subscription = monitor.objectWillChange.sink { publications += 1 }
        monitor.profileStore.autoPowerSwitchEnabled = true
        XCTAssertGreaterThan(publications, 0)
        withExtendedLifetime(subscription) {}
    }
}
