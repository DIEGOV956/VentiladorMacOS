import Foundation
import XCTest
@testable import VentiladorMacOS

final class NeuralInferenceEfficiencyTests: XCTestCase {
    func testPairedInferenceMatchesIndependentLayersAndValidatedConfidence() {
        var network = deterministicNetwork()
        for index in 0..<80 {
            let features = (0..<10).map { Double((index * 7 + $0 * 3) % 21 - 10) / 10 }
            let first = network.layer1.forwardActivated(inputs: features)
            let second = network.layer2.forwardActivated(inputs: first)
            let raw = network.layer3.forwardActivated(inputs: second, applyActivation: false)[0]
            let expectedPeak = min(max(raw * 100, 30), 115)
            let expectedConfidence = network.validatedConfidence
            let snapshot = network.predictWithConfidence(features: features)
            XCTAssertEqual(snapshot.peak, expectedPeak)
            XCTAssertEqual(snapshot.confidence, expectedConfidence)
        }
    }

    func testPairedInferenceRepairsInvalidOptimizerAndShapeBeforeTrustingConfidence() {
        for variant in 0..<4 {
            var network = deterministicNetwork()
            switch variant {
            case 0: network.layer1.biases = []
            case 1: network.layer2.weightMomentum[0][0] = .nan
            case 2: network.momentum = 2
            default: network.meanSquaredError = -.infinity
            }
            let snapshot = network.predictWithConfidence(features: Array(repeating: 0.5, count: 10))
            XCTAssertTrue(network.isHealthy)
            XCTAssertEqual(network.trainingSampleCount, 0)
            XCTAssertEqual(snapshot.confidence, 0)
            XCTAssertTrue((30...115).contains(snapshot.peak))
        }
    }

    func testPairedInferenceRejectsInvalidInputsWithoutMutatingModel() throws {
        var network = deterministicNetwork()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(network)
        for features in [[], Array(repeating: Double.nan, count: 10), Array(repeating: 0.5, count: 9)] {
            let snapshot = network.predictWithConfidence(features: features)
            XCTAssertEqual(snapshot.peak, 55)
            XCTAssertEqual(snapshot.confidence, 0)
            XCTAssertEqual(try encoder.encode(network), before)
        }
    }

    func testOverflowRepairCannotRetainConfidenceFromThePreviousModel() {
        var network = deterministicNetwork()
        for layer in [\ThermalNeuralNetwork.layer1, \.layer2, \.layer3] {
            for row in network[keyPath: layer].weights.indices {
                network[keyPath: layer].weights[row] = Array(
                    repeating: 0, count: network[keyPath: layer].weights[row].count)
                network[keyPath: layer].biases[row] = 2
            }
        }
        network.layer3.weights[0] = Array(repeating: .greatestFiniteMagnitude, count: 8)
        XCTAssertTrue(network.isHealthy)
        XCTAssertGreaterThan(network.validatedConfidence, 0)
        let result = network.predictWithConfidence(features: Array(repeating: 0.5, count: 10))
        XCTAssertEqual(result.peak, 60)
        XCTAssertEqual(result.confidence, 0)
        XCTAssertEqual(network.trainingSampleCount, 0)
    }

    @MainActor
    func testBrainInvalidatesThePairAfterTrainingAndModelReplacement() throws {
        let brain = ThermalNeuralBrain(persistenceEnabled: false)
        _ = telemetry(brain)
        XCTAssertNotNil(brain.evaluationEvidence(initialTemperature: 60))
        brain.trainNetwork(
            startTemp: 60, cpuTemp: 65, gpuTemp: 55, cpuUsage: 0.2,
            durationSeconds: 300, observedPeak: 90, isOnBattery: false, hourOfDay: 12,
            workloadFraction: 0.5)
        XCTAssertNil(
            brain.evaluationEvidence(initialTemperature: 60), "Training invalidates both inference and confidence")
        _ = telemetry(brain)
        try assertEvidenceMatchesCurrentModel(brain)

        brain.configurePreviewState()
        _ = telemetry(brain)
        try assertEvidenceMatchesCurrentModel(brain)
        XCTAssertEqual(brain.neuralNetwork.trainingSampleCount, 25)

        brain.resetLearning()
        _ = telemetry(brain)
        try assertEvidenceMatchesCurrentModel(brain)
        XCTAssertEqual(brain.neuralNetwork.trainingSampleCount, 0)
    }

    func testPairedInferenceReleaseBenchmark() throws {
        #if DEBUG
            throw XCTSkip("Benchmark requires Release")
        #else
            guard ProcessInfo.processInfo.environment["VENTILADOR_BENCHMARKS"] == "1" else {
                throw XCTSkip("Benchmark requires VENTILADOR_BENCHMARKS=1")
            }
            var features: [[Double]] = []
            for sample in 0..<20 {
                var row: [Double] = []
                for feature in 0..<10 {
                    let value = (sample * 7 + feature * 3) % 21 - 10
                    row.append(Double(value) / 10)
                }
                features.append(row)
            }
            var legacy = deterministicNetwork()
            var paired = legacy
            var legacyTimes: [Double] = []
            var pairedTimes: [Double] = []
            var legacyChecksum = 0.0
            var pairedChecksum = 0.0
            let iterations = 100_000
            for round in 0..<9 {
                func runLegacy() -> Double {
                    let start = DispatchTime.now().uptimeNanoseconds
                    for index in 0..<iterations {
                        legacyChecksum += legacy.predict(features: features[index % features.count])
                        legacyChecksum += legacy.validatedConfidence
                    }
                    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                }
                func runPaired() -> Double {
                    let start = DispatchTime.now().uptimeNanoseconds
                    for index in 0..<iterations {
                        let result = paired.predictWithConfidence(features: features[index % features.count])
                        pairedChecksum += result.peak
                        pairedChecksum += result.confidence
                    }
                    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                }
                if round.isMultiple(of: 2) {
                    legacyTimes.append(runLegacy()); pairedTimes.append(runPaired())
                } else {
                    pairedTimes.append(runPaired()); legacyTimes.append(runLegacy())
                }
            }
            XCTAssertEqual(legacyChecksum, pairedChecksum)
            print(
                "PERF_METRIC name=neural_inference_separate_confidence iterations=\(iterations) median_ms=\(legacyTimes.sorted()[4]) checksum=\(legacyChecksum)"
            )
            print(
                "PERF_METRIC name=neural_inference_paired_confidence iterations=\(iterations) median_ms=\(pairedTimes.sorted()[4]) checksum=\(pairedChecksum)"
            )
        #endif
    }

    @MainActor
    private func telemetry(_ brain: ThermalNeuralBrain) -> (targetRPM: Double, prediction: Double, explanation: String)
    {
        brain.processTelemetry(
            activeBundleIDs: ["test.render"], appNames: [:], currentTemp: 60,
            cpuTemp: 65, gpuTemp: 55, cpuUsage: 0.2, predictionHorizon: 300,
            isOnBattery: false, minRPM: 2000, maxRPM: 6000, systemThermalPressure: .nominal,
            now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @MainActor
    private func assertEvidenceMatchesCurrentModel(_ brain: ThermalNeuralBrain) throws {
        let evidence = try XCTUnwrap(brain.evaluationEvidence(initialTemperature: 60))
        let modelPeak = brain.neuralNetwork.predictReadOnly(features: evidence.features)
        XCTAssertEqual(evidence.predictedPeak, max(60, modelPeak))
        XCTAssertEqual(evidence.trainingSampleCount, brain.neuralNetwork.trainingSampleCount)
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
        model.trainingSampleCount = 52
        model.meanSquaredError = 0.0049
        return model
    }
}
