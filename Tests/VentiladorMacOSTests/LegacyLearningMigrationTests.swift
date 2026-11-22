import XCTest
@testable import VentiladorMacOS

final class LegacyLearningMigrationTests: XCTestCase {
    @MainActor
    func testSavedSchemasOneAndTwoRecoverRealProfilesAndMigrateWithoutTraining() throws {
        for schema in [1, 2] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            var profile = try profileObject()
            profile.removeValue(forKey: "avgCPUUsage")
            profile.removeValue(forKey: "thermalSustainRatio")
            try snapshot(schema: schema, profile: profile).write(to: fixture.file)

            let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
            let recovered = try XCTUnwrap(engine.sortedProfiles.first)

            XCTAssertEqual(engine.sortedProfiles.count, 1)
            XCTAssertEqual(recovered.id, "test.legacy.renderer")
            XCTAssertEqual(recovered.observationCount, 7)
            XCTAssertEqual(recovered.avgPeakTemp, 82.5)
            XCTAssertEqual(recovered.recommendedPreRampRPM, 4_100)
            XCTAssertEqual(recovered.avgCPUUsage, 0)
            XCTAssertEqual(recovered.thermalSustainRatio, 0.40)
            XCTAssertEqual(engine.modelSampleCount, 0)
            XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
            let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.file)) as? [String: Any])
            XCTAssertEqual(saved["schemaVersion"] as? Int, 3)
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
                .contains { $0.hasPrefix("learning_profiles.corrupt-") })

            let restarted = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
            let reloaded = try XCTUnwrap(restarted.sortedProfiles.first)
            XCTAssertEqual(try canonicalEncoding(reloaded), try canonicalEncoding(recovered))
            XCTAssertEqual(restarted.totalSessionsLearned, 7)
        }
    }

    @MainActor
    func testSchemaThreePreservesAllCurrentProfileFields() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let expected = currentProfile()
        try snapshot(schema: 3, profile: profileObject()).write(to: fixture.file)

        let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
        let loaded = try XCTUnwrap(engine.sortedProfiles.first)

        XCTAssertEqual(try canonicalEncoding(loaded), try canonicalEncoding(expected))
        XCTAssertEqual(loaded.avgCPUUsage, 0.72)
        XCTAssertEqual(loaded.thermalSustainRatio, 0.63)
        XCTAssertEqual(engine.modelSampleCount, 0)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
    }

    func testLegacyDefaultsDoNotReplaceRequiredObservationFields() throws {
        let essentialKeys = ["id", "displayName", "confidence", "avgPeakTemp", "recommendedPreRampRPM",
                             "observationCount", "avgRPMNeeded", "avgTimeToHeat", "avgHeatingRate",
                             "comboMultipliers", "heatingByHourOfDay", "lastSeen"]
        for key in essentialKeys {
            var profile = try profileObject()
            profile.removeValue(forKey: "avgCPUUsage")
            profile.removeValue(forKey: "thermalSustainRatio")
            profile.removeValue(forKey: key)
            let data = try JSONSerialization.data(withJSONObject: profile)

            XCTAssertThrowsError(try JSONDecoder().decode(AppThermalProfile.self, from: data), key)
        }
    }

    @MainActor
    func testMissingEssentialFieldCannotBecomeAnInventedLearnedProfile() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var profile = try profileObject()
        profile.removeValue(forKey: "avgCPUUsage")
        profile.removeValue(forKey: "thermalSustainRatio")
        profile.removeValue(forKey: "observationCount")
        try snapshot(schema: 1, profile: profile).write(to: fixture.file)

        let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)

        XCTAssertTrue(engine.sortedProfiles.isEmpty)
        XCTAssertEqual(engine.totalSessionsLearned, 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
            .contains { $0.hasPrefix("learning_profiles.corrupt-") })
    }

    @MainActor
    func testMigrationKeepsSemanticValidationForLegacyAndCurrentMetrics() throws {
        let corruptions: [(String, Double)] = [("avgPeakTemp", 500), ("avgRPMNeeded", -1),
                                              ("avgCPUUsage", 2), ("thermalSustainRatio", -0.1)]
        for (key, value) in corruptions {
            let fixture = try Fixture()
            defer { fixture.remove() }
            var profile = try profileObject()
            profile.removeValue(forKey: "avgCPUUsage")
            profile.removeValue(forKey: "thermalSustainRatio")
            profile[key] = value
            try snapshot(schema: 2, profile: profile).write(to: fixture.file)

            let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)

            XCTAssertTrue(engine.sortedProfiles.isEmpty, key)
            XCTAssertEqual(engine.modelSampleCount, 0)
        }
    }

    func testMalformedAdditiveMetricsStillFailDecoding() throws {
        for key in ["avgCPUUsage", "thermalSustainRatio"] {
            var profile = try profileObject()
            profile[key] = "not a measurement"
            let data = try JSONSerialization.data(withJSONObject: profile)

            XCTAssertThrowsError(try JSONDecoder().decode(AppThermalProfile.self, from: data), key)
        }
    }

    func testCurrentProfileCodableRoundTripIsLossless() throws {
        let expected = currentProfile()
        let encoded = try canonicalEncoding(expected)
        let decoded = try JSONDecoder().decode(AppThermalProfile.self, from: encoded)

        XCTAssertEqual(try canonicalEncoding(decoded), encoded)
    }

    private func currentProfile() -> AppThermalProfile {
        var profile = AppThermalProfile(id: "test.legacy.renderer", displayName: "Fixture Renderer")
        profile.confidence = 0.7
        profile.avgPeakTemp = 82.5
        profile.recommendedPreRampRPM = 4_100
        profile.observationCount = 7
        profile.avgRPMNeeded = 3_900
        profile.avgTimeToHeat = 180
        profile.avgHeatingRate = 4.25
        profile.comboMultipliers = ["test.fixture.partner": 1.15]
        profile.heatingByHourOfDay = [8: 3.5, 20: 5]
        profile.lastSeen = Date(timeIntervalSince1970: 1_800_000_000)
        profile.avgCPUUsage = 0.72
        profile.thermalSustainRatio = 0.63
        return profile
    }

    private func canonicalEncoding(_ profile: AppThermalProfile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(profile)
    }

    private func profileObject() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: canonicalEncoding(currentProfile())) as? [String: Any])
    }

    private func snapshot(schema: Int, profile: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["schemaVersion": schema, "isEnabled": true,
                                                    "sortedProfiles": [profile]])
    }

    private struct Fixture {
        let directory: URL
        let file: URL
        let preferences: UserDefaults
        let suite: String

        init() throws {
            suite = "LegacyLearningMigrationTests.\(UUID().uuidString)"
            preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
            file = directory.appendingPathComponent("learning_profiles.json")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func remove() {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
