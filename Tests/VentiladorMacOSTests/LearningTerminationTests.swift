import AppKit
import XCTest

@testable import VentiladorMacOS

final class LearningTerminationTests: XCTestCase {
    @MainActor
    func testTerminationPersistsPartialStatisticalAndNeuralObservationBeforeNotificationReturns() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
        engine.isEnabled = true
        observePartialWindow(engine, startingAt: fixture.start)
        XCTAssertEqual(engine.modelSampleCount, 0)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
        XCTAssertTrue(engine.sortedProfiles.isEmpty)
        let center = NotificationCenter()
        let observer = LearningTerminationObserver(
            learningEngine: engine,
            notificationCenter: center,
            now: { fixture.start.addingTimeInterval(35) }
        )

        withExtendedLifetime(observer) {
            center.post(name: NSApplication.willTerminateNotification, object: nil)
        }

        // No await, queued task or run-loop turn may be needed to read these
        // finalized observations: the process can exit as soon as post returns.
        let neuralURL = fixture.directory.appendingPathComponent("neural_weights.json")
        let persistedNeural = try NeuralModelPersistencePolicy.readValidatedSnapshot(from: neuralURL).model
        XCTAssertEqual(persistedNeural.trainingSampleCount, 1)
        let restarted = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
        XCTAssertEqual(restarted.modelSampleCount, 1)
        XCTAssertEqual(restarted.neuralBrain.neuralNetwork.trainingSampleCount, 1)
        let profile = try XCTUnwrap(restarted.sortedProfiles.first)
        XCTAssertEqual(profile.id, "test.termination")
        XCTAssertEqual(profile.observationCount, 1)
        XCTAssertEqual(profile.avgPeakTemp, 80)
        XCTAssertEqual(profile.avgTimeToHeat, 30)
        XCTAssertFalse(engine.learningActivity.isObserving)
    }

    @MainActor
    func testReleasingTerminationObserverDoesNotFinalizeAnActiveEngine() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let engine = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
        engine.isEnabled = true
        observePartialWindow(engine, startingAt: fixture.start)
        let center = NotificationCenter()
        var observer: LearningTerminationObserver? = LearningTerminationObserver(
            learningEngine: engine,
            notificationCenter: center,
            now: { fixture.start.addingTimeInterval(35) }
        )
        XCTAssertNotNil(observer)
        observer = nil

        center.post(name: NSApplication.willTerminateNotification, object: nil)

        XCTAssertTrue(engine.learningActivity.isObserving)
        XCTAssertEqual(engine.modelSampleCount, 0)
        XCTAssertEqual(engine.neuralBrain.neuralNetwork.trainingSampleCount, 0)
        let restarted = AdaptiveLearningEngine(storageDirectory: fixture.directory, preferences: fixture.preferences)
        XCTAssertEqual(restarted.modelSampleCount, 0)
        XCTAssertTrue(restarted.sortedProfiles.isEmpty)
    }

    @MainActor
    private func observePartialWindow(_ engine: AdaptiveLearningEngine, startingAt start: Date) {
        for (seconds, temperature) in [(0.0, 55.0), (30.0, 80.0)] {
            engine.update(
                activeBundleIDs: ["test.termination"],
                appNames: ["test.termination": "Termination fixture"],
                currentTemp: temperature,
                currentRPM: 3_000,
                minRPM: 2_000,
                maxRPM: 6_000,
                isOnBattery: false,
                isControllerActive: false,
                cpuTemperature: temperature,
                gpuTemperature: temperature - 5,
                now: start.addingTimeInterval(seconds),
                cpuUsageOverride: 0.4
            )
        }
    }

    @MainActor
    private struct Fixture {
        let directory: URL
        let preferences: UserDefaults
        let suite = UUID().uuidString
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            preferences = UserDefaults(suiteName: suite)!
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
            preferences.removePersistentDomain(forName: suite)
        }
    }
}
