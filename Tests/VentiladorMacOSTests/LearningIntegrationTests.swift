import XCTest
@testable import VentiladorMacOS

final class LearningIntegrationTests: XCTestCase {
    @MainActor
    func testNeuralCacheRefreshesAfterTrainingWithUnchangedFeatures() {
        let brain = ThermalNeuralBrain(persistenceEnabled: false)
        let temperature = 35.0
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let hour = Calendar.current.component(.hour, from: now)
        func predict() -> Double {
            brain.processTelemetry(activeBundleIDs: ["test.productivity"], appNames: [:], currentTemp: temperature,
                cpuTemp: 60, gpuTemp: 50, cpuUsage: 0.2, predictionHorizon: 30, isOnBattery: false,
                minRPM: 2317, maxRPM: 6800, systemThermalPressure: .nominal, now: now).prediction
        }
        let first = predict()
        let originalRawPrediction = (first - 0.7 * 50) / 0.3
        let target = originalRawPrediction >= 70 ? 45.0 : 90.0
        for _ in 0..<200 {
            brain.trainNetwork(startTemp: temperature, cpuTemp: 60, gpuTemp: 50, cpuUsage: 0.2,
                durationSeconds: 30, observedPeak: target, isOnBattery: false, hourOfDay: hour, workloadFraction: 0.2)
        }
        let features = ThermalNeuralNetwork.extractFeatures(startTemp: temperature, cpuTemp: 60, gpuTemp: 50,
            cpuUsage: 0.2, durationSeconds: 30, hourOfDay: hour,
            isOnBattery: false, workloadFraction: 0.2)
        let updated = brain.neuralNetwork.predictReadOnly(features: features)
        XCTAssertGreaterThan(abs(updated - originalRawPrediction), 0.01)
        XCTAssertEqual(predict(), 0.3 * updated + 0.7 * first, accuracy: 1e-8)
    }

