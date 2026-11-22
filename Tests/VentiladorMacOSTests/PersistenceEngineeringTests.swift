import XCTest
@testable import VentiladorMacOS

final class PersistenceEngineeringTests: XCTestCase {
    func testFirstProfileWriteCreatesARecoverablePrivateBackup() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let target = fixture.directory.appendingPathComponent("nested/fan_profiles.json")
        let profile = fixedProfile(name: "First")
        let writer = ProfilePersistenceWriter()

        await writer.save(profiles: [profile], to: target, generation: 1)

        let backup = target.appendingPathExtension("backup")
        XCTAssertEqual(try readProfiles(at: target).map(\.name), ["First"])
        XCTAssertEqual(try readProfiles(at: backup).map(\.name), ["First"])
        for url in [target, backup] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
    }

    func testRejectedProfileSnapshotsCannotReplaceExistingFilesOrCreateAnInvalidFirstSave() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let target = fixture.directory.appendingPathComponent("fan_profiles.json")
        let writer = ProfilePersistenceWriter()
        let valid = fixedProfile(name: "Recoverable")
        await writer.save(profiles: [valid], to: target, generation: 1)
        let primary = try Data(contentsOf: target)
        let backup = try Data(contentsOf: target.appendingPathExtension("backup"))
        let point = ThermalCurvePoint(temperature: 60, fanFraction: 0.5)
        let rule = SensorFanRule(name: "Rule", source: .composite, sourceID: nil, curve: [point])
        var tooManyRules = valid
        tooManyRules.rules = Array(repeating: rule, count: 33)
        var tooManyPoints = valid
        var oversizedRule = rule
        oversizedRule.curve = Array(repeating: point, count: 65)
        tooManyPoints.rules = [oversizedRule]
        let invalidSnapshots = [
            [fixedProfile(name: String(repeating: "x", count: 1_000_001))],
            Array(repeating: valid, count: 129), [tooManyRules], [tooManyPoints]
        ]

        for (index, snapshot) in invalidSnapshots.enumerated() {
            await writer.save(profiles: snapshot, to: target, generation: UInt64(index + 2))
            let firstSave = fixture.directory.appendingPathComponent("invalid-\(index).json")
            await writer.save(profiles: snapshot, to: firstSave, generation: 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: firstSave.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: firstSave.appendingPathExtension("backup").path))
        }
        XCTAssertEqual(try Data(contentsOf: target), primary)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathExtension("backup")), backup)
    }

    @MainActor
    func testLongProfileNamesRemainDistinctBoundedAndRecoverable() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = CoolingProfileStore(storageDirectory: fixture.directory, preferences: fixture.preferences)
        let longName = String(repeating: "x", count: 1_000_001)
        let first = try XCTUnwrap(store.addFixedSpeedProfile(name: longName, rpm: 2_400))
        let second = try XCTUnwrap(store.addFixedSpeedProfile(name: longName, rpm: 2_500))
        XCTAssertLessThanOrEqual(first.name.count, 60)
        XCTAssertLessThanOrEqual(second.name.count, 60)
        XCTAssertNotEqual(first.name, second.name)
        var edited = first
        edited.name = "A" + String(repeating: "\u{0301}", count: 100_000)
        store.update(edited)
        await store.flushPendingSave()

        let restarted = CoolingProfileStore(storageDirectory: fixture.directory, preferences: fixture.preferences)
        XCTAssertEqual(restarted.fixedSpeedProfiles.count, 2)
        XCTAssertLessThanOrEqual(try XCTUnwrap(restarted.profiles.first { $0.id == first.id }).name.utf8.count, 960)
        await restarted.flushPendingSave()
    }

    func testProfileWritePreservesGoodBackupWhenPrimaryIsCorrupt() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let target = fixture.directory.appendingPathComponent("fan_profiles.json")
        let backup = target.appendingPathExtension("backup")
        let previous = try JSONEncoder().encode([fixedProfile(name: "Recoverable")])
        try previous.write(to: backup)
        try Data("interrupted JSON".utf8).write(to: target)
        let writer = ProfilePersistenceWriter()

        await writer.save(profiles: [fixedProfile(name: "Current")], to: target, generation: 2)
        await writer.save(profiles: [fixedProfile(name: "Stale")], to: target, generation: 1)

        XCTAssertEqual(try readProfiles(at: target).map(\.name), ["Current"])
        XCTAssertEqual(try Data(contentsOf: backup), previous)
    }

    func testFailedBackupReplacementPreservesThePreviousPrimaryAndBackup() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let target = fixture.directory.appendingPathComponent("fan_profiles.json")
        let backup = target.appendingPathExtension("backup")
        let previous = try JSONEncoder().encode([fixedProfile(name: "Previous")])
        try previous.write(to: target)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        let marker = backup.appendingPathComponent("keep.txt")
        let markerData = Data("keep existing backup contents".utf8)
        try markerData.write(to: marker)
        let writer = ProfilePersistenceWriter()

        await writer.save(profiles: [fixedProfile(name: "New")], to: target, generation: 1)

        XCTAssertEqual(try Data(contentsOf: target), previous)
        XCTAssertEqual(try Data(contentsOf: marker), markerData)
    }

    @MainActor
    func testProfileEditsSurviveRestartAndCorruptPrimaryRecoveryInIsolatedStorage() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = CoolingProfileStore(storageDirectory: fixture.directory, preferences: fixture.preferences)
        var custom = try XCTUnwrap(store.addFixedSpeedProfile(name: "Original", rpm: 2_400))
        custom.name = "Latest edit"
        store.update(custom)
        await store.flushPendingSave()

        let restarted = CoolingProfileStore(storageDirectory: fixture.directory, preferences: fixture.preferences)
        XCTAssertEqual(restarted.selectedProfileID, custom.id)
        XCTAssertEqual(restarted.selectedProfile?.name, "Latest edit")
        await restarted.flushPendingSave()

        let target = fixture.directory.appendingPathComponent("fan_profiles.json")
        try Data("corrupt primary".utf8).write(to: target)
        let recovered = CoolingProfileStore(storageDirectory: fixture.directory, preferences: fixture.preferences)
        XCTAssertEqual(recovered.selectedProfileID, custom.id)
        XCTAssertEqual(recovered.selectedProfile?.name, "Latest edit")
        await recovered.flushPendingSave()
        XCTAssertTrue(try readProfiles(at: target).contains { $0.id == custom.id && $0.name == "Latest edit" })
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
            .contains { $0.hasPrefix("fan_profiles.corrupt-") })
    }

    @MainActor
    func testNeuralTrainingCreatesBackupAndRecoversExactLearnedWeights() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let brain = ThermalNeuralBrain(storageDirectory: fixture.directory)
        trainOnce(brain)
        brain.flushPendingSaves()
        let target = fixture.directory.appendingPathComponent("neural_weights.json")
        let backup = target.appendingPathExtension("backup")
        let saved = try NeuralModelPersistencePolicy.readValidatedSnapshot(from: backup)
        XCTAssertEqual(saved.model.trainingSampleCount, 1)
        for url in [target, backup] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
        try Data("interrupted neural state".utf8).write(to: target)

        let recovered = ThermalNeuralBrain(storageDirectory: fixture.directory)

        XCTAssertEqual(recovered.neuralNetwork.trainingSampleCount, saved.model.trainingSampleCount)
        XCTAssertEqual(recovered.neuralNetwork.layer1.weights, saved.model.layer1.weights)
        XCTAssertEqual(recovered.neuralNetwork.layer2.weights, saved.model.layer2.weights)
        XCTAssertEqual(recovered.neuralNetwork.layer3.weights, saved.model.layer3.weights)
        XCTAssertEqual(try Data(contentsOf: backup), saved.data)
        XCTAssertTrue(try NeuralModelPersistencePolicy.readValidatedSnapshot(from: target).model.isHealthy)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
            .contains { $0.hasPrefix("neural_weights_corrupted_") })
    }

    @MainActor
    func testNeuralWriteCannotRotateCorruptPrimaryOverGoodBackup() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let brain = ThermalNeuralBrain(storageDirectory: fixture.directory)
        trainOnce(brain)
        brain.flushPendingSaves()
        let target = fixture.directory.appendingPathComponent("neural_weights.json")
        let backup = target.appendingPathExtension("backup")
        let previous = try Data(contentsOf: backup)
        trainOnce(brain)
        try Data("corrupt primary".utf8).write(to: target)

        brain.flushPendingSaves()

        XCTAssertEqual(try Data(contentsOf: backup), previous)
        XCTAssertEqual(try NeuralModelPersistencePolicy.readValidatedSnapshot(from: target).model.trainingSampleCount, 2)
    }

    @MainActor
    func testNeuralRecoveryRejectsMalformedBackupAndRepairsItOnSave() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let target = fixture.directory.appendingPathComponent("neural_weights.json")
        let backup = target.appendingPathExtension("backup")
        var malformed = ThermalNeuralNetwork()
        malformed.layer1.biases = []
        malformed.trainingSampleCount = 20
        try JSONEncoder().encode(malformed).write(to: backup)
        try Data("corrupt primary".utf8).write(to: target)

        let brain = ThermalNeuralBrain(storageDirectory: fixture.directory)
        XCTAssertEqual(brain.neuralNetwork.trainingSampleCount, 0)
        XCTAssertTrue(brain.neuralNetwork.isHealthy)
        brain.flushPendingSaves()

        XCTAssertEqual(try NeuralModelPersistencePolicy.readValidatedSnapshot(from: backup).model.trainingSampleCount, 0)
    }

    @MainActor
    func testLearningWritePreservesGoodBackupForUnsupportedOrOversizedPrimary() throws {
        let corruptions = [Data(#"{"schemaVersion":999,"isEnabled":true}"#.utf8),
                           Data(repeating: 0, count: 5_000_001)]
        for corruptedPrimary in corruptions {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
            engine.isEnabled = false
            let target = fixture.directory.appendingPathComponent("learning_profiles.json")
            let backup = target.appendingPathExtension("backup")
            let previous = try Data(contentsOf: backup)
            try corruptedPrimary.write(to: target)

            engine.isEnabled = true

            XCTAssertEqual(try Data(contentsOf: backup), previous)
            let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any])
            XCTAssertEqual(saved["schemaVersion"] as? Int, 3)
            XCTAssertEqual(saved["isEnabled"] as? Bool, true)
            XCTAssertNil(engine.persistenceIssue)
        }
    }

    @MainActor
    func testFirstLearningSaveReplacesAnUnusableBackupWithRecoverableState() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let backup = fixture.directory.appendingPathComponent("learning_profiles.json.backup")
        try Data("unusable backup".utf8).write(to: backup)
        let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)

        engine.isEnabled = false
        try Data("corrupt primary".utf8).write(to: fixture.directory.appendingPathComponent("learning_profiles.json"))
        let recovered = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)

        XCTAssertTrue(recovered.recoveredFromBackup)
        XCTAssertFalse(recovered.isEnabled)
        XCTAssertTrue(recovered.hasLearningBackup)
    }

    @MainActor
    func testGlobalResetCannotRecoverDeletedProfilesOrNeuralTrainingFromBackup() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
        engine.sortedProfiles = [learnedProfile(id: "test.deleted")]
        trainOnce(engine.neuralBrain)
        engine.isEnabled = true
        engine.flushPendingSave()

        engine.resetAll()
        for filename in ["learning_profiles.json", "neural_weights.json"] {
            try Data("corrupt primary after reset".utf8)
                .write(to: fixture.directory.appendingPathComponent(filename))
        }
        let restarted = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)

        XCTAssertTrue(restarted.recoveredFromBackup)
        XCTAssertTrue(restarted.sortedProfiles.isEmpty)
        XCTAssertEqual(restarted.neuralBrain.neuralNetwork.trainingSampleCount, 0)
    }

    @MainActor
    func testSingleProfileResetBackupRetainsOnlyProfilesThatWereNotDeleted() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
        engine.sortedProfiles = [learnedProfile(id: "test.deleted"), learnedProfile(id: "test.retained")]
        engine.isEnabled = true
        engine.flushPendingSave()

        engine.resetProfile(bundleID: "test.deleted")
        try Data("corrupt primary after reset".utf8)
            .write(to: fixture.directory.appendingPathComponent("learning_profiles.json"))
        let restarted = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)

        XCTAssertTrue(restarted.recoveredFromBackup)
        XCTAssertEqual(restarted.sortedProfiles.map(\.id), ["test.retained"])
    }

    @MainActor
    func testLearningRotationPreservesGoodBackupWhenDecodablePrimaryHasInvalidSemantics() throws {
        for invalidProfile in [true, false] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
            engine.sortedProfiles = [learnedProfile(id: "test.valid")]
            engine.isEnabled = false
            let target = fixture.directory.appendingPathComponent("learning_profiles.json")
            let backup = target.appendingPathExtension("backup")
            let previous = try Data(contentsOf: backup)
            var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any])
            if invalidProfile {
                var profiles = try XCTUnwrap(payload["sortedProfiles"] as? [[String: Any]])
                profiles[0]["avgCPUUsage"] = 9.5
                payload["sortedProfiles"] = profiles
            } else {
                var tracker = try XCTUnwrap(payload["pidTracker"] as? [String: Any])
                tracker["kpBias"] = 999
                payload["pidTracker"] = tracker
            }
            try JSONSerialization.data(withJSONObject: payload).write(to: target)

            engine.isEnabled = true

            XCTAssertEqual(try Data(contentsOf: backup), previous)
            XCTAssertNil(engine.persistenceIssue)
        }
    }

    @MainActor
    func testNonPersistentPreviewModelsAndProfilesDoNotWriteFilesOrPreferences() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        fixture.preferences.set(false, forKey: "adaptiveLearningEnabled")
        fixture.preferences.set("unchanged", forKey: "selectedFanProfileID")
        let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory,
                                            preferences: fixture.preferences, persistenceEnabled: false)
        let store = CoolingProfileStore(persistenceEnabled: false, storageDirectory: fixture.directory,
                                        preferences: fixture.preferences)

        engine.configurePreviewLearningData()
        engine.isEnabled = false
        engine.resetAll()
        engine.flushPendingSave()
        _ = store.addFixedSpeedProfile(name: "Preview", rpm: 2_400)
        await store.flushPendingSave()

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path), [])
        XCTAssertEqual(fixture.preferences.object(forKey: "adaptiveLearningEnabled") as? Bool, false)
        XCTAssertEqual(fixture.preferences.string(forKey: "selectedFanProfileID"), "unchanged")
    }

    private func fixedProfile(name: String) -> FanControlProfile {
        FanControlProfile(id: UUID(), name: name, rules: [], minimumFraction: 0.1,
                          maximumFraction: 1, isBuiltIn: false, fixedSpeedRPM: 2_400)
    }

    private func learnedProfile(id: String) -> AppThermalProfile {
        var profile = AppThermalProfile(id: id, displayName: id)
        profile.observationCount = 2
        profile.confidence = 0.2
        profile.avgTimeToHeat = 60
        return profile
    }

    private func readProfiles(at url: URL) throws -> [FanControlProfile] {
        try JSONDecoder().decode([FanControlProfile].self, from: Data(contentsOf: url))
    }

    @MainActor
    private func trainOnce(_ brain: ThermalNeuralBrain) {
        brain.trainNetwork(startTemp: 55, cpuTemp: 60, gpuTemp: 50, cpuUsage: 0.5,
                           durationSeconds: 30, observedPeak: 80, isOnBattery: false,
                           hourOfDay: 12, workloadFraction: 0.5)
    }

    private struct Fixture {
        let directory: URL
        let suiteName: String
        let preferences: UserDefaults

        init() throws {
            let identifier = UUID().uuidString
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("PersistenceEngineering-\(identifier)", isDirectory: true)
            suiteName = "PersistenceEngineering-\(identifier)"
            preferences = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
            preferences.removePersistentDomain(forName: suiteName)
        }
    }
}
