import XCTest
@testable import VentiladorMacOS

final class NeuralRobustLearningTests: XCTestCase {
    func testHuberImprovesCleanHeldoutErrorAfterIsolatedTrainingOutliers() {
        for seed in [1, 7, 19] {
            let result = compareLearners(seed: seed, contaminated: true)
            print("Neural heldout seed=\(seed): Huber MAE=\(result.robust), legacy MAE=\(result.legacy) °C")
            XCTAssertLessThan(result.robust, result.legacy * 0.85)
        }
    }

    func testCleanHeldoutAccuracyStaysWithinHalfADegreeOfLegacyTraining() {
        for seed in [1, 7, 19] {
            let result = compareLearners(seed: seed, contaminated: false)
            print("Neural clean seed=\(seed): Huber MAE=\(result.robust), legacy MAE=\(result.legacy) °C")
            XCTAssertLessThanOrEqual(result.robust, result.legacy + 0.5)
        }
    }

    func testSmallResidualUpdatesAreExactlyEquivalentToPreviousSGD() throws {
        var robust = deterministicNetwork(seed: 7)
        robust.trainingSampleCount = 25
        var legacy = robust
        let features = syntheticSamples(count: 1, seed: 7)[0].features
        let target = rawPrediction(robust, features: features) * 100 + 5

        robust.train(features: features, targetTempCelsius: target)
        legacyMeanSquareStep(&legacy, features: features, target: target)

        XCTAssertEqual(try encoded(robust), try encoded(legacy))
    }

    func testRobustTrainingStillLearnsAPersistentHigherTemperature() {
        var model = deterministicNetwork(seed: 19)
        model.trainingSampleCount = 1_136
        let features = syntheticSamples(count: 1, seed: 19)[0].features
        let target = 100.0
        let initialError = abs(model.predictReadOnly(features: features) - target)

        for _ in 0..<400 { model.train(features: features, targetTempCelsius: target) }

        XCTAssertTrue(model.isHealthy)
        XCTAssertEqual(model.trainingSampleCount, 1_536)
        XCTAssertLessThan(abs(model.predictReadOnly(features: features) - target), initialError * 0.2)
    }

    func testColdStartPreservesPreviousUpdatesForFirstTwentyFiveSamples() throws {
        for seed in [1, 7, 19] {
            var robust = deterministicNetwork(seed: seed)
            var legacy = robust
            let features = syntheticSamples(count: 1, seed: seed)[0].features
            for _ in 0..<25 {
                robust.train(features: features, targetTempCelsius: 120)
                legacyMeanSquareStep(&legacy, features: features, target: 120)
                XCTAssertEqual(try encoded(robust), try encoded(legacy))
            }
        }
    }

    func testMatureLargeResidualUsesHuberGradientAcrossEveryLayer() {
        var model = deterministicNetwork(seed: 7)
        model.trainingSampleCount = 1_136
        model.momentum = 0
        model.weightDecay = 0
        let features = syntheticSamples(count: 1, seed: 7)[0].features
        let target = 1.20
        let before = model
        XCTAssertGreaterThan(abs(rawPrediction(model, features: features) - target), 0.15)
        let parameters: [WritableKeyPath<ThermalNeuralNetwork, Double>] = [
            \.layer1.weights[0][0], \.layer1.weights[15][9], \.layer1.biases[15],
            \.layer2.weights[0][0], \.layer2.weights[7][15], \.layer2.biases[7],
            \.layer3.weights[0][0], \.layer3.weights[0][7], \.layer3.biases[0]
        ]
        func loss(_ network: ThermalNeuralNetwork) -> Double {
            let residual = abs(rawPrediction(network, features: features) - target)
            return residual <= 0.15 ? 0.5 * residual * residual : 0.15 * (residual - 0.075)
        }
        let rate = max(0.001, before.learningRate / (1 + 0.003 * Double(before.trainingSampleCount)))
        model.train(features: features, targetTempCelsius: target * 100)
        for parameter in parameters {
            var plus = before
            var minus = before
            plus[keyPath: parameter] += 1e-5
            minus[keyPath: parameter] -= 1e-5
            let gradient = (loss(plus) - loss(minus)) / 2e-5
            XCTAssertEqual(model[keyPath: parameter], before[keyPath: parameter] - rate * gradient, accuracy: 1e-10)
        }
    }

