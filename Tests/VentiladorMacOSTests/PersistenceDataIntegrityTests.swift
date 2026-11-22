import XCTest
@testable import VentiladorMacOS

final class PersistenceDataIntegrityTests: XCTestCase {
    @MainActor
    func testAmbiguousProfileIdentitiesRecoverTheHealthyBackup() async throws {
        let point = ThermalCurvePoint(temperature: 60, fanFraction: 0.5)
        let rule = SensorFanRule(name: "CPU", source: .composite, curve: [point])
        let valid = FanControlProfile(name: "Recuperable", rules: [rule])
        var duplicateRules = valid
        duplicateRules.rules = [rule, rule]
        var duplicatePoints = valid
        duplicatePoints.rules[0].curve = [point, point]

        for malformed in [[valid, valid], [duplicateRules], [duplicatePoints]] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let target = fixture.directory.appendingPathComponent("fan_profiles.json")
            let backup = target.appendingPathExtension("backup")
            try JSONEncoder().encode([valid]).write(to: backup)
            try JSONEncoder().encode(malformed).write(to: target)
            fixture.preferences.set(valid.id.uuidString, forKey: "selectedFanProfileID")

            let store = CoolingProfileStore(storageDirectory: fixture.directory, preferences: fixture.preferences)

            XCTAssertEqual(store.selectedProfile, valid)
            XCTAssertEqual(store.profiles.filter { $0.id == valid.id }.count, 1)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
                .contains { $0.hasPrefix("fan_profiles.corrupt-") })
            await store.flushPendingSave()
            let restarted = CoolingProfileStore(storageDirectory: fixture.directory, preferences: fixture.preferences)
            XCTAssertEqual(restarted.selectedProfile, valid)
            await restarted.flushPendingSave()
        }
    }

    func testAmbiguousSnapshotCannotReplaceRecoverableProfiles() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let target = fixture.directory.appendingPathComponent("fan_profiles.json")
        let valid = FanControlProfile(name: "Recuperable", fixedSpeedRPM: 2_400)
        let writer = ProfilePersistenceWriter()
        await writer.save(profiles: [valid], to: target, generation: 1)
        let expected = try Data(contentsOf: target)

        await writer.save(profiles: [valid, valid], to: target, generation: 2)

        XCTAssertEqual(try Data(contentsOf: target), expected)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathExtension("backup")), expected)
    }

    @MainActor
    func testCustomProfileNameDoesNotSuppressTheSystemPowerProfile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let custom = FanControlProfile(name: "Silencioso", fixedSpeedRPM: 3_200)
        try JSONEncoder().encode([custom])
            .write(to: fixture.directory.appendingPathComponent("fan_profiles.json"))
        let store = CoolingProfileStore(storageDirectory: fixture.directory, preferences: fixture.preferences)

        XCTAssertTrue(store.profiles.contains { $0.id == custom.id && !$0.isBuiltIn })
        let builtIn = try XCTUnwrap(store.profiles.first { $0.name == "Silencioso" && $0.isBuiltIn })
        XCTAssertEqual(store.batteryProfileID, builtIn.id)
        store.autoPowerSwitchEnabled = true
        XCTAssertNil(store.powerSourceProfile(isOnBattery: true)?.fixedSpeedRPM)
        await store.flushPendingSave()
    }

    func testHistoryRejectsImplausibleThermalRowsWithoutEvictingValidSamples() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let target = fixture.directory.appendingPathComponent("history.csv")
        let valid = snapshot(composite: 48, maximum: 65)
        let malformed = [snapshot(composite: -1, maximum: 65), snapshot(composite: 48, maximum: 1e100),
                         snapshot(composite: 115, maximum: 65), snapshot(composite: 48, maximum: 0)]
        try Data((header + ([valid] + malformed).map(PersistentThermalHistory.csvRow).joined()).utf8)
            .write(to: target)
        let history = PersistentThermalHistory(fileURL: target, maximumRows: 2)

        let loaded = try await history.recentRecords(since: .distantPast, limit: 1)
        XCTAssertEqual(loaded.map(\.maximum), [65])
        try await history.append(snapshot(composite: 52, maximum: 72))
        let retained = try await history.recentRecords(since: .distantPast)
        XCTAssertEqual(retained.map(\.maximum), [65, 72])
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8).split(separator: "\n").count, 3)
    }

    func testHistoryKeepsMissingCategoriesAndInvalidFanSpeedsOutOfCharts() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let target = fixture.directory.appendingPathComponent("history.csv")
        let fan = Fan(id: 0, name: "Fan", actualRPM: 2_000, minimumRPM: 1_000,
                      maximumRPM: 6_000, targetRPM: 3_000, mode: .manual)
        let sample = PersistentThermalSnapshot(timestamp: Date(timeIntervalSince1970: 1_800_000_000),
            composite: 48, maximum: 65, categoryTemperatures: [.cpu: 65, .gpu: -3, .battery: 1e100], fans: [fan])
        let row = PersistentThermalHistory.csvRow(sample)
            .replacingOccurrences(of: "2000.00", with: "1.7976931348623157e308|1.7976931348623157e308")
            .replacingOccurrences(of: "3000.00", with: "-1|90000|3000")
        try Data((header + row).utf8).write(to: target)
        let history = PersistentThermalHistory(fileURL: target)

        let records = try await history.recentRecords(since: .distantPast)
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.categoryTemperatures, [.cpu: 65])
        XCTAssertNil(record.averageActualRPM)
        XCTAssertEqual(record.averageTargetRPM, 3_000)
    }

    private var header: String {
        "timestamp,composite_c,max_c," + SensorCategory.allCases.map(\.rawValue).joined(separator: ",")
            + ",fan_actual_rpm,fan_target_rpm,fan_modes\n"
    }

    private func snapshot(composite: Double, maximum: Double) -> PersistentThermalSnapshot {
        PersistentThermalSnapshot(timestamp: Date(timeIntervalSince1970: 1_800_000_000), composite: composite,
                                  maximum: maximum, categoryTemperatures: [:], fans: [])
    }

    private struct Fixture {
        let directory: URL
        let preferences: UserDefaults
        let suite: String

        init() throws {
            suite = "PersistenceDataIntegrityTests.\(UUID().uuidString)"
            preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func remove() {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
