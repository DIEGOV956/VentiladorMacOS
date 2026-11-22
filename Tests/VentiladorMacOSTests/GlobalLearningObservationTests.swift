import XCTest
@testable import VentiladorMacOS

final class GlobalLearningObservationTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @MainActor
    func testConcurrentAppsShareGlobalTrainingButKeepTheirOwnProfiles() {
        for appCount in [1, 3] {
            let engine = AdaptiveLearningEngine(persistenceEnabled: false)
            let ids = (0..<appCount).map { "test.application.\($0)" }
            for seconds in stride(from: 0, through: 600, by: 30) {
                sample(engine, seconds: seconds, ids: ids)
            }

            XCTAssertEqual(engine.modelSampleCount, 2)
            XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 2)
            XCTAssertEqual(engine.sortedProfiles.count, appCount)
            XCTAssertTrue(engine.sortedProfiles.allSatisfy { $0.observationCount == 2 })

            sample(engine, seconds: 630, ids: [])
            XCTAssertEqual(engine.modelSampleCount, 3)
            XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 3)
            XCTAssertTrue(engine.sortedProfiles.allSatisfy { $0.observationCount == 3 })
        }
    }

    @MainActor
    func testStaggeredAppsDoNotSplitOrReplayAGlobalObservation() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        var expectedNetwork = engine.neuralBrain.neuralNetwork
        var expectedRegressor = OnlineThermalRegressor()
        sample(engine, seconds: 0, ids: ["test.a"])
        let fraction = try XCTUnwrap(engine.neuralBrain.currentWorkload).category.targetPreRampFraction
        for (seconds, ids) in [
            (30, ["test.a", "test.b"]), (60, ["test.b"]),
            (90, ["test.b", "test.c"]), (120, ["test.c"]),
        ] {
            sample(engine, seconds: seconds, ids: ids)
            XCTAssertEqual(engine.modelSampleCount, 0)
            XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
        }
        sample(engine, seconds: 150, ids: [], temperature: 90)
        trainExpected(
            &expectedNetwork, regressor: &expectedRegressor,
            startSeconds: 0, duration: 150, peak: 90, fraction: fraction)

        XCTAssertEqual(engine.modelSampleCount, 1)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 1)
        XCTAssertEqual(engine.sortedProfiles.count, 3)
        XCTAssertTrue(engine.sortedProfiles.allSatisfy { $0.observationCount == 1 })
        try assertModelSnapshotEqual(engine.neuralBrain.neuralNetwork, expectedNetwork)
        try assertModelSnapshotEqual(engine.thermalRegressor, expectedRegressor)
    }

    @MainActor
    func testReplacementAtCheckpointKeepsAdjacentGlobalWindows() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        var expectedNetwork = engine.neuralBrain.neuralNetwork
        var expectedRegressor = OnlineThermalRegressor()
        sample(engine, seconds: 0, ids: ["test.a"])
        let fraction = try XCTUnwrap(engine.neuralBrain.currentWorkload).category.targetPreRampFraction
        for seconds in stride(from: 30, through: 270, by: 30) {
            sample(engine, seconds: seconds, ids: ["test.a"])
        }
        sample(engine, seconds: 300, ids: ["test.b"], temperature: 80)
        trainExpected(
            &expectedNetwork, regressor: &expectedRegressor,
            startSeconds: 0, duration: 300, peak: 80, fraction: fraction)
        try assertModelSnapshotEqual(engine.neuralBrain.neuralNetwork, expectedNetwork)

        let nextFraction = try XCTUnwrap(engine.neuralBrain.currentWorkload).category.targetPreRampFraction
        sample(engine, seconds: 330, ids: ["test.b"], temperature: 85)
        sample(engine, seconds: 360, ids: [], temperature: 90)
        trainExpected(
            &expectedNetwork, regressor: &expectedRegressor,
            startSeconds: 300, duration: 60, peak: 90, fraction: nextFraction, temperature: 80)

        XCTAssertEqual(engine.modelSampleCount, 2)
        XCTAssertEqual(engine.sortedProfiles.map(\.observationCount), [1, 1])
        try assertModelSnapshotEqual(engine.neuralBrain.neuralNetwork, expectedNetwork)
        try assertModelSnapshotEqual(engine.thermalRegressor, expectedRegressor)
    }

    @MainActor
    func testFreshIdleClosingSampleCanSupplyTheObservedPeak() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        var expectedNetwork = engine.neuralBrain.neuralNetwork
        var expectedRegressor = OnlineThermalRegressor()
        sample(engine, seconds: 0, ids: ["test.a", "test.b"])
        let fraction = try XCTUnwrap(engine.neuralBrain.currentWorkload).category.targetPreRampFraction
        sample(engine, seconds: 20, ids: [], temperature: 95)
        trainExpected(
            &expectedNetwork, regressor: &expectedRegressor,
            startSeconds: 0, duration: 20, peak: 95, fraction: fraction)

        try assertModelSnapshotEqual(engine.neuralBrain.neuralNetwork, expectedNetwork)
        try assertModelSnapshotEqual(engine.thermalRegressor, expectedRegressor)
        sample(engine, seconds: 50, ids: [], temperature: 100)
        XCTAssertEqual(engine.modelSampleCount, 1)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 1)
    }

    @MainActor
    func testCheckpointTrainingUsesTheNewWindowsInitialInputs() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        var expectedNetwork = engine.neuralBrain.neuralNetwork
        var expectedRegressor = OnlineThermalRegressor()
        sample(engine, seconds: 0, ids: ["test.a", "test.b"])
        let fraction = try XCTUnwrap(engine.neuralBrain.currentWorkload).category.targetPreRampFraction
        for seconds in stride(from: 30, through: 300, by: 30) {
            sample(engine, seconds: seconds, ids: ["test.a", "test.b"], temperature: 80)
        }
        trainExpected(
            &expectedNetwork, regressor: &expectedRegressor,
            startSeconds: 0, duration: 300, peak: 80, fraction: fraction)
        let nextFraction = try XCTUnwrap(engine.neuralBrain.currentWorkload).category.targetPreRampFraction
        for seconds in stride(from: 330, through: 600, by: 30) {
            sample(engine, seconds: seconds, ids: ["test.a", "test.b"], temperature: 90)
        }
        trainExpected(
            &expectedNetwork, regressor: &expectedRegressor,
            startSeconds: 300, duration: 300, peak: 90, fraction: nextFraction, temperature: 80)

        try assertModelSnapshotEqual(engine.neuralBrain.neuralNetwork, expectedNetwork)
        try assertModelSnapshotEqual(engine.thermalRegressor, expectedRegressor)
    }

    @MainActor
    func testLateCheckpointKeepsFiveMinuteInputsAndIgnoresHeatAfterDeadline() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        var expectedNetwork = engine.neuralBrain.neuralNetwork
        var expectedRegressor = OnlineThermalRegressor()
        sample(engine, seconds: 0, ids: ["test.render"])
        let fraction = try XCTUnwrap(engine.neuralBrain.currentWorkload).category.targetPreRampFraction
        for seconds in [60, 120, 180, 240, 290] {
            sample(engine, seconds: seconds, ids: ["test.render"], temperature: 80)
        }
        sample(engine, seconds: 310, ids: ["test.render"], temperature: 105)

        trainExpected(
            &expectedNetwork, regressor: &expectedRegressor,
            startSeconds: 0, duration: 300, peak: 80, fraction: fraction)
        try assertModelSnapshotEqual(engine.neuralBrain.neuralNetwork, expectedNetwork)
        try assertModelSnapshotEqual(engine.thermalRegressor, expectedRegressor)
    }

    @MainActor
    func testLateCheckpointWithInsufficientCoverageDoesNotTrainEitherModel() {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        for seconds in [0, 60, 120, 180, 240, 260, 305] {
            sample(engine, seconds: seconds, ids: ["test.render"])
        }

        XCTAssertEqual(engine.modelSampleCount, 0)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
        XCTAssertEqual(engine.sortedProfiles.first?.observationCount, 1)
    }

    @MainActor
    func testInferenceUsesAFutureWindowAcrossLongWorkloadsAndCheckpoints() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var model = ThermalNeuralNetwork()
        for layer in [\ThermalNeuralNetwork.layer1, \.layer2, \.layer3] {
            for row in model[keyPath: layer].weights.indices {
                model[keyPath: layer].weights[row] = Array(
                    repeating: 0, count: model[keyPath: layer].weights[row].count
                )
            }
            model[keyPath: layer].biases = Array(repeating: 0, count: model[keyPath: layer].biases.count)
        }
        // A duration-sensitive model makes the wrong horizon observable even
        // when a random cold-start model would clamp both forecasts to 30 °C.
        model.layer1.weights[0][4] = 1
        model.layer2.weights[0][0] = 1
        model.layer3.weights[0][0] = 0.4
        model.layer3.biases[0] = 0.5
        model.trainingSampleCount = 25
        model.meanSquaredError = 0.001
        try encoded(model).write(to: fixture.directory.appendingPathComponent("neural_weights.json"))
        let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
        try assertModelSnapshotEqual(engine.neuralBrain.neuralNetwork, model)

        var smoothed = 50.0
        var published = 50.0
        for seconds in stride(from: 0, through: 1_200, by: 30) {
            let now = start.addingTimeInterval(Double(seconds))
            let features = ThermalNeuralNetwork.extractFeatures(
                startTemp: 65, cpuTemp: 65, gpuTemp: 50, cpuUsage: 0.2,
                durationSeconds: 300, hourOfDay: Calendar.current.component(.hour, from: now),
                isOnBattery: false, workloadFraction: WorkloadCategory.productivity.targetPreRampFraction
            )
            let raw = engine.neuralBrain.neuralNetwork.predictReadOnly(features: features)
            smoothed = 0.30 * raw + 0.70 * smoothed
            let reported = max(65.0, smoothed)
            if published < 65 || NeuralTelemetryPublicationPolicy.shouldPublishPeak(previous: published, next: reported)
            {
                published = reported
            }
            sample(engine, seconds: seconds, ids: ["test.productivity"])
            XCTAssertEqual(
                engine.neuralBrain.latestPredictedPeakCelsius, published, accuracy: 1e-10,
                "Elapsed workload age: \(seconds) seconds")
        }
        XCTAssertEqual(engine.modelSampleCount, 4)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 29)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.schemaVersion, 2)
    }

    @MainActor
    func testDisableAndReenableDiscardThePendingGlobalWindow() {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        sample(engine, seconds: 0, ids: ["test.a", "test.b"], temperature: 95)
        sample(engine, seconds: 20, ids: ["test.a", "test.b"], temperature: 95)
        engine.isEnabled = false
        engine.finishActiveObservations(at: start.addingTimeInterval(21))
        XCTAssertEqual(engine.modelSampleCount, 0)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
        XCTAssertTrue(engine.sortedProfiles.isEmpty)

        engine.isEnabled = true
        sample(engine, seconds: 30, ids: ["test.a"])
        sample(engine, seconds: 50, ids: [])
        XCTAssertEqual(engine.modelSampleCount, 1)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 1)
        XCTAssertEqual(engine.sortedProfiles.first?.avgPeakTemp, 65)
    }

    @MainActor
    func testResetAllCannotFinishAPreResetGlobalObservation() {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        sample(engine, seconds: 0, ids: ["test.a"], temperature: 95)
        sample(engine, seconds: 20, ids: ["test.a"], temperature: 95)
        engine.resetAll()
        engine.finishActiveObservations(at: start.addingTimeInterval(21))
        XCTAssertEqual(engine.modelSampleCount, 0)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
        XCTAssertTrue(engine.sortedProfiles.isEmpty)

        sample(engine, seconds: 30, ids: ["test.a"])
        sample(engine, seconds: 50, ids: [])
        XCTAssertEqual(engine.modelSampleCount, 1)
        XCTAssertEqual(engine.sortedProfiles.first?.avgPeakTemp, 65)
    }

    @MainActor
    func testLastProfileResetDropsAnOtherwiseOrphanedGlobalWindow() {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        sample(engine, seconds: 0, ids: ["test.a"], temperature: 95)
        sample(engine, seconds: 20, ids: ["test.a"], temperature: 95)
        engine.resetProfile(bundleID: "test.a")
        sample(engine, seconds: 30, ids: [])
        XCTAssertEqual(engine.modelSampleCount, 0)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
        XCTAssertTrue(engine.sortedProfiles.isEmpty)
    }

    @MainActor
    func testGapsAndClockReversalDiscardPendingGlobalEvidence() {
        for nextSeconds in [90, -30] {
            let engine = AdaptiveLearningEngine(persistenceEnabled: false)
            sample(engine, seconds: 0, ids: ["test.a", "test.b"], temperature: 95)
            sample(engine, seconds: nextSeconds, ids: ["test.a"])
            sample(engine, seconds: nextSeconds + 20, ids: [])
            XCTAssertEqual(engine.modelSampleCount, 1)
            XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 1)
            XCTAssertEqual(engine.sortedProfiles.first?.avgPeakTemp, 65)
            XCTAssertEqual(engine.sortedProfiles.count, 1)
        }
    }

    @MainActor
    func testInvalidTelemetryDiscardsTheGlobalWindow() {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        sample(engine, seconds: 0, ids: ["test.a"], temperature: 95)
        sample(engine, seconds: 20, ids: ["test.a"], temperature: .nan)
        sample(engine, seconds: 30, ids: ["test.a"])
        sample(engine, seconds: 50, ids: [])
        XCTAssertEqual(engine.modelSampleCount, 1)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 1)
        XCTAssertEqual(engine.sortedProfiles.first?.avgPeakTemp, 65)
    }

    @MainActor
    func testFinishUsesLastObservedInstantAndCannotReplayIt() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        var expectedNetwork = engine.neuralBrain.neuralNetwork
        var expectedRegressor = OnlineThermalRegressor()
        sample(engine, seconds: 0, ids: ["test.a", "test.b"])
        let fraction = try XCTUnwrap(engine.neuralBrain.currentWorkload).category.targetPreRampFraction
        sample(engine, seconds: 20, ids: ["test.a", "test.b"], temperature: 80)
        engine.finishActiveObservations(at: start.addingTimeInterval(30))
        engine.finishActiveObservations(at: start.addingTimeInterval(35))
        trainExpected(
            &expectedNetwork, regressor: &expectedRegressor,
            startSeconds: 0, duration: 20, peak: 80, fraction: fraction)

        try assertModelSnapshotEqual(engine.neuralBrain.neuralNetwork, expectedNetwork)
        try assertModelSnapshotEqual(engine.thermalRegressor, expectedRegressor)
        XCTAssertEqual(engine.sortedProfiles.map(\.avgTimeToHeat), [20, 20])
        XCTAssertFalse(engine.learningActivity.isObserving)
    }

    @MainActor
    func testFinishRejectsStaleOrInvalidClockWithoutTraining() {
        for offset in [81.0, -1.0, .nan, .infinity] {
            let engine = AdaptiveLearningEngine(persistenceEnabled: false)
            sample(engine, seconds: 0, ids: ["test.a"])
            sample(engine, seconds: 20, ids: ["test.a"])
            engine.finishActiveObservations(at: start.addingTimeInterval(offset))
            XCTAssertEqual(engine.modelSampleCount, 0)
            XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
            XCTAssertTrue(engine.sortedProfiles.isEmpty)
        }
    }

    @MainActor
    func testTooShortWindowsDoNotAcquireGlobalConfidence() {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        sample(engine, seconds: 0, ids: ["test.a", "test.b"])
        sample(engine, seconds: 14, ids: [])
        XCTAssertEqual(engine.modelSampleCount, 0)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
        XCTAssertTrue(engine.sortedProfiles.isEmpty)
    }

    @MainActor
    func testRegressorFusionUsesErrorAdjustedConfidence() throws {
        for mse in [0.0, 0.0036, 0.16] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            var profile = AppThermalProfile(id: "test.profile", displayName: "Profile")
            profile.observationCount = 10
            profile.confidence = 1
            profile.avgTimeToHeat = 300
            profile.avgPeakTemp = 90
            let profileObject = try JSONSerialization.jsonObject(with: encoded(profile))
            let payload: [String: Any] = [
                "schemaVersion": 3, "isEnabled": true, "sortedProfiles": [profileObject],
                "thermalRegressor": [
                    "weights": Array(repeating: 0, count: 9),
                    "sampleCount": 24, "meanSquaredError": mse,
                ],
            ]
            try JSONSerialization.data(withJSONObject: payload)
                .write(to: fixture.directory.appendingPathComponent("learning_profiles.json"))
            let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
            engine.forceRegeneratePrediction(
                activeBundleIDs: [profile.id], appNames: [:],
                currentTemp: 60, minRPM: 2_000, maxRPM: 6_000)
            let blend = max(0, 1 - sqrt(mse) * 100 / 30) * 0.40
            XCTAssertEqual(
                try XCTUnwrap(engine.activePrediction).expectedPeakTemp,
                90 * (1 - blend) + 20 * blend, accuracy: 1e-10)
            XCTAssertEqual(engine.modelSampleCount, 24)
        }
    }

    @MainActor
    func testCombinedPredictionUsesFutureHorizonRatherThanShortProfileDuration() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var profile = AppThermalProfile(id: "test.short", displayName: "Short")
        profile.observationCount = 10
        profile.confidence = 1
        profile.avgTimeToHeat = 20
        profile.avgPeakTemp = 90
        let profileObject = try JSONSerialization.jsonObject(with: encoded(profile))
        // Only the duration feature has a coefficient: a 300-second window
        // predicts 100 °C, whereas the old profile-based 30-second input gave 20.
        let payload: [String: Any] = [
            "schemaVersion": 3, "isEnabled": true, "sortedProfiles": [profileObject],
            "thermalRegressor": [
                "weights": [0, 0, 0, 1, 0, 0, 0, 0, 0],
                "sampleCount": 24, "meanSquaredError": 0,
            ],
        ]
        try JSONSerialization.data(withJSONObject: payload)
            .write(to: fixture.directory.appendingPathComponent("learning_profiles.json"))
        let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
        engine.forceRegeneratePrediction(
            activeBundleIDs: [profile.id], appNames: [:],
            currentTemp: 70, minRPM: 2_000, maxRPM: 6_000)

        let prediction = try XCTUnwrap(engine.activePrediction)
        XCTAssertEqual(prediction.predictionHorizon, 300)
        XCTAssertEqual(prediction.expectedPeakTemp, 94, accuracy: 1e-10)
        XCTAssertEqual(engine.sortedProfiles.first?.avgTimeToHeat, 20)
        XCTAssertEqual(engine.modelSampleCount, 24)
    }

    @MainActor
    func testCombinedPredictionIncludesMeasuredTemperatureEvenAboveTheModelCap() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        sample(engine, seconds: 0, ids: ["test.render"])
        sample(engine, seconds: 30, ids: [])
        sample(engine, seconds: 60, ids: ["test.render"], temperature: 113)

        XCTAssertEqual(try XCTUnwrap(engine.activePrediction).expectedPeakTemp, 113)
    }

    @MainActor
    private func sample(_ engine: AdaptiveLearningEngine, seconds: Int, ids: [String], temperature: Double = 65) {
        engine.update(
            activeBundleIDs: ids, appNames: [:], currentTemp: temperature,
            currentRPM: 3_000, minRPM: 2_000, maxRPM: 6_000, isOnBattery: false,
            isControllerActive: false, cpuTemperature: temperature, gpuTemperature: 50,
            now: start.addingTimeInterval(Double(seconds)), cpuUsageOverride: 0.2)
    }

    private func trainExpected(
        _ network: inout ThermalNeuralNetwork,
        regressor: inout OnlineThermalRegressor,
        startSeconds: Int, duration: Double, peak: Double, fraction: Double,
        temperature: Double = 65
    ) {
        let hour = Calendar.current.component(.hour, from: start.addingTimeInterval(Double(startSeconds)))
        let neuralFeatures = ThermalNeuralNetwork.extractFeatures(
            startTemp: temperature, cpuTemp: temperature, gpuTemp: 50, cpuUsage: 0.2,
            durationSeconds: duration, hourOfDay: hour, isOnBattery: false, workloadFraction: fraction
        )
        network.train(features: neuralFeatures, targetTempCelsius: peak)
        let regressionFeatures = OnlineThermalRegressor.features(
            startTemperature: temperature, cpuUsage: 0.2, expectedDuration: duration, hourOfDay: hour
        )
        regressor.train(features: regressionFeatures, observedPeakCelsius: peak)
    }

    private func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    private struct Fixture {
        let directory: URL
        let suite = UUID().uuidString
        let preferences: UserDefaults

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            preferences = UserDefaults(suiteName: suite)!
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func remove() {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