    func testClippedGradientDoesNotHideTheActualPredictionError() {
        var model = deterministicNetwork(seed: 1)
        let features = syntheticSamples(count: 1, seed: 1)[0].features
        let rawError = rawPrediction(model, features: features) - 1.20
        XCTAssertGreaterThan(abs(rawError), 0.15)

        model.train(features: features, targetTempCelsius: 120)

        XCTAssertEqual(model.trainingSampleCount, 1)
        XCTAssertEqual(model.meanSquaredError, rawError * rawError, accuracy: 1e-12)
        XCTAssertLessThan(model.validatedConfidence, model.confidence)
    }

    func testValidatedConfidenceUsesUncappedErrorAndKeepsMaturitySeparate() {
        var accurate = deterministicNetwork(seed: 1)
        accurate.trainingSampleCount = 1_136
        accurate.meanSquaredError = 0.0004
        var lessAccurate = accurate
        lessAccurate.meanSquaredError = 0.0088
        var unreliable = accurate
        unreliable.meanSquaredError = 0.16

        XCTAssertEqual(accurate.confidence, 1)
        XCTAssertEqual(lessAccurate.confidence, 1)
        XCTAssertEqual(lessAccurate.validatedConfidence, 1 - sqrt(0.0088) * 100 / 30, accuracy: 1e-12)
        XCTAssertGreaterThan(accurate.validatedConfidence, lessAccurate.validatedConfidence)
        XCTAssertEqual(unreliable.validatedConfidence, 0)
        XCTAssertEqual(unreliable.rootMeanSquaredErrorCelsius, 25)
        accurate.trainingSampleCount = 0
        XCTAssertEqual(accurate.validatedConfidence, 0)
        accurate.trainingSampleCount = 1_136
        accurate.layer1.biases = []
        XCTAssertEqual(accurate.validatedConfidence, 0)
    }

    func testExistingSchemaTwoFixtureLoadsWithoutChangingWeightsOrTraining() throws {
        var model = deterministicNetwork(seed: 19)
        model.trainingSampleCount = 1_136
        model.meanSquaredError = 0.0088
        model.layer1.weightMomentum[0][0] = -0.002
        model.layer2.biasMomentum[0] = 0.001
        let fixture = try encoded(model)
        let restored = try JSONDecoder().decode(ThermalNeuralNetwork.self, from: fixture)

        XCTAssertEqual(restored.schemaVersion, 2)
        XCTAssertTrue(restored.isHealthy)
        XCTAssertGreaterThan(restored.validatedConfidence, 0.68)
        XCTAssertLessThan(restored.validatedConfidence, 0.70)
        _ = restored.predictReadOnly(features: syntheticSamples(count: 1, seed: 19)[0].features)
        XCTAssertEqual(try encoded(restored), fixture)
    }

    @MainActor
    func testErrorAdjustedInfluenceModeratesForecastWithoutLosingMeasuredTemperatureFloor() throws {
        func recommendation(mse: Double, temperature: Double = 60) throws -> Double {
            let brain = try constantForecastBrain(mse: mse)
            var target = 0.0
            for _ in 0..<40 {
                target = brain.processTelemetry(activeBundleIDs: ["test.productivity"], appNames: [:],
                    currentTemp: temperature, cpuTemp: temperature, gpuTemp: 50, cpuUsage: 0.05,
                    predictionHorizon: 30, isOnBattery: false, minRPM: 2_000, maxRPM: 6_000,
                    systemThermalPressure: .nominal).targetRPM
            }
            return target
        }
        let reliable = try recommendation(mse: 0.0004)
        let unreliable = try recommendation(mse: 0.16)
        XCTAssertGreaterThan(reliable, unreliable + 1_000)
        XCTAssertGreaterThanOrEqual(try recommendation(mse: 0.16, temperature: 90), 2_000 + 4_000 * 0.875)
    }

