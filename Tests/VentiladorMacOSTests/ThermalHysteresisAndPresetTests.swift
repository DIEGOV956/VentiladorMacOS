import XCTest
@testable import VentiladorMacOS

final class ThermalHysteresisAndPresetTests: XCTestCase {

    // MARK: - Thermal Hysteresis Filter Tests

    func testThermalHysteresisInitialSample() {
        var filter = ThermalHysteresisFilter()
        let result = filter.update(rawTemperature: 50.0)
        XCTAssertEqual(result, 50.0, accuracy: 0.001)
        XCTAssertEqual(filter.filteredTemperature, 50.0)
    }

    func testThermalHysteresisSmallUpwardFluctuationSuppression() {
        var filter = ThermalHysteresisFilter(upThresholdDelta: 0.6, downThresholdDelta: 1.5)
        _ = filter.update(rawTemperature: 50.0)

        // Transient rise of +0.3°C (below 0.6°C threshold) must be held stable
        let filtered1 = filter.update(rawTemperature: 50.3)
        XCTAssertEqual(filtered1, 50.0, accuracy: 0.001)

        // Another rise to +0.5°C (still below 0.6°C threshold from baseline 50.0)
        let filtered2 = filter.update(rawTemperature: 50.5)
        XCTAssertEqual(filtered2, 50.0, accuracy: 0.001)
    }

    func testThermalHysteresisUpwardExceedingThreshold() {
        var filter = ThermalHysteresisFilter(upThresholdDelta: 0.6, downThresholdDelta: 1.5)
        _ = filter.update(rawTemperature: 50.0)

        // Rise of +0.8°C (exceeds 0.6°C threshold) must update filtered temperature
        let filtered = filter.update(rawTemperature: 50.8)
        XCTAssertEqual(filtered, 50.8, accuracy: 0.001)
    }

    func testThermalHysteresisDownwardDropSuppression() {
        var filter = ThermalHysteresisFilter(upThresholdDelta: 0.6, downThresholdDelta: 1.5)
        _ = filter.update(rawTemperature: 60.0)

        // Drop of -1.0°C (below 1.5°C down threshold) must be held to avoid audible oscillation
        let filtered1 = filter.update(rawTemperature: 59.0)
        XCTAssertEqual(filtered1, 60.0, accuracy: 0.001)

        // Drop of -1.4°C (still below 1.5°C threshold)
        let filtered2 = filter.update(rawTemperature: 58.6)
        XCTAssertEqual(filtered2, 60.0, accuracy: 0.001)
    }

    func testThermalHysteresisDownwardDropExceedingThreshold() {
        var filter = ThermalHysteresisFilter(upThresholdDelta: 0.6, downThresholdDelta: 1.5)
        _ = filter.update(rawTemperature: 60.0)

        // Drop of -1.8°C (exceeds 1.5°C threshold) updates temperature
        let filtered = filter.update(rawTemperature: 58.2)
        XCTAssertEqual(filtered, 58.2, accuracy: 0.001)
    }

    func testThermalHysteresisEmergencyBypass() {
        var filter = ThermalHysteresisFilter(upThresholdDelta: 0.6, downThresholdDelta: 1.5, emergencyThreshold: 88.0)
        _ = filter.update(rawTemperature: 85.0)

        // Emergency temperature of 88.5°C immediately bypasses all hysteresis damping
        let emergencyResult = filter.update(rawTemperature: 88.5)
        XCTAssertEqual(emergencyResult, 88.5, accuracy: 0.001)
    }

    func testThermalHysteresisInvalidSamples() {
        var filter = ThermalHysteresisFilter()
        _ = filter.update(rawTemperature: 55.0)

        XCTAssertEqual(filter.update(rawTemperature: .nan), 55.0)
        XCTAssertEqual(filter.update(rawTemperature: .infinity), 55.0)
        XCTAssertEqual(filter.update(rawTemperature: -10.0), 55.0)
        XCTAssertEqual(filter.update(rawTemperature: 150.0), 55.0)
    }

