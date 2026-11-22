import XCTest
@testable import VentiladorMacOS

final class NeuralPerformanceTests: XCTestCase {
    func testNetworkInferenceMatchesIndependentlyValidatedLayers() {
        var model = deterministicNetwork()
        for index in 0..<40 {
            let features = (0..<10).map { feature in
                Double((index * 7 + feature * 3) % 21 - 10) / 10
            }
            let hidden1 = model.layer1.forwardActivated(inputs: features)
            let hidden2 = model.layer2.forwardActivated(inputs: hidden1)
            let raw = model.layer3.forwardActivated(inputs: hidden2, applyActivation: false)[0]
            let expected = min(max(raw * 100, 30), 115)

            XCTAssertEqual(model.predictReadOnly(features: features), expected)
            XCTAssertEqual(model.predict(features: features), expected)
        }
    }

    func testGELUCubeMultiplicationsPreserveActivationPrecision() {
        for value in [-20.0, -15, -8, -3.6, -1.1, -0.2, 0, 0.2, 0.85, 2, 4, 8, 15, 20] {
            let x = min(max(value, -15), 15)
            let argument = min(max(sqrt(2 / Double.pi) * (x + 0.044715 * pow(x, 3)), -15), 15)
            let expected = 0.5 * x * (1 + tanh(argument))
            XCTAssertEqual(NeuralDenseLayer.gelu(value), expected, accuracy: 1e-12)
        }
    }

    func testFiniteWeightsThatOverflowOutputUseFallbackAndRecover() {
        let features = Array(repeating: 0.5, count: 10)
        for sign in [-1.0, 1.0] {
            var model = constantHiddenNetwork()
            model.layer3.weights[0] = Array(repeating: sign * Double.greatestFiniteMagnitude, count: 8)
            let before = model
            XCTAssertTrue(model.isHealthy)

            XCTAssertEqual(model.predictReadOnly(features: features), 55)
            XCTAssertEqual(model.trainingSampleCount, before.trainingSampleCount)
            XCTAssertEqual(model.layer3.weights, before.layer3.weights)

            XCTAssertEqual(model.predict(features: features), 60)
            XCTAssertTrue(model.isHealthy)
            XCTAssertEqual(model.trainingSampleCount, 0)
            XCTAssertNotEqual(model.layer3.weights, before.layer3.weights)

            var trainingModel = before
            trainingModel.train(features: features, targetTempCelsius: 82)
            XCTAssertTrue(trainingModel.isHealthy)
            XCTAssertEqual(trainingModel.trainingSampleCount, 0)
            XCTAssertNotEqual(trainingModel.layer3.weights, before.layer3.weights)
        }
    }

    func testOverflowingHiddenSumsRemainBoundedThroughActivation() {
        var model = constantHiddenNetwork()
        model.layer1.weights = Array(
            repeating: Array(repeating: Double.greatestFiniteMagnitude, count: 10), count: 16
        )
        model.layer2.weights = Array(
            repeating: Array(repeating: Double.greatestFiniteMagnitude, count: 16), count: 8
        )
        model.layer3.weights[0] = Array(repeating: 0.01, count: 8)
        model.layer3.biases[0] = 0
        let features = Array(repeating: 2.0, count: 10)
        XCTAssertTrue(model.isHealthy)

        let hidden1 = model.layer1.forward(inputs: features)
        let hidden2 = model.layer2.forward(inputs: hidden1.activated)
        XCTAssertTrue(hidden1.raw.allSatisfy { $0 == .infinity })
        XCTAssertTrue(hidden2.raw.allSatisfy { $0 == .infinity })
        XCTAssertTrue(hidden1.activated.allSatisfy(\.isFinite))
        XCTAssertTrue(hidden2.activated.allSatisfy(\.isFinite))
        XCTAssertEqual(model.predictReadOnly(features: features), 115)
        XCTAssertEqual(model.predict(features: features), 115)

        model.train(features: features, targetTempCelsius: 82)
        XCTAssertTrue(model.isHealthy)
        XCTAssertEqual(model.trainingSampleCount, 13)
        XCTAssertTrue(model.meanSquaredError.isFinite)
    }

    func testFiniteOutputWithOverflowingTrainingLossRecovers() {
        var model = constantHiddenNetwork()
        model.layer3.biases[0] = 1e200
        let features = Array(repeating: 0.5, count: 10)
        XCTAssertTrue(model.isHealthy)
        XCTAssertEqual(model.predictReadOnly(features: features), 115)

        model.train(features: features, targetTempCelsius: 82)

        XCTAssertTrue(model.isHealthy)
        XCTAssertEqual(model.trainingSampleCount, 0)
        XCTAssertEqual(model.meanSquaredError, 0.01)
        XCTAssertNotEqual(model.layer3.biases[0], 1e200)
    }