    @MainActor
    func testUnreliableForecastPreservesWorkloadFloorAndEmergencyOverrides() throws {
        let brain = try constantForecastBrain(mse: 0.16)
        func evaluate(temperature: Double = 70, cpu: Double = 70,
                      pressure: ProcessInfo.ThermalState = .nominal) -> Double {
            brain.processTelemetry(activeBundleIDs: ["com.valvesoftware.steam"], appNames: [:],
                currentTemp: temperature, cpuTemp: cpu, gpuTemp: 70, cpuUsage: 0.5,
                predictionHorizon: 30, isOnBattery: false, minRPM: 2_000, maxRPM: 6_000,
                systemThermalPressure: pressure).targetRPM
        }
        let workloadTarget = evaluate()
        let workload = try XCTUnwrap(brain.currentWorkload)
        XCTAssertGreaterThanOrEqual(workloadTarget, 2_000 + 4_000 * workload.category.targetPreRampFraction)
        XCTAssertEqual(evaluate(temperature: 93), 6_000)
        XCTAssertEqual(evaluate(cpu: 95), 6_000)
        XCTAssertEqual(evaluate(pressure: .critical), 6_000)
        XCTAssertGreaterThanOrEqual(evaluate(pressure: .serious), 2_000 + 4_000 * 0.15)
    }

    @MainActor
    private func constantForecastBrain(mse: Double) throws -> ThermalNeuralBrain {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var model = deterministicNetwork(seed: 7)
        model.trainingSampleCount = 1_136
        model.meanSquaredError = mse
        model.layer3.weights[0] = Array(repeating: 0, count: 8)
        model.layer3.biases[0] = 1.10
        try encoded(model).write(to: directory.appendingPathComponent("neural_weights.json"))
        return ThermalNeuralBrain(storageDirectory: directory)
    }

    // MARK: - Deterministic comparison support

    private struct Sample {
        let features: [Double]
        let target: Double
    }

    private func compareLearners(seed: Int, contaminated: Bool) -> (robust: Double, legacy: Double) {
        let samples = syntheticSamples(count: 240, seed: seed)
        let training = Array(samples.prefix(160))
        let heldout = Array(samples.suffix(80))
        var robust = deterministicNetwork(seed: seed)
        var legacy = robust
        for epoch in 0..<6 {
            for (index, sample) in training.enumerated() {
                // First warm up on genuine targets, then introduce isolated
                // +35 °C label errors. Held-out targets are never contaminated.
                let target = contaminated && epoch >= 2 && index % 4 == 0
                    ? min(125, sample.target + 35) : sample.target
                robust.train(features: sample.features, targetTempCelsius: target)
                legacyMeanSquareStep(&legacy, features: sample.features, target: target)
            }
        }
        return (meanAbsoluteError(robust, in: heldout), meanAbsoluteError(legacy, in: heldout))
    }

    private func syntheticSamples(count: Int, seed: Int) -> [Sample] {
        var state = UInt64(seed)
        func unit() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
        return (0..<count).map { _ in
            let start = 40 + 20 * unit()
            let usage = 0.15 + 0.70 * unit()
            let duration = 30 + 500 * unit()
            let hour = Int(24 * unit())
            let battery = unit() > 0.5
            let features = ThermalNeuralNetwork.extractFeatures(startTemp: start, cpuTemp: start + 8,
                gpuTemp: start - 2 + 10 * usage, cpuUsage: usage, durationSeconds: duration,
                hourOfDay: hour, isOnBattery: battery, workloadFraction: 0.2 + 0.5 * usage)
            return Sample(features: features, target: 45 + 0.3 * start + 18 * usage + duration / 60)
        }
    }

