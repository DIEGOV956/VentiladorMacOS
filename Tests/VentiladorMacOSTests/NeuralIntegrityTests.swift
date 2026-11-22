import XCTest
@testable import VentiladorMacOS

final class NeuralIntegrityTests: XCTestCase {
    func testDecodedFiniteModelRejectsEveryMalformedParameterShape() throws {
        let corruptions: [(inout ThermalNeuralNetwork) -> Void] = [
            { $0.layer1.biases = [] },
            { $0.layer1.weights[0].removeLast() },
            { $0.layer2.weights.removeLast() },
            { $0.layer2.weightMomentum = [] },
            { $0.layer3.weightMomentum[0].append(0) },
            { $0.layer3.biasMomentum = [] }
        ]

        for corrupt in corruptions {
            var model = ThermalNeuralNetwork()
            corrupt(&model)
            let data = try JSONEncoder().encode(model)
            let decoded = try JSONDecoder().decode(ThermalNeuralNetwork.self, from: data)

            XCTAssertTrue(decoded.layer1.isFinite)
            XCTAssertTrue(decoded.layer2.isFinite)
            XCTAssertTrue(decoded.layer3.isFinite)
            XCTAssertFalse(decoded.isHealthy)
        }
    }

    func testPredictionRestoresExactArchitectureBeforeUsingCorruptBiases() {
        var model = ThermalNeuralNetwork()
        model.layer1.biases = []

        let predicted = model.predict(features: Array(repeating: 0.5, count: 10))

        XCTAssertTrue(predicted.isFinite)
        XCTAssertTrue((30...115).contains(predicted))
        XCTAssertTrue(model.isHealthy)
        XCTAssertTrue(model.layer1.hasValidShape(numInputs: 10, numOutputs: 16))
        XCTAssertTrue(model.layer2.hasValidShape(numInputs: 16, numOutputs: 8))
        XCTAssertTrue(model.layer3.hasValidShape(numInputs: 8, numOutputs: 1))
    }

    func testReadOnlyPredictionUsesFallbackForMalformedModel() {
        var model = ThermalNeuralNetwork()
        model.layer3.biasMomentum = []

        XCTAssertEqual(model.predictReadOnly(features: Array(repeating: 0.5, count: 10)), 55)
        XCTAssertFalse(model.isHealthy)
    }

    func testTrainingRecoversBeforeIndexingIncompleteMomentum() {
        var model = ThermalNeuralNetwork()
        model.layer2.weightMomentum = []
        model.layer3.weights[0].append(0)

        model.train(features: Array(repeating: 0.5, count: 10), targetTempCelsius: 70)

        XCTAssertTrue(model.isHealthy)
        XCTAssertEqual(model.trainingSampleCount, 1)
        XCTAssertTrue(model.meanSquaredError.isFinite)
    }

    func testLayerForwardAndSanitizeRejectInconsistentShapes() {
        var layer = NeuralDenseLayer(numInputs: 10, numOutputs: 16)
        layer.biases = []
        let inputs = Array(repeating: 0.5, count: 10)

        let output = layer.forward(inputs: inputs)
        XCTAssertTrue(output.raw.isEmpty)
        XCTAssertTrue(output.activated.isEmpty)
        XCTAssertTrue(layer.forwardActivated(inputs: inputs).isEmpty)

        layer.sanitize(numInputs: 10, numOutputs: 16)

        XCTAssertTrue(layer.hasValidShape(numInputs: 10, numOutputs: 16))
        XCTAssertEqual(layer.forwardActivated(inputs: inputs).count, 16)
    }

    func testTrainingRecoversFromOverflowingAndNegativeSampleCounters() {
        for count in [Int.max, -1] {
            var model = ThermalNeuralNetwork()
            model.trainingSampleCount = count
            XCTAssertFalse(model.isHealthy)

            model.train(features: Array(repeating: 0.5, count: 10), targetTempCelsius: 70)

            XCTAssertTrue(model.isHealthy)
            XCTAssertEqual(model.trainingSampleCount, 1)
        }
    }

    func testTrainingRestoresInvalidSchemaAndScalarParameters() {
        let corruptions: [(inout ThermalNeuralNetwork) -> Void] = [
            { $0.schemaVersion = 3 },
            { $0.learningRate = .nan },
            { $0.learningRate = .infinity },
            { $0.learningRate = 0 },
            { $0.learningRate = -0.1 },
            { $0.learningRate = 1e100 },
            { $0.momentum = .nan },
            { $0.momentum = .infinity },
            { $0.momentum = -0.1 },
            { $0.momentum = 1 },
            { $0.weightDecay = .nan },
            { $0.weightDecay = .infinity },
            { $0.weightDecay = -0.1 },
            { $0.weightDecay = 1e100 },
            { $0.gradientClipThreshold = .nan },
            { $0.gradientClipThreshold = .infinity },
            { $0.gradientClipThreshold = 0 },
            { $0.gradientClipThreshold = -1 },
            { $0.gradientClipThreshold = 1e100 }
        ]

        for corrupt in corruptions {
            var model = ThermalNeuralNetwork()
            corrupt(&model)
            XCTAssertFalse(model.isHealthy)

            model.train(features: Array(repeating: 0.5, count: 10), targetTempCelsius: 70)

            XCTAssertTrue(model.isHealthy)
            XCTAssertEqual(model.schemaVersion, ThermalNeuralNetwork.currentSchemaVersion)
            XCTAssertEqual(model.trainingSampleCount, 1)
        }
    }

    func testStructuralRecoveryPreservesValidTrainingParameters() {
        var model = ThermalNeuralNetwork()
        model.learningRate = 0.01
        model.momentum = 0.5
        model.weightDecay = 0
        model.gradientClipThreshold = 2
        model.layer1.biases = []

        model.resetToHealthyDefaults()

        XCTAssertTrue(model.isHealthy)
        XCTAssertEqual(model.learningRate, 0.01)
        XCTAssertEqual(model.momentum, 0.5)
        XCTAssertEqual(model.weightDecay, 0)
        XCTAssertEqual(model.gradientClipThreshold, 2)
    }

    func testNeuralModelReadRejectsOversizedFilesBeforeDecoding() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("NeuralIntegrity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("neural_weights.json")
        let healthyData = try JSONEncoder().encode(ThermalNeuralNetwork())
        try healthyData.write(to: url)
        XCTAssertEqual(try NeuralModelPersistencePolicy.readData(from: url), healthyData)

        try Data(repeating: 0, count: NeuralModelPersistencePolicy.maximumBytes + 1).write(to: url)
        XCTAssertThrowsError(try NeuralModelPersistencePolicy.readData(from: url))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
