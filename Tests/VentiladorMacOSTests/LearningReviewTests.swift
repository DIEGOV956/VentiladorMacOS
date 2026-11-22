import XCTest
@testable import VentiladorMacOS

final class LearningReviewTests: XCTestCase {
    func testPredictiveBudgetSanitizesTheMinimumBeforeScaling() {
        for minimum in [Double.nan, .infinity, -.infinity, -500] {
            let rpm = PredictiveCoolingPolicy.budgetedRPM(
                4_000,
                minimumRPM: minimum,
                maximumRPM: 6_000,
                budgetFraction: 0.5
            )
            XCTAssertEqual(rpm, 2_000)
            XCTAssertTrue(rpm.isFinite)
        }
    }

    @MainActor
    func testContinuousWorkloadRetainsHeatSoakAcrossLearningCheckpoints() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        var profile = AppThermalProfile(id: "test.steam.game", displayName: "Test Game")
        profile.observationCount = 1
        profile.confidence = 0.1
        profile.avgPeakTemp = 65
        profile.avgTimeToHeat = 300
        profile.avgRPMNeeded = 5_500
        profile.recommendedPreRampRPM = 5_500
        engine.sortedProfiles = [profile]
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var beforeHeatSoak: Double?

        for seconds in stride(from: 0, through: 780, by: 30) {
            engine.update(
                activeBundleIDs: [profile.id], appNames: [profile.id: profile.displayName],
                currentTemp: 65, currentRPM: 5_500, minRPM: 2_000, maxRPM: 6_000,
                isOnBattery: false, isControllerActive: false,
                now: start.addingTimeInterval(Double(seconds)), cpuUsageOverride: 0.2
            )
            if seconds == 480 {
                beforeHeatSoak = engine.activePrediction?.recommendedPreRampRPM
            }
        }

        let previousRPM = try XCTUnwrap(beforeHeatSoak)
        let prediction = try XCTUnwrap(engine.activePrediction)
        XCTAssertEqual(engine.modelSampleCount, 2)
        XCTAssertEqual(engine.learningActivity.longestObservationDuration, 180)
        XCTAssertGreaterThan(prediction.recommendedPreRampRPM, previousRPM * 1.09)
        XCTAssertLessThanOrEqual(prediction.recommendedPreRampRPM, 6_000)
        XCTAssertTrue(prediction.explanation.contains("saturación térmica"))

        engine.update(
            activeBundleIDs: [], appNames: [:], currentTemp: 65, currentRPM: 5_500,
            minRPM: 2_000, maxRPM: 6_000, isOnBattery: false, isControllerActive: false,
            now: start.addingTimeInterval(810), cpuUsageOverride: 0.2
        )
        engine.update(
            activeBundleIDs: [profile.id], appNames: [profile.id: profile.displayName],
            currentTemp: 65, currentRPM: 5_500, minRPM: 2_000, maxRPM: 6_000,
            isOnBattery: false, isControllerActive: false,
            now: start.addingTimeInterval(840), cpuUsageOverride: 0.2
        )
        XCTAssertFalse(try XCTUnwrap(engine.activePrediction).explanation.contains("saturación térmica"))
    }

    @MainActor
    func testHeatSoakRecommendationNeverExceedsPhysicalMaximum() throws {
        let engine = AdaptiveLearningEngine(persistenceEnabled: false)
        let id = "test.steam.game"
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for seconds in stride(from: 0, through: 780, by: 30) {
            engine.update(
                activeBundleIDs: [id], appNames: [id: "Test Game"],
                currentTemp: 88, currentRPM: 6_000, minRPM: 2_000, maxRPM: 6_000,
                isOnBattery: false, isControllerActive: false,
                now: start.addingTimeInterval(Double(seconds)), cpuUsageOverride: 0.2
            )
        }
        XCTAssertEqual(try XCTUnwrap(engine.activePrediction).recommendedPreRampRPM, 6_000)
    }

    @MainActor
    func testCriticalCPUTemperatureBypassesNeuralRPMSmoothing() {
        let brain = ThermalNeuralBrain(persistenceEnabled: false)
        let initial = brain.processTelemetry(
            activeBundleIDs: [], appNames: [:], currentTemp: 50, cpuTemp: 50, gpuTemp: 45,
            cpuUsage: 0.1, predictionHorizon: 0, isOnBattery: false, minRPM: 2_000, maxRPM: 6_000,
            systemThermalPressure: .nominal
        )
        XCTAssertLessThan(initial.targetRPM, 6_000)
        let critical = brain.processTelemetry(
            activeBundleIDs: [], appNames: [:], currentTemp: 85, cpuTemp: 95, gpuTemp: 75,
            cpuUsage: 0.1, predictionHorizon: 30, isOnBattery: false, minRPM: 2_000, maxRPM: 6_000,
            systemThermalPressure: .nominal
        )
        XCTAssertEqual(critical.targetRPM, 6_000)
    }

    func testForecastHorizonIncludesElapsedTimeSinceLatestSample() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let history: [(date: Date, temperature: Double)] = [
            (now.addingTimeInterval(-60), 40),
            (now.addingTimeInterval(-50), 45),
            (now.addingTimeInterval(-40), 50),
            (now.addingTimeInterval(-30), 55)
        ]
        let forecast = try XCTUnwrap(LinearRegressionForecaster.predict(
            history: history, secondsAhead: 30, now: now
        ))
        XCTAssertEqual(forecast.predictedTemp, 85, accuracy: 1e-8)
        let thresholdTime = try XCTUnwrap(LinearRegressionForecaster.secondsToThreshold(
            history: history, threshold: 75, now: now
        ))
        XCTAssertEqual(thresholdTime, 10, accuracy: 1e-8)
    }
}