    private func deterministicNetwork(seed: Int) -> ThermalNeuralNetwork {
        var model = ThermalNeuralNetwork()
        for layer in [\ThermalNeuralNetwork.layer1, \.layer2, \.layer3] {
            for row in model[keyPath: layer].weights.indices {
                for column in model[keyPath: layer].weights[row].indices {
                    model[keyPath: layer].weights[row][column] = Double((row * 13 + column * 7 + seed) % 19 - 9) * 0.025
                }
                model[keyPath: layer].biases[row] = Double(row % 5 - 2) * 0.01
            }
        }
        model.layer3.biases[0] = 0.70
        return model
    }

    private func rawPrediction(_ model: ThermalNeuralNetwork, features: [Double]) -> Double {
        let first = model.layer1.forwardActivated(inputs: features)
        let second = model.layer2.forwardActivated(inputs: first)
        return model.layer3.forwardActivated(inputs: second, applyActivation: false)[0]
    }

    private func meanAbsoluteError(_ model: ThermalNeuralNetwork, in samples: [Sample]) -> Double {
        samples.reduce(0) { $0 + abs(model.predictReadOnly(features: $1.features) - $1.target) } / Double(samples.count)
    }

    private func encoded(_ model: ThermalNeuralNetwork) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(model)
    }

    /// Frozen pre-change MSE/SGD update used only as a paired baseline. Both
    /// learners see the same inputs, labels, starting weights and iteration order.
    private func legacyMeanSquareStep(_ model: inout ThermalNeuralNetwork, features: [Double], target: Double) {
        let rate = max(0.001, model.learningRate / (1 + 0.003 * Double(model.trainingSampleCount)))
        let (raw1, first) = model.layer1.forward(inputs: features)
        let (raw2, second) = model.layer2.forward(inputs: first)
        let predicted = model.layer3.forwardActivated(inputs: second, applyActivation: false)[0]
        let rawError = predicted - target / 100
        let limit = model.gradientClipThreshold
        func clipped(_ value: Double) -> Double { min(max(value, -limit), limit) }
        let outputDelta = clipped(rawError)
        let secondDeltas = second.indices.map {
            clipped(outputDelta * model.layer3.weights[0][$0] * NeuralDenseLayer.geluDerivative(raw2[$0]))
        }
        var firstDeltas = Array(repeating: 0.0, count: first.count)
        for output in secondDeltas.indices {
            for input in model.layer2.weights[output].indices {
                firstDeltas[input] += secondDeltas[output] * model.layer2.weights[output][input]
            }
        }
        for input in firstDeltas.indices {
            firstDeltas[input] = clipped(firstDeltas[input] * NeuralDenseLayer.geluDerivative(raw1[input]))
        }
        model.trainingSampleCount += 1
        let count = Double(model.trainingSampleCount)
        model.meanSquaredError = (model.meanSquaredError * (count - 1) + rawError * rawError) / count
        func update(_ layer: inout NeuralDenseLayer, inputs: [Double], deltas: [Double], momentum: Double, decay: Double) {
            for output in layer.weights.indices {
                for input in layer.weights[output].indices {
                    let gradient = clipped(deltas[output] * inputs[input])
                    layer.weightMomentum[output][input] = momentum * layer.weightMomentum[output][input] - rate * gradient
                    layer.weights[output][input] = layer.weights[output][input] * (1 - rate * decay) + layer.weightMomentum[output][input]
                }
                layer.biasMomentum[output] = momentum * layer.biasMomentum[output] - rate * deltas[output]
                layer.biases[output] += layer.biasMomentum[output]
            }
        }
        let momentum = model.momentum
        let decay = model.weightDecay
        update(&model.layer3, inputs: second, deltas: [outputDelta], momentum: momentum, decay: decay)
        update(&model.layer2, inputs: first, deltas: secondDeltas, momentum: momentum, decay: decay)
        update(&model.layer1, inputs: features, deltas: firstDeltas, momentum: momentum, decay: decay)
    }
}