    // MARK: - Fan Thermal Source Binding Tests

    func testFanThermalSourceBindingProperties() {
        for binding in FanThermalSourceBinding.allCases {
            XCTAssertFalse(binding.displayName.isEmpty)
            XCTAssertFalse(binding.systemImage.isEmpty)
        }
    }

    // MARK: - Quick Cooling Preset Tests

    func testQuickCoolingPresetProperties() {
        for preset in QuickCoolingPreset.allCases {
            XCTAssertFalse(preset.displayName.isEmpty)
            XCTAssertFalse(preset.shortName.isEmpty)
            XCTAssertFalse(preset.systemImage.isEmpty)
            XCTAssertEqual(preset.id, preset.rawValue)
            _ = preset.accentColor
        }
    }

    @MainActor
    func testQuickCoolingPresetActivation() {
        let monitor = FanMonitorService(previewMode: true)
        XCTAssertNil(monitor.currentQuickPreset)

        monitor.activateQuickPreset(.silent)
        XCTAssertEqual(monitor.currentQuickPreset, .silent)

        monitor.activateQuickPreset(.balanced)
        XCTAssertEqual(monitor.currentQuickPreset, .balanced)

        monitor.activateQuickPreset(.maxPerformance)
        XCTAssertEqual(monitor.currentQuickPreset, .maxPerformance)

        monitor.activateQuickPreset(.macOSAuto)
        XCTAssertEqual(monitor.currentQuickPreset, .macOSAuto)
        for fan in monitor.fans {
            XCTAssertEqual(fan.mode, .auto)
        }
    }

    @MainActor
    func testSetThermalBindingUpdatesAndPersists() {
        let monitor = FanMonitorService(previewMode: true)
        guard let firstFan = monitor.fans.first else { return }

        monitor.setThermalBinding(for: firstFan.id, binding: .gpu)
        XCTAssertEqual(monitor.fans.first?.thermalSourceBinding, .gpu)
        let saved = UserDefaults.standard.string(forKey: "fan_thermal_binding_\(firstFan.id)")
        XCTAssertEqual(saved, FanThermalSourceBinding.gpu.rawValue)

        // Restore
        monitor.setThermalBinding(for: firstFan.id, binding: .cpu)
        XCTAssertEqual(monitor.fans.first?.thermalSourceBinding, .cpu)
    }

    @MainActor
    func testQuickCoolingPresetFanlessRejection() {
        let monitor = FanMonitorService(previewMode: true)
        monitor.fans = []
        monitor.activateQuickPreset(.maxPerformance)
        XCTAssertNil(monitor.currentQuickPreset)
        monitor.activateQuickPreset(.silent)
        XCTAssertNil(monitor.currentQuickPreset)
    }

    @MainActor
    func testQuickPresetClearedOnManualMode() {
        let monitor = FanMonitorService(previewMode: true)
        monitor.activateQuickPreset(.silent)
        XCTAssertEqual(monitor.currentQuickPreset, .silent)
        guard let firstFan = monitor.fans.first else { return }
        monitor.setFanMode(firstFan.id, mode: .manual)
        XCTAssertNil(monitor.currentQuickPreset)
    }

    func testFanControlProfileTargetFractionEvaluation() {
        let rule = SensorFanRule(
            name: "Rule",
            source: .composite,
            curve: [
                ThermalCurvePoint(temperature: 45.0, fanFraction: 0.2),
                ThermalCurvePoint(temperature: 85.0, fanFraction: 1.0)
            ],
            interpolationMode: .linear
        )
        let profile = FanControlProfile(
            name: "TestProfile",
            rules: [rule]
        )
        // Below min temp
        XCTAssertEqual(profile.targetFraction(for: 40.0), 0.2)
        // Above max temp
        XCTAssertEqual(profile.targetFraction(for: 90.0), 1.0)
        // Midpoint temp (65°C -> 0.6)
        let mid = profile.targetFraction(for: 65.0)
        XCTAssertNotNil(mid)
        XCTAssertEqual(mid!, 0.6, accuracy: 0.01)
    }
}