    @MainActor
    func testUnsafeImportedProfileFieldsAreRejected() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        var valid = AppThermalProfile(id: "test.valid", displayName: "Valid")
        valid.observationCount = 1
        valid.confidence = 0.1
        valid.avgTimeToHeat = 60
        let corruptions: [(inout AppThermalProfile) -> Void] = [
            { $0.comboMultipliers = ["test.partner": 1e300] },
            { $0.heatingByHourOfDay = [24: 1] },
            { $0.avgCPUUsage = 500 },
            { $0.avgRPMNeeded = -1 }
        ]
        for corrupt in corruptions {
            var profile = valid
            corrupt(&profile)
            let bundle = AdaptiveLearningEngine.ExportableBundle(exportDate: Date(), appVersion: "6.5.0",
                macModel: "Test", profileCount: 1, profiles: [profile], thermalRegressor: nil)
            let json = String(decoding: try JSONEncoder().encode(bundle), as: UTF8.self)
            let result = engine.importFromJSON(json)
            XCTAssertEqual(result.imported, 0)
            XCTAssertEqual(result.skipped, 1)
        }
    }

    @MainActor
    func testInvalidPIDCountersAreResetOnLoadWithoutDiscardingOtherState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: directory)
            preferences.removePersistentDomain(forName: suite)
        }
        let payload = #"{"schemaVersion":3,"isEnabled":true,"sortedProfiles":[],"pidTracker":{"totalCycles":9223372036854775807,"undershotCycles":0,"overshotCycles":0,"criticalCycles":0,"kpBias":999,"kdBias":0}}"#
        try Data(payload.utf8).write(to: directory.appendingPathComponent("learning_profiles.json"))
        let engine = AdaptiveLearningEngine(storageDirectory: directory, preferences: preferences)
        XCTAssertTrue(engine.isEnabled)
        XCTAssertTrue(engine.pidTracker.isValid)
        XCTAssertEqual(engine.pidTracker.totalCycles, 0)
        XCTAssertEqual(engine.kpAdjustment, 0)
    }

    @MainActor
    func testObservationGapCannotJoinUnrelatedThermalWindows() {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        engine.isEnabled = true
        let start = Date()
        for (seconds, ids, temperature) in [(0.0, ["test.gap"], 90.0), (90, ["test.gap"], 55), (120, [], 55)] {
            engine.update(activeBundleIDs: ids, appNames: [:], currentTemp: temperature, currentRPM: 3000,
                minRPM: 2317, maxRPM: 6800, isOnBattery: false, isControllerActive: false,
                now: start.addingTimeInterval(seconds), cpuUsageOverride: 0.2)
        }
        XCTAssertEqual(engine.modelSampleCount, 1)
        XCTAssertEqual(engine.sortedProfiles.first?.avgPeakTemp, 55)
    }

    func testBackpropagationMatchesNumericalLossGradientInEveryLayer() {
        var model = ThermalNeuralNetwork()
        for key in [\ThermalNeuralNetwork.layer1, \.layer2, \.layer3] {
            for row in model[keyPath: key].weights.indices {
                model[keyPath: key].weights[row] = Array(repeating: 0.05, count: model[keyPath: key].weights[row].count)
            }
            model[keyPath: key].biases = Array(repeating: 0.02, count: model[keyPath: key].biases.count)
        }
        model.layer3.biases[0] = 0.6
        model.learningRate = 0.01
        model.momentum = 0
        model.weightDecay = 0
        model.gradientClipThreshold = 10
        let features = Array(repeating: 0.4, count: 10)
        func loss(_ candidate: ThermalNeuralNetwork) -> Double {
            let h1 = candidate.layer1.forwardActivated(inputs: features)
            let h2 = candidate.layer2.forwardActivated(inputs: h1)
            let value = candidate.layer3.forwardActivated(inputs: h2, applyActivation: false)[0]
            return 0.5 * pow(value - 0.65, 2)
        }
        let before = model
        model.train(features: features, targetTempCelsius: 65)
        let parameters: [WritableKeyPath<ThermalNeuralNetwork, Double>] = [
            \.layer1.weights[0][0], \.layer2.weights[0][0], \.layer3.weights[0][0],
            \.layer1.biases[0], \.layer2.biases[0], \.layer3.biases[0]
        ]
        for parameter in parameters {
            let epsilon = 1e-5
            var plus = before, minus = before
            plus[keyPath: parameter] += epsilon
            minus[keyPath: parameter] -= epsilon
            let gradient = (loss(plus) - loss(minus)) / (2 * epsilon)
            XCTAssertEqual(model[keyPath: parameter], before[keyPath: parameter] - 0.01 * gradient, accuracy: 1e-8)
        }
    }

    func testSaturatedGELUDerivativeMatchesClampedActivation() {
        for x in [-20.0, 20.0] {
            let numerical = (NeuralDenseLayer.gelu(x + 1e-5) - NeuralDenseLayer.gelu(x - 1e-5)) / 2e-5
            XCTAssertEqual(NeuralDenseLayer.geluDerivative(x), numerical, accuracy: 1e-8)
        }
    }

    func testLegacyNeuralWeightsCannotInheritConfidenceAfterAlgorithmChange() {
        var model = ThermalNeuralNetwork()
        model.schemaVersion = 1
        model.trainingSampleCount = 1174
        XCTAssertFalse(model.isHealthy)
        _ = model.predict(features: Array(repeating: 0.5, count: 10))
        XCTAssertTrue(model.isHealthy)
        XCTAssertEqual(model.trainingSampleCount, 0)
    }

    func testExtremeHourInputDoesNotOverflowFeatureExtraction() {
        let features = ThermalNeuralNetwork.extractFeatures(startTemp: 55, cpuTemp: 60, gpuTemp: 50,
            cpuUsage: 0.2, durationSeconds: 30, hourOfDay: Int.min, isOnBattery: false, workloadFraction: 0.2)
        XCTAssertEqual(features.count, 10)
        XCTAssertTrue(features.allSatisfy(\.isFinite))
    }

    func testInvalidRegressorCannotRetainConfidenceFromCorruptParameters() throws {
        for payload in [
            #"{"weights":[0.1],"sampleCount":999999,"meanSquaredError":0}"#,
            #"{"weights":[0,0,0,0,0,0,0,0,0],"historicalGradients":[-1,-1,-1,-1,-1,-1,-1,-1,-1],"sampleCount":999999}"#,
            #"{"weights":[0,0,0,0,0,0,0,0,0],"sampleCount":999999,"meanSquaredError":-1}"#
        ] {
            let model = try JSONDecoder().decode(OnlineThermalRegressor.self, from: Data(payload.utf8))
            XCTAssertEqual(model.sampleCount, 0)
            XCTAssertEqual(model.confidence, 0)
            XCTAssertNil(model.rootMeanSquaredErrorCelsius)
        }
        var model = OnlineThermalRegressor()
        model.train(features: Array(repeating: 0.5, count: 9), observedPeakCelsius: .nan)
        XCTAssertEqual(model.sampleCount, 0)
    }

    @MainActor
    func testNeuralTrainingUsesInitialObservedInputsAndFinalPeakOnlyAsLabel() {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        engine.isEnabled = true
        let start = Date()
        var expected = engine.neuralBrain.neuralNetwork
        let id = "test.observed"
        func sample(_ seconds: Double, ids: [String], temp: Double, cpu: Double, gpu: Double, usage: Double) {
            engine.update(activeBundleIDs: ids, appNames: [id: "Observed"], currentTemp: temp,
                currentRPM: 3000, minRPM: 2317, maxRPM: 6800, isOnBattery: false,
                isControllerActive: false, cpuTemperature: cpu, gpuTemperature: gpu,
                now: start.addingTimeInterval(seconds), cpuUsageOverride: usage)
        }
        sample(0, ids: [id], temp: 55, cpu: 55, gpu: 47, usage: 0.2)
        let fraction = engine.neuralBrain.currentWorkload!.category.targetPreRampFraction
        sample(20, ids: [id], temp: 90, cpu: 95, gpu: 88, usage: 0.8)
        sample(21, ids: [], temp: 90, cpu: 95, gpu: 88, usage: 0.8)
        let features = ThermalNeuralNetwork.extractFeatures(startTemp: 55, cpuTemp: 55, gpuTemp: 47,
            cpuUsage: 0.2, durationSeconds: 21, hourOfDay: Calendar.current.component(.hour, from: start),
            isOnBattery: false, workloadFraction: fraction)
        expected.train(features: features, targetTempCelsius: 90)
        assertWeightMatricesEqual(engine.neuralBrain.neuralNetwork.layer1.weights, expected.layer1.weights)
        assertWeightMatricesEqual(engine.neuralBrain.neuralNetwork.layer2.weights, expected.layer2.weights)
        assertWeightMatricesEqual(engine.neuralBrain.neuralNetwork.layer3.weights, expected.layer3.weights)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 1)
    }

    @MainActor
    func testMissingGPUIsNotSynthesizedForNeuralTraining() {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        engine.isEnabled = true
        let start = Date()
        for (seconds, ids) in [(0.0, ["test.cpu"]), (20, [])] {
            engine.update(activeBundleIDs: ids, appNames: [:], currentTemp: 70, currentRPM: 3000,
                minRPM: 2317, maxRPM: 6800, isOnBattery: false, isControllerActive: false,
                cpuTemperature: 70, gpuTemperature: nil, now: start.addingTimeInterval(seconds), cpuUsageOverride: 0.2)
        }
        XCTAssertEqual(engine.modelSampleCount, 1)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
        XCTAssertNil(engine.neuralBrain.currentWorkload)
    }

    @MainActor
    func testDisablingLearningClearsWorkloadAndBlocksForcedPredictions() {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        engine.isEnabled = true
        engine.update(activeBundleIDs: ["com.valvesoftware.steam"], appNames: [:], currentTemp: 70,
            currentRPM: 3000, minRPM: 2317, maxRPM: 6800, isOnBattery: false, isControllerActive: false,
            cpuTemperature: 70, gpuTemperature: 65, cpuUsageOverride: 0.5)
        XCTAssertNotNil(engine.neuralBrain.currentWorkload)
        engine.isEnabled = false
        engine.forceShaderPreRamp(minRPM: 2317, maxRPM: 6800)
        engine.forceRegeneratePrediction(activeBundleIDs: ["com.valvesoftware.steam"], appNames: [:],
            currentTemp: 70, minRPM: 2317, maxRPM: 6800)
        XCTAssertNil(engine.activePrediction)
        XCTAssertNil(engine.neuralBrain.currentWorkload)
        XCTAssertEqual(engine.kpAdjustment, 0)
    }

    @MainActor
    func testNeuralSmoothedRecommendationStaysInUpdatedPhysicalRange() {
        let brain = ThermalNeuralBrain(persistenceEnabled: false)
        func evaluate(_ minRPM: Double, _ maxRPM: Double) -> Double {
            brain.processTelemetry(activeBundleIDs: ["com.valvesoftware.steam"], appNames: [:],
                currentTemp: 70, cpuTemp: 70, gpuTemp: 65, cpuUsage: 0.5, predictionHorizon: 20,
                isOnBattery: false, minRPM: minRPM, maxRPM: maxRPM, systemThermalPressure: .nominal).targetRPM
        }
        _ = evaluate(2317, 6800)
        XCTAssertLessThanOrEqual(evaluate(1000, 3000), 3000)
        XCTAssertEqual(evaluate(0, 0), 0)
        XCTAssertNil(brain.currentWorkload)
    }

    @MainActor
    func testModelStorageOverrideIsSharedByStatisticalAndNeuralEngines() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let preferences = UserDefaults(suiteName: UUID().uuidString)!
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = AdaptiveLearningEngine(storageDirectory: directory, preferences: preferences)
        engine.neuralBrain.trainNetwork(startTemp: 55, cpuTemp: 60, gpuTemp: 50, cpuUsage: 0.5,
            durationSeconds: 30, observedPeak: 80, isOnBattery: false)
        engine.flushPendingSave()
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("neural_weights.json").path))
    }
}