    func testTrainingGradientIncludesLastNeuronAndMixedSignWeights() {
        var model = deterministicNetwork()
        model.momentum = 0
        model.weightDecay = 0
        model.gradientClipThreshold = 10
        let features = [0.6, 0.55, 0.5, 0.2, 0.1, -0.3, 0.95, 0, 0.7, 0.1]
        let before = model
        let parameters: [WritableKeyPath<ThermalNeuralNetwork, Double>] = [
            \.layer1.weights[0][0], \.layer1.weights[15][9], \.layer1.biases[15],
            \.layer2.weights[0][0], \.layer2.weights[7][15], \.layer2.biases[7],
            \.layer3.weights[0][0], \.layer3.weights[0][7], \.layer3.biases[0]
        ]
        func loss(_ network: ThermalNeuralNetwork) -> Double {
            let h1 = network.layer1.forwardActivated(inputs: features)
            let h2 = network.layer2.forwardActivated(inputs: h1)
            let raw = network.layer3.forwardActivated(inputs: h2, applyActivation: false)[0]
            return 0.5 * pow(raw - 0.82, 2)
        }
        model.train(features: features, targetTempCelsius: 82)
        for parameter in parameters {
            let epsilon = 1e-5
            var plus = before
            var minus = before
            plus[keyPath: parameter] += epsilon
            minus[keyPath: parameter] -= epsilon
            let gradient = (loss(plus) - loss(minus)) / (2 * epsilon)
            XCTAssertEqual(
                model[keyPath: parameter],
                before[keyPath: parameter] - before.learningRate * gradient,
                accuracy: 1e-10
            )
        }
    }

    func testTrainedModelCodableRoundTripPreservesInferenceAndMomentum() throws {
        var model = deterministicNetwork()
        let features = [0.6, 0.55, 0.5, 0.2, 0.1, -0.3, 0.95, 0, 0.7, 0.1]
        for _ in 0..<10 {
            model.train(features: features, targetTempCelsius: 82)
        }
        let restored = try JSONDecoder().decode(
            ThermalNeuralNetwork.self,
            from: JSONEncoder().encode(model)
        )
        XCTAssertTrue(restored.isHealthy)
        XCTAssertEqual(restored.predictReadOnly(features: features), model.predictReadOnly(features: features))
        XCTAssertEqual(restored.trainingSampleCount, model.trainingSampleCount)
        XCTAssertEqual(restored.meanSquaredError, model.meanSquaredError)
        for layer in [\ThermalNeuralNetwork.layer1, \.layer2, \.layer3] {
            XCTAssertEqual(restored[keyPath: layer].weights, model[keyPath: layer].weights)
            XCTAssertEqual(restored[keyPath: layer].biases, model[keyPath: layer].biases)
            XCTAssertEqual(restored[keyPath: layer].weightMomentum, model[keyPath: layer].weightMomentum)
            XCTAssertEqual(restored[keyPath: layer].biasMomentum, model[keyPath: layer].biasMomentum)
        }
    }

    @MainActor
    func testLearningActivityKeepsUniqueNamesAndUpdatesWhenWorkloadChanges() {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let names = ["test.a": "Alpha", "test.b": "Zeta", "test.c": "Alpha"]
        for (seconds, ids) in [
            (0.0, ["test.b", "test.a", "test.c"]),
            (30.0, ["test.c", "test.a", "test.b"]),
            (45.0, ["test.b"])
        ] {
            engine.update(
                activeBundleIDs: ids, appNames: names, currentTemp: 60, currentRPM: 3_000,
                minRPM: 2_000, maxRPM: 6_000, isOnBattery: false, isControllerActive: false,
                now: start.addingTimeInterval(seconds), cpuUsageOverride: 0.2
            )
            XCTAssertEqual(engine.learningActivity.appNames, seconds < 45 ? ["Alpha", "Zeta"] : ["Zeta"])
            XCTAssertEqual(engine.learningActivity.longestObservationDuration, seconds)
        }
    }

    private func deterministicNetwork() -> ThermalNeuralNetwork {
        var model = ThermalNeuralNetwork()
        for layer in [\ThermalNeuralNetwork.layer1, \.layer2, \.layer3] {
            for row in model[keyPath: layer].weights.indices {
                for column in model[keyPath: layer].weights[row].indices {
                    model[keyPath: layer].weights[row][column] = Double((row * 13 + column * 7) % 19 - 9) * 0.025
                }
                model[keyPath: layer].biases[row] = Double(row % 5 - 2) * 0.01
            }
        }
        model.layer3.biases[0] = 0.75
        return model
    }

    private func constantHiddenNetwork() -> ThermalNeuralNetwork {
        var model = deterministicNetwork()
        for layer in [\ThermalNeuralNetwork.layer1, \.layer2, \.layer3] {
            for row in model[keyPath: layer].weights.indices {
                model[keyPath: layer].weights[row] = Array(
                    repeating: 0, count: model[keyPath: layer].weights[row].count
                )
                model[keyPath: layer].biases[row] = 2
            }
        }
        model.trainingSampleCount = 12
        return model
    }
}
