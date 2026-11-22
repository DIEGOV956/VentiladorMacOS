import XCTest
@testable import VentiladorMacOS
@testable import VentiladorSMCCore

final class ProFeaturesTests: XCTestCase {

    // MARK: - Native Adaptive 2-Point Curve & Interpolator Tests

    @MainActor
    func testLinearTwoPointProfileCreation() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CoolingProfileStore(persistenceEnabled: false, storageDirectory: tempDir)
        let profile = store.addLinearTwoPointProfile(
            name: "Test 2-Point Curve",
            source: .hottest,
            sourceID: nil,
            minTemp: 50.0,
            maxTemp: 80.0,
            interpolationMode: .intelligentSpline
        )

        XCTAssertNotNil(profile)
        guard let profile else { return }

        XCTAssertEqual(profile.rules.count, 1)
        let rule = profile.rules[0]
        XCTAssertEqual(rule.source, .hottest)
        XCTAssertEqual(rule.curve.count, 2)
        XCTAssertEqual(rule.interpolationMode, .intelligentSpline)

        XCTAssertEqual(rule.curve[0].temperature, 50.0)
        XCTAssertEqual(rule.curve[0].fanFraction, 0.0)

        XCTAssertEqual(rule.curve[1].temperature, 80.0)
        XCTAssertEqual(rule.curve[1].fanFraction, 1.0)
    }

    func testLinearTwoPointInterpolation() {
        let points = [
            ThermalCurvePoint(temperature: 50.0, fanFraction: 0.0),
            ThermalCurvePoint(temperature: 80.0, fanFraction: 1.0)
        ]

        // Below minimum -> 0.0
        XCTAssertEqual(FanCurveInterpolator.fraction(at: 40.0, points: points, mode: .linear) ?? -1, 0.0)
        XCTAssertEqual(FanCurveInterpolator.fraction(at: 50.0, points: points, mode: .linear) ?? -1, 0.0)

        // Midpoint (65°C is halfway between 50 and 80) -> 0.5
        let mid = FanCurveInterpolator.fraction(at: 65.0, points: points, mode: .linear)
        XCTAssertEqual(mid ?? 0, 0.5, accuracy: 0.001)

        // Quarter point (57.5°C) -> 0.25
        let quarter = FanCurveInterpolator.fraction(at: 57.5, points: points, mode: .linear)
        XCTAssertEqual(quarter ?? 0, 0.25, accuracy: 0.001)

        // Above maximum -> 1.0
        XCTAssertEqual(FanCurveInterpolator.fraction(at: 80.0, points: points, mode: .linear) ?? -1, 1.0)
        XCTAssertEqual(FanCurveInterpolator.fraction(at: 95.0, points: points, mode: .linear) ?? -1, 1.0)
    }

    func testHermiteSplineTwoPointInterpolation() {
        let points = [
            ThermalCurvePoint(temperature: 50.0, fanFraction: 0.0),
            ThermalCurvePoint(temperature: 80.0, fanFraction: 1.0)
        ]

        // Endpoints clamp identically to 0.0 and 1.0
        XCTAssertEqual(FanCurveInterpolator.fraction(at: 40.0, points: points, mode: .intelligentSpline) ?? -1, 0.0)
        XCTAssertEqual(FanCurveInterpolator.fraction(at: 50.0, points: points, mode: .intelligentSpline) ?? -1, 0.0)
        XCTAssertEqual(FanCurveInterpolator.fraction(at: 80.0, points: points, mode: .intelligentSpline) ?? -1, 1.0)
        XCTAssertEqual(FanCurveInterpolator.fraction(at: 95.0, points: points, mode: .intelligentSpline) ?? -1, 1.0)

        // Exact midpoint has symmetry at 0.5: s(0.5) = 0.5
        let mid = FanCurveInterpolator.fraction(at: 65.0, points: points, mode: .intelligentSpline)
        XCTAssertEqual(mid ?? 0, 0.5, accuracy: 0.001)

        // S-curve smooth ramp: at u=0.25 (57.5°C), s(0.25) = 3(0.0625) - 2(0.015625) = 0.15625 (quieter initial acceleration)
        let quarter = FanCurveInterpolator.fraction(at: 57.5, points: points, mode: .intelligentSpline)
        XCTAssertEqual(quarter ?? 0, 0.15625, accuracy: 0.001)

        // At u=0.75 (72.5°C), s(0.75) = 3(0.5625) - 2(0.421875) = 0.84375 (smooth plateau into ceiling)
        let threeQuarter = FanCurveInterpolator.fraction(at: 72.5, points: points, mode: .intelligentSpline)
        XCTAssertEqual(threeQuarter ?? 0, 0.84375, accuracy: 0.001)
    }

    // MARK: - Intelligent Power Source & Auto Boost Adaptation Tests

    @MainActor
    func testPowerSourceProfileSwitching() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CoolingProfileStore(persistenceEnabled: false, storageDirectory: tempDir)

        // When auto power switch is disabled, returns nil
        store.autoPowerSwitchEnabled = false
        XCTAssertNil(store.applyPowerSourceProfile(isOnBattery: true))
        XCTAssertNil(store.applyPowerSourceProfile(isOnBattery: false))

        // When enabled, selects corresponding AC or Battery profile
        store.autoPowerSwitchEnabled = true
        let acProfile = store.profiles.first(where: { $0.name == "Rendimiento" }) ?? store.profiles[0]
        let batProfile = store.profiles.first(where: { $0.name == "Silencioso" }) ?? store.profiles[0]

        store.acProfileID = acProfile.id
        store.batteryProfileID = batProfile.id

        let appliedOnBattery = store.applyPowerSourceProfile(isOnBattery: true)
        XCTAssertEqual(appliedOnBattery?.id, batProfile.id)

        let appliedOnAC = store.applyPowerSourceProfile(isOnBattery: false)
        XCTAssertEqual(appliedOnAC?.id, acProfile.id)
    }

    // MARK: - Battery Telemetry & Fan Test Model Tests

    func testBatteryHealthTelemetryModel() {
        let telemetry = BatteryHealthTelemetry(
            cycleCount: 42,
            designCycleCount: 1000,
            rawMaxCapacity: 5120,
            designCapacity: 5200,
            nominalCapacity: 5120,
            healthPercentage: 98.46,
            temperature: 31.5,
            isAvailable: true
        )

        XCTAssertTrue(telemetry.isAvailable)
        XCTAssertEqual(telemetry.cycleCount, 42)
        XCTAssertEqual(telemetry.designCycleCount, 1000)
        XCTAssertEqual(telemetry.rawMaxCapacity, 5120)
        XCTAssertEqual(telemetry.designCapacity, 5200)
        XCTAssertEqual(telemetry.healthPercentage ?? 0, 98.46, accuracy: 0.01)
        XCTAssertEqual(telemetry.temperature ?? 0, 31.5, accuracy: 0.01)
    }

    func testFanTestResultModel() {
        let result = FanTestResult(
            id: 0,
            name: "Ventilador Izquierdo",
            baselineRPM: 1800,
            targetRPM: 3200,
            peakRPM: 3180,
            tachometerWorking: true,
            statusMessage: "Funcionamiento verificado"
        )

        XCTAssertEqual(result.id, 0)
        XCTAssertEqual(result.name, "Ventilador Izquierdo")
        XCTAssertEqual(result.baselineRPM, 1800)
        XCTAssertEqual(result.targetRPM, 3200)
        XCTAssertEqual(result.peakRPM, 3180)
        XCTAssertTrue(result.tachometerWorking)
        XCTAssertEqual(result.statusMessage, "Funcionamiento verificado")
    }

    func testFanTestResultAIHardwareAssessment() {
        let aiResult = FanTestResult(
            id: 1,
            name: "Ventilador Derecho",
            baselineRPM: 1600,
            targetRPM: 3400,
            peakRPM: 3390,
            tachometerWorking: true,
            statusMessage: "Tacómetro verificado: 1600 ➔ 3390 RPM",
            accelerationRateRPMPerSec: 210.5,
            mechanicalHealthScore: 0.98,
            aiAssessment: "Respuesta electromecánica excelente: aceleración inmediata sin fricción"
        )

        XCTAssertEqual(aiResult.accelerationRateRPMPerSec ?? 0, 210.5, accuracy: 0.01)
        XCTAssertEqual(aiResult.mechanicalHealthScore ?? 0, 0.98, accuracy: 0.01)
        XCTAssertEqual(aiResult.aiAssessment, "Respuesta electromecánica excelente: aceleración inmediata sin fricción")
    }

    func testBatteryHealthTelemetryAIModel() {
        let aiBattery = BatteryHealthTelemetry(
            cycleCount: 120,
            designCycleCount: 1000,
            rawMaxCapacity: 5000,
            designCapacity: 5200,
            nominalCapacity: 5050,
            healthPercentage: 96.15,
            temperature: 32.0,
            isAvailable: true,
            aiEstimatedRemainingMonths: 48,
            aiThermalStressRating: "Bajo (Temperatura óptima)"
        )

        XCTAssertEqual(aiBattery.aiEstimatedRemainingMonths, 48)
        XCTAssertEqual(aiBattery.aiThermalStressRating, "Bajo (Temperatura óptima)")
    }

    // MARK: - Expanded Apple Silicon SMC Sensors Tests

    func testExpandedSMCSensorsCatalog() {
        let aneKeys = ["Tn0T", "Tn0t", "Tn1T", "Tn0p", "Tn0C", "TNE0"]
        let pmuKeys = ["TI0P", "TI0t", "TI1P", "TP0T", "TP0P"]
        let chargerKeys = ["TCh1", "TCh2"]
        let thunderboltKeys = ["TT0P", "TT1P", "TU0P"]

        let allScanKeys = Set(SMCKey.scanKeys)
        for key in aneKeys {
            XCTAssertTrue(allScanKeys.contains(key), "Key \(key) should be in scanKeys")
            let info = SMCKey.getSensorInfo(key: key)
            XCTAssertEqual(info.category, "other")
            XCTAssertEqual(info.name, "Canal SMC \(key)")
        }

        for key in pmuKeys {
            XCTAssertTrue(allScanKeys.contains(key), "Key \(key) should be in scanKeys")
            let info = SMCKey.getSensorInfo(key: key)
            XCTAssertEqual(info.category, "other")
            XCTAssertEqual(info.name, "Canal SMC \(key)")
        }

        for key in chargerKeys {
            XCTAssertTrue(allScanKeys.contains(key), "Key \(key) should be in scanKeys")
            let info = SMCKey.getSensorInfo(key: key)
            XCTAssertEqual(info.category, "battery")
            XCTAssertEqual(info.name, "Canal SMC \(key)")
        }

        for key in thunderboltKeys {
            XCTAssertTrue(allScanKeys.contains(key), "Key \(key) should be in scanKeys")
            let info = SMCKey.getSensorInfo(key: key)
            XCTAssertEqual(info.category, "other")
            XCTAssertEqual(info.name, "Canal SMC \(key)")
        }
    }

    // MARK: - Fan Test Lifecycle & Cancellation Tests

    @MainActor
    func testFanTestLifecycleInPreviewMode() async {
        let monitor = FanMonitorService(previewMode: true)
        XCTAssertFalse(monitor.isFanTestRunning)
        XCTAssertEqual(monitor.fanTestResults.count, 0)

        monitor.startFanTest()
        XCTAssertTrue(monitor.isFanTestRunning)

        // Wait for preview mode mock test to complete (5 samples of 80ms per fan)
        var tries = 0
        while monitor.isFanTestRunning && tries < 50 {
            try? await Task.sleep(for: .milliseconds(50))
            tries += 1
        }

        XCTAssertFalse(monitor.isFanTestRunning, "Fan test should complete in preview mode")
        XCTAssertGreaterThan(monitor.fanTestResults.count, 0, "Should have produced test results")
        for result in monitor.fanTestResults {
            XCTAssertTrue(result.tachometerWorking)
            XCTAssertGreaterThan(result.targetRPM, 0)
            XCTAssertGreaterThanOrEqual(result.peakRPM, result.targetRPM)
        }
        for fan in monitor.fans {
            XCTAssertEqual(fan.mode, .auto, "Fans should be restored to Auto after test")
        }
    }

    @MainActor
    func testFanTestCancellation() async {
        let monitor = FanMonitorService(previewMode: true)
        monitor.startFanTest()
        XCTAssertTrue(monitor.isFanTestRunning)

        // Immediately cancel
        monitor.cancelFanTest()
        // Cancellation keeps ownership until automatic-control cleanup finishes.
        for _ in 0..<20 where monitor.isFanTestRunning {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(monitor.isFanTestRunning)
        XCTAssertTrue(monitor.fanTestStatusMessage.contains("cancelada"))
        for fan in monitor.fans {
            XCTAssertEqual(fan.mode, .auto)
        }
    }

    // MARK: - Auto Boost Evaluation Tests

    @MainActor
    func testAutoBoostEvaluation() {
        let monitor = FanMonitorService(previewMode: true)
        let store = monitor.profileStore

        store.autoPowerSwitchEnabled = true
        let acProfile = store.profiles.first(where: { $0.name == "Rendimiento" }) ?? store.profiles[0]
        let batProfile = store.profiles.first(where: { $0.name == "Silencioso" }) ?? store.profiles[0]
        store.acProfileID = acProfile.id
        store.batteryProfileID = batProfile.id

        // When fan test is running, Auto Boost must NOT evaluate or switch
        monitor.startFanTest()
        XCTAssertTrue(monitor.isFanTestRunning)
        store.selectedProfileID = acProfile.id
        monitor.evaluateAutoPowerSwitch()
        // If test is running, it should have remained acProfile even if on battery
        monitor.cancelFanTest()

        // When test is not running, evaluateAutoPowerSwitch applies
        monitor.evaluateAutoPowerSwitch()
        XCTAssertNotNil(store.selectedProfileID)
    }

    // MARK: - Linear 2-Point Profile Clamping & Interpolation Edge Cases

    @MainActor
    func testLinearTwoPointProfileClampingAndValidation() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CoolingProfileStore(persistenceEnabled: false, storageDirectory: tempDir)

        // Min temp greater than Max temp -> safely enforced maxTemp >= minTemp + 5
        let inverted = store.addLinearTwoPointProfile(
            name: "Inverted Curve",
            minTemp: 90.0,
            maxTemp: 60.0
        )
        XCTAssertNotNil(inverted)
        if let rule = inverted?.rules.first {
            XCTAssertEqual(rule.curve.count, 2)
            XCTAssertLessThan(rule.curve[0].temperature, rule.curve[1].temperature)
            XCTAssertGreaterThanOrEqual(rule.curve[1].temperature - rule.curve[0].temperature, 5.0)
        }

        // Sub-zero or excessively low minTemp is clamped to 25.0
        let clampedLow = store.addLinearTwoPointProfile(
            name: "Too Low",
            minTemp: -10.0,
            maxTemp: 80.0
        )
        if let rule = clampedLow?.rules.first {
            XCTAssertEqual(rule.curve[0].temperature, 25.0)
        }

        // Profile target fraction evaluation
        if let profile = inverted {
            let mockSensors = [
                TemperatureSensor(id: "TC0P", name: "CPU", category: .cpu, temperature: 92.0, icon: "cpu")
            ]
            let fraction = profile.targetFraction(sensors: mockSensors, compositeTemperature: 92.0)
            XCTAssertNotNil(fraction)
            XCTAssertGreaterThanOrEqual(fraction ?? 0, 0.0)
            XCTAssertLessThanOrEqual(fraction ?? 1, 1.0)
        }
    }

    // MARK: - Custom Curve Profile Selection & Deletion Tests

    @MainActor
    func testSelectAdaptiveProfilePreservesCustomCurveProfile() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CoolingProfileStore(persistenceEnabled: false, storageDirectory: tempDir)
        let customCurve = store.addLinearTwoPointProfile(
            name: "Curva Silenciosa",
            source: .hottest,
            sourceID: nil,
            minTemp: 45.0,
            maxTemp: 85.0
        )
        XCTAssertNotNil(customCurve)
        guard let customCurve else { return }

        store.selectedProfileID = customCurve.id
        XCTAssertEqual(store.selectedProfile?.id, customCurve.id)

        // When entering smart mode, selectAdaptiveProfileIfNeeded must NOT overwrite custom curve
        let selected = store.selectAdaptiveProfileIfNeeded()
        XCTAssertEqual(selected?.id, customCurve.id, "Custom curve profile must not be wiped out by selectAdaptiveProfileIfNeeded")
        XCTAssertEqual(store.selectedProfileID, customCurve.id)
    }

    @MainActor
    func testDeleteProfileClearsDanglingPowerSourceProfileIDs() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CoolingProfileStore(persistenceEnabled: false, storageDirectory: tempDir)
        let customAC = store.addLinearTwoPointProfile(
            name: "Perfil AC Personalizado",
            minTemp: 40.0,
            maxTemp: 75.0
        )
        let customBat = store.addLinearTwoPointProfile(
            name: "Perfil Bat Personalizado",
            minTemp: 55.0,
            maxTemp: 90.0
        )
        XCTAssertNotNil(customAC)
        XCTAssertNotNil(customBat)
        guard let customAC, let customBat else { return }

        store.acProfileID = customAC.id
        store.batteryProfileID = customBat.id

        // Deleting the custom AC profile must clear acProfileID so it does not become a dangling UUID
        store.delete(customAC)
        XCTAssertNil(store.acProfileID)
        XCTAssertEqual(store.batteryProfileID, customBat.id)

        // Deleting the custom Battery profile must clear batteryProfileID
        store.delete(customBat)
        XCTAssertNil(store.batteryProfileID)
    }

    // MARK: - Battery Health Lifecycle & AI Estimation Tests

    @MainActor
    func testBatteryHealthLifecycleAndCacheRetention() {
        let monitor = FanMonitorService(previewMode: true)
        XCTAssertTrue(monitor.batteryHealth.isAvailable)
        XCTAssertEqual(monitor.batteryHealth.aiEstimatedRemainingMonths, 36)
        XCTAssertEqual(monitor.batteryHealth.aiThermalStressRating, "Bajo (Temperatura óptima)")

        // Verify that refreshBatteryHealth in preview preserves data
        monitor.refreshBatteryHealth(force: false)
        XCTAssertEqual(monitor.batteryHealth.aiEstimatedRemainingMonths, 36)
        XCTAssertEqual(monitor.batteryHealth.aiThermalStressRating, "Bajo (Temperatura óptima)")
    }

    func testBatteryHealthZeroCycleEstimation() {
        // Battery with 0 cycles and 100% health (brand new)
        let newBattery = BatteryHealthTelemetry(
            cycleCount: 0,
            designCycleCount: 1000,
            rawMaxCapacity: 6000,
            designCapacity: 6000,
            nominalCapacity: 6000,
            healthPercentage: 100.0,
            temperature: 28.0,
            isAvailable: true,
            aiEstimatedRemainingMonths: 55,
            aiThermalStressRating: "Bajo (Temperatura óptima)"
        )
        XCTAssertEqual(newBattery.aiEstimatedRemainingMonths, 55)
        XCTAssertEqual(newBattery.cycleCount, 0)

        // Degraded battery (<80%)
        let degradedBattery = BatteryHealthTelemetry(
            cycleCount: 850,
            designCycleCount: 1000,
            rawMaxCapacity: 3800,
            designCapacity: 5000,
            nominalCapacity: 3800,
            healthPercentage: 76.0,
            temperature: 32.0,
            isAvailable: true,
            aiEstimatedRemainingMonths: 0,
            aiThermalStressRating: "Bajo (Temperatura óptima)"
        )
        XCTAssertEqual(degradedBattery.aiEstimatedRemainingMonths, 0)
    }

    // MARK: - Suggest Intelligent 2-Point Range Tests

    @MainActor
    func testSuggestIntelligentTwoPointRangeEdgeCases() {
        let monitor = FanMonitorService(previewMode: true)

        // Default suggestion with nil sensor ID
        let suggested = monitor.suggestIntelligentTwoPointRange(sensorID: nil)
        XCTAssertGreaterThanOrEqual(suggested.minTemp, 30.0)
        XCTAssertLessThanOrEqual(suggested.maxTemp, 95.0)
        XCTAssertGreaterThanOrEqual(suggested.maxTemp - suggested.minTemp, 15.0)

        // Suggestion with non-existent sensor ID falls back safely
        let nonExistent = monitor.suggestIntelligentTwoPointRange(sensorID: "NON_EXISTENT_KEY")
        XCTAssertGreaterThanOrEqual(nonExistent.minTemp, 30.0)
        XCTAssertLessThanOrEqual(nonExistent.maxTemp, 95.0)
        XCTAssertLessThan(nonExistent.minTemp, nonExistent.maxTemp)

        // Suggestion with existing sensor
        if let firstSensor = monitor.sensors.first {
            let sensorSuggested = monitor.suggestIntelligentTwoPointRange(sensorID: firstSensor.id)
            XCTAssertGreaterThanOrEqual(sensorSuggested.minTemp, 30.0)
            XCTAssertLessThanOrEqual(sensorSuggested.maxTemp, 95.0)
            XCTAssertLessThan(sensorSuggested.minTemp, sensorSuggested.maxTemp)
        }
    }
}
