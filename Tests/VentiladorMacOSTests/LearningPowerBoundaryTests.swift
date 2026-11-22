import XCTest
@testable import VentiladorMacOS

@MainActor
final class LearningPowerBoundaryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testPowerSourceGuardDiscardsMixedWindowsBeforeAddingTransitionSample() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        var expectedNetwork = engine.neuralBrain.neuralNetwork
        var expectedRegressor = OnlineThermalRegressor()
        for seconds in stride(from: 0, through: 120, by: 30) {
            sample(engine, seconds: seconds, onBattery: false, temperature: 60)
        }
        sample(engine, seconds: 150, onBattery: true, temperature: 90)
        XCTAssertEqual(engine.modelSampleCount, 0)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
        XCTAssertTrue(engine.sortedProfiles.isEmpty)
        let fraction = try XCTUnwrap(engine.neuralBrain.currentWorkload).category.targetPreRampFraction
        for seconds in stride(from: 180, through: 450, by: 30) {
            sample(engine, seconds: seconds, onBattery: true, temperature: 95)
        }
        let hour = Calendar.current.component(.hour, from: start.addingTimeInterval(150))
        let neuralFeatures = ThermalNeuralNetwork.extractFeatures(
            startTemp: 90, cpuTemp: 77, gpuTemp: 66, cpuUsage: 0.4, durationSeconds: 300,
            hourOfDay: hour, isOnBattery: true, workloadFraction: fraction)
        XCTAssertEqual(neuralFeatures[7], 1)
        expectedNetwork.train(features: neuralFeatures, targetTempCelsius: 95)
        expectedRegressor.train(
            features: OnlineThermalRegressor.features(
                startTemperature: 90, cpuUsage: 0.4, expectedDuration: 300, hourOfDay: hour), observedPeakCelsius: 95)
        try assertModelState(engine.neuralBrain.neuralNetwork, expectedNetwork)
        try assertModelSnapshotEqual(engine.thermalRegressor, expectedRegressor)
        XCTAssertEqual(engine.sortedProfiles.first?.observationCount, 1)
    }

    func testBackToBackPowerEventsKeepCompletedLearningAndDiscardPartialLabels() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        for seconds in stride(from: 0, through: 300, by: 30) {
            sample(engine, seconds: seconds, onBattery: false, temperature: 60)
        }
        let weights = engine.neuralBrain.neuralNetwork
        let regressor = engine.thermalRegressor
        let profiles = engine.sortedProfiles
        XCTAssertEqual(engine.modelSampleCount, 1)

        // AC -> battery -> AC before any new sample: checking only the next
        // update's Boolean would miss both boundaries and retain the old label.
        engine.handlePowerSourceTransition(at: start.addingTimeInterval(315))
        engine.handlePowerSourceTransition(at: start.addingTimeInterval(330))
        engine.finishActiveObservations(at: start.addingTimeInterval(335))
        try assertModelSnapshotEqual(engine.neuralBrain.neuralNetwork, weights)
        try assertModelSnapshotEqual(engine.thermalRegressor, regressor)
        try assertModelSnapshotEqual(engine.sortedProfiles, profiles)
        XCTAssertNil(engine.activePrediction)
        XCTAssertEqual(engine.learningActivity, .idle)

        var expectedNetwork = engine.neuralBrain.neuralNetwork
        sample(engine, seconds: 345, onBattery: false, temperature: 65)
        let fraction = try XCTUnwrap(engine.neuralBrain.currentWorkload).category.targetPreRampFraction
        sample(engine, seconds: 375, onBattery: false, temperature: 70, active: false)
        let features = ThermalNeuralNetwork.extractFeatures(
            startTemp: 65, cpuTemp: 77, gpuTemp: 66, cpuUsage: 0.4, durationSeconds: 30,
            hourOfDay: Calendar.current.component(.hour, from: start.addingTimeInterval(345)),
            isOnBattery: false, workloadFraction: fraction)
        XCTAssertEqual(features[7], 0)
        expectedNetwork.train(features: features, targetTempCelsius: 70)
        try assertModelState(engine.neuralBrain.neuralNetwork, expectedNetwork)
        XCTAssertEqual(engine.modelSampleCount, 2)
        XCTAssertEqual(engine.sortedProfiles.first?.observationCount, 2)
    }

    private func sample(
        _ engine: AdaptiveLearningEngine, seconds: Int, onBattery: Bool,
        temperature: Double, active: Bool = true
    ) {
        engine.update(
            activeBundleIDs: active ? ["test.render"] : [], appNames: ["test.render": "Render"],
            currentTemp: temperature, currentRPM: 3000, minRPM: 2000, maxRPM: 6000,
            isOnBattery: onBattery, isControllerActive: false, cpuTemperature: 77, gpuTemperature: 66,
            now: start.addingTimeInterval(Double(seconds)), cpuUsageOverride: 0.4)
    }

    private func assertModelState(_ actual: ThermalNeuralNetwork, _ expected: ThermalNeuralNetwork) throws {
        try assertModelSnapshotEqual(actual, expected)
    }
}
